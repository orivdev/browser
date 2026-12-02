"""Workloads. Every run: preflight, reset state, start the sampler, drive the browser
with marks, verify, quit, stop the sampler, then check validity and contamination.
Validity never looks at the score."""
import json
import os
import signal
import subprocess
import time

from . import analysis, meter, suites
from .browsers import FORBIDDEN, QUIET_APPS
from .config import DISPLAY_MODE, FIXTURES, METER, SITES, SUITES, TIMING, VIEWPORT, WINDOW

SPEED = list(SUITES)
LIVE = ["sites-still", "sites-animated", "long-settle"] + [f"site:{i}" for i in range(len(SITES))]
RESOURCE = ["idle", "fixtures", "sites-still", "sites-animated", "long-settle"]
SINGLE = [f"fixture:{f}" for f in FIXTURES] + [f"site:{i}" for i in range(len(SITES))]
WORKLOADS = SPEED + RESOURCE + SINGLE
VIEWPORT_TOLERANCE = 8
SPEED_MIN_VIEWPORT = (1000, 700)
POINTER_PARK = (1500, 970)  # bottom-right corner, outside every browser window
CURSOR_LAYER = 2147483630  # kCGCursorWindowLevel

IGNORE_PREFLIGHT = False  # harness checks only; the session is then marked untrusted
REQUIRED_MODE = DISPLAY_MODE


class Invalid(Exception):
    pass


class Context:
    def __init__(self, session_dir, port, state, browsers):
        self.dir, self.port, self.state, self.browsers = session_dir, port, state, browsers

    def url(self, path, token, extra=""):
        sep = "&" if "?" in path else "?"
        return f"http://127.0.0.1:{self.port}{path}{sep}harnessToken={token}{extra}"


def ps_snapshot():
    """{pid: [cpu seconds, name]} for every process (setuid ps sees all users)."""
    out = subprocess.run(["ps", "-Ao", "pid=,time=,comm="], capture_output=True, text=True).stdout
    snap = {}
    for line in out.splitlines():
        parts = line.split(None, 2)
        if len(parts) < 3:
            continue
        pid, t, name = parts
        days, _, rest = t.rpartition("-")
        seconds = 0.0
        for x in rest.split(":"):
            seconds = seconds * 60 + float(x)
        snap[pid] = [seconds + (int(days) * 86400 if days else 0), name.rsplit("/", 1)[-1]]
    return snap


def harness_cpu_s():
    """CPU of this process and its reaped children (osascript, pgrep, screencapture...)."""
    t = os.times()
    return t.user + t.system + t.children_user + t.children_system


def _windows_of(owner):
    """[(window id, layer)] of on-screen windows owned by `owner`."""
    raw = subprocess.run(["osascript", "-l", "JavaScript", "-e",
                          'ObjC.import("CoreGraphics"); const a=ObjC.deepUnwrap(ObjC.castRefToObject('
                          '$.CGWindowListCopyWindowInfo(1|16,0))); JSON.stringify(a.filter(w=>w.kCGWindowOwnerName=='
                          + json.dumps(owner) + ').map(w=>[w.kCGWindowNumber,w.kCGWindowLayer]))'],
                         capture_output=True, text=True, timeout=20).stdout.strip()
    try:
        return json.loads(raw or "[]")
    except ValueError:
        return []


def _banner_visible(window_id):
    """True when Notification Center's container draws a banner inside BROWSER_AREA."""
    import tempfile
    from PIL import Image
    from .config import BROWSER_AREA
    with tempfile.NamedTemporaryFile(suffix=".png") as f:
        subprocess.run(["screencapture", "-x", "-o", "-l", str(window_id), f.name], capture_output=True)
        try:
            image = Image.open(f.name).convert("RGBA")
        except OSError:
            return False
        box = image.split()[3].point(lambda v: 255 if v > 16 else 0).getbbox()
        if not box:
            return False
        try:
            points_wide = json.loads(subprocess.run(
                ["osascript", "-l", "JavaScript", "-e", 'ObjC.import("AppKit"); String($.NSScreen.mainScreen.frame.size.width)'],
                capture_output=True, text=True, timeout=20).stdout.strip() or "0")
        except ValueError:
            points_wide = 0
        scale = image.width / points_wide if points_wide else 2
        x0, y0, x1, y1 = (v / scale for v in box)
        ax0, ay0, ax1, ay1 = BROWSER_AREA
        return x0 < ax1 and x1 > ax0 and y0 < ay1 and y1 > ay0


def clear_screen(log):
    """Before every run: no notification banner or system prompt may cover the browser.
    Do Not Disturb can't be switched on from the command line, so banners are dismissed by
    restarting Notification Center, and unanswered system prompts (permission dialogs) by
    restarting UserNotificationCenter, which leaves them undecided. Both relaunch at once."""
    cleared = []
    for wid, layer in _windows_of("Notification Center"):
        if layer >= 0 and _banner_visible(wid):
            subprocess.run(["killall", "NotificationCenter"], capture_output=True)
            cleared.append("notification banner")
            break
    if _windows_of("UserNotificationCenter"):
        subprocess.run(["killall", "UserNotificationCenter"], capture_output=True)
        cleared.append("system prompt")
    if cleared:
        log.setdefault("cleared", []).extend(cleared)
        time.sleep(5)  # let them relaunch before the preflight window
    return cleared


def wait_preflight(max_wait_s=1800, log=None):
    """Block until the machine is quiet and cool (up to 30 minutes: a long suite can leave the
    Mac warm). Returns the passing report."""
    if IGNORE_PREFLIGHT:
        report = meter.preflight(window_s=3, forbid=FORBIDDEN + QUIET_APPS, require_mode=REQUIRED_MODE)
        report["ignored"] = True
        return report
    start, last = time.time(), None
    while time.time() - start < max_wait_s:
        clear_screen(log if log is not None else {})
        last = meter.preflight(window_s=10, forbid=FORBIDDEN + QUIET_APPS, require_mode=REQUIRED_MODE)
        if last.get("pass"):
            return last
        checks = last.get("checks") or {}
        items = checks.items() if isinstance(checks, dict) else enumerate(checks)
        fails = {k: c for k, c in items if isinstance(c, dict) and not c.get("pass", True)} or last.get("error") or last
        print("  preflight failed:", json.dumps(fails, default=str)[:600], flush=True)
        time.sleep(10)
    raise Invalid(f"machine never became quiet: {json.dumps(last, default=str)[:1000]}")


def park_pointer():
    if METER.exists():
        subprocess.run([str(METER), "pointer", "--park", f"{POINTER_PARK[0]},{POINTER_PARK[1]}"],
                       capture_output=True)


def foreground_verdict(fg, returncode):
    """(ok, reasons). oriv-meter filters the pointer and transparent windows; the pointer rule
    is re-applied here for older builds, and notification banners are named."""
    if "error" in fg:
        return False, [f"foreground check failed: {fg['error']}"]
    reasons = []
    if not fg.get("frontmost", returncode == 0):
        reasons.append("browser not frontmost")
    if fg.get("occluded") is None and "occluders" not in fg:
        reasons.append("browser window not found")
    for o in fg.get("occluders") or []:
        if o.get("layer", 0) >= CURSOR_LAYER:
            continue
        kind = o.get("kind") or ("notification" if o.get("owner_name") == "Notification Center" else "window")
        reasons.append("notification banner on screen (dismiss it; turn on Do Not Disturb)"
                       if kind == "notification" else f"{kind} of {o.get('owner_name') or o.get('pid')} overlaps")
    if not reasons and (returncode != 0 or fg.get("ok") is False):
        reasons.append(f"oriv-meter foreground failed (exit {returncode})")
    return not reasons, sorted(set(reasons))


class Marks:
    """Sampler marks plus, at each mark: harness CPU, Oriv's tab map, a foreground check."""

    def __init__(self, sampler, browser, record):
        self.sampler, self.browser, self.record = sampler, browser, record
        record.setdefault("tabmaps", {})
        record.setdefault("foreground", {})
        record.setdefault("harness_cpu_s", {})

    def __call__(self, label, check_foreground=True):
        # Oriv's tab-map snapshot and the foreground capture make the browser do work, so they run
        # outside measured windows: before a "_start" mark (followed by a quiet gap, since a window
        # capture can trigger work for several seconds) and after any other mark.
        side = label != "suite_start"  # the suite is already running: no side work until it ends
        starting = side and label.endswith("_start")
        if starting:
            self._side_checks(label, check_foreground)
            time.sleep(TIMING["side_check_gap"])
        self.record["harness_cpu_s"][label] = harness_cpu_s()
        self.record.setdefault("ps", {})[label] = ps_snapshot()
        try:
            self.sampler.mark(label)
        except (BrokenPipeError, OSError) as e:
            raise Invalid(f"sampler died before mark {label}: {e}")
        if side and not starting:
            self._side_checks(label, check_foreground)

    def _side_checks(self, label, check_foreground):
        pid = self.browser.main_pid()
        if pid and getattr(self.browser, "tabmap_signal", False):  # never OrivRelease: SIGUSR1 would kill it
            try:
                os.kill(pid, signal.SIGUSR1)
            except ProcessLookupError:
                pass
            time.sleep(0.3)
            self.record["tabmaps"][label] = self.browser.tabmap()
        if pid and check_foreground and METER.exists():
            r = subprocess.run([str(METER), "foreground", "--pid", str(pid)], capture_output=True, text=True)
            try:
                fg = json.loads(r.stdout)
            except ValueError:
                fg = {"error": (r.stderr or "")[-300:]}
            fg["ok"], fg["reasons"] = foreground_verdict(fg, r.returncode)
            self.record["foreground"][label] = fg


def _latest(ctx, token, predicate, after, timeout=15):
    """The latest viewport report for token matching predicate, received after `after`."""
    end = time.time() + timeout
    while time.time() < end:
        found = [e for e in ctx.state.env.get(token, []) if e.get("_received", 0) >= after and predicate(e)]
        if found:
            time.sleep(1.5)  # a resize re-reports after 0.5 s
            return [e for e in ctx.state.env.get(token, []) if e.get("_received", 0) >= after and predicate(e)][-1]
        time.sleep(0.5)
    return None


def calibrate_viewport(ctx, browser, attempts=4):
    """Size the window so the page viewport is VIEWPORT with one tab and with several
    (Safari shows a tab bar only from two tabs). Sets browser.windows."""
    browser.windows = {"single": dict(WINDOW), "multi": dict(WINDOW)}
    result = {}
    for _ in range(attempts):
        browser.quit()
        browser.reset_state()
        token = ctx.state.issue(f"calibrate:{browser.name}")
        browser.launch(ctx.url("/fixtures/blank.html", token), ctx.dir)
        if not ctx.state.wait(lambda: token in ctx.state.env, 90):
            browser.quit()
            raise Invalid(f"{browser.name}: no viewport report during calibration")
        placed = time.time()
        browser.place_window(multi=False, nudge=True)
        browser.activate()
        first = lambda e: "calibrate=2" not in e.get("search", "")  # noqa: E731
        # Browsers placed before launch (Oriv, Ardia) never resize, so take any report.
        single = _latest(ctx, token, first, placed if browser.resizes_by_script else 0)
        if single is None:
            # No resize event after placement: the window already had that size (a browser that
            # remembers its last bounds), so the report from page load is current.
            single = _latest(ctx, token, first, 0, timeout=5)
        browser.open_tab(ctx.url("/fixtures/blank.html", token, "&calibrate=2"))
        time.sleep(2)
        browser.place_window(multi=True, nudge=True)
        multi = _latest(ctx, token, lambda e: "calibrate=2" in e.get("search", ""), 0, timeout=30)
        browser.quit()
        if not single or not multi:
            # A browser still busy with first-run work can be slow to open the second tab.
            result["incomplete"] = result.get("incomplete", 0) + 1
            result.setdefault("missing", []).append("single" if not single else "multi")
            continue
        done = True
        for key, env in (("single", single), ("multi", multi)):
            dx, dy = VIEWPORT[0] - env["innerWidth"], VIEWPORT[1] - env["innerHeight"]
            result[key] = [env["innerWidth"], env["innerHeight"]]
            if abs(dx) > VIEWPORT_TOLERANCE or abs(dy) > VIEWPORT_TOLERANCE:
                w = browser.windows[key]
                browser.windows[key] = {**w, "width": w["width"] + dx, "height": w["height"] + dy}
                done = False
        if done:
            return {"windows": browser.windows, "viewport": result}
    raise Invalid(f"{browser.name}: viewport did not converge to {VIEWPORT}: {result}")


def settle_profile(ctx, browser, seconds):
    """First launch after a profile reset: let first-run work (rule compiles, component
    downloads) finish outside any measured run."""
    browser.reset_state()
    token = ctx.state.issue(f"settle:{browser.name}")
    started = time.time()
    browser.launch(ctx.url("/fixtures/blank.html", token), ctx.dir)
    # Oriv's first navigation waits for content-rule compilation (112 s on a loaded Mac).
    if not ctx.state.wait(lambda: token in ctx.state.env, 900):
        browser.quit()
        raise Invalid(f"{browser.name}: first page never loaded after a profile reset")
    first_page_s = time.time() - started
    time.sleep(seconds)
    browser.quit()
    return {"first_page_s": round(first_page_s, 1)}


def baseline(ctx, run_dir, seconds=60):
    """No browser running: the system's own background for this session."""
    run_dir.mkdir(parents=True)
    record = {"browser": "none", "workload": "baseline", "round": 0, "started": time.time()}
    record["preflight"] = wait_preflight()
    sampler = meter.Sampler(["__no_browser__"], run_dir / "meter.jsonl", include_windowserver=True)
    record["harness_cpu_s"] = {"idle_start": harness_cpu_s()}
    sampler.mark("idle_start")
    time.sleep(seconds)
    record["harness_cpu_s"]["idle_end"] = harness_cpu_s()
    sampler.mark("idle_end")
    sampler.stop()
    record.update(ok=True, marks=sampler.marks, finished=time.time())
    (run_dir / "run.json").write_text(json.dumps(record, indent=1, default=str))
    return record


def run(ctx, browser_name, workload, run_dir, round_no, warmup=False):
    run_dir.mkdir(parents=True)
    browser = ctx.browsers[browser_name]
    token = ctx.state.issue(f"{browser_name}:{workload}:{round_no}")
    record = {"browser": browser_name, "workload": workload, "round": round_no, "warmup": warmup,
              "token": token, "started": time.time(), "browser_info": browser.info(),
              "settings": browser.settings(), "windows": browser.windows, "ok": False}
    sampler = None
    try:
        record["preflight"] = wait_preflight(log=record)
        browser.reset_state()
        park_pointer()
        sampler = meter.Sampler([browser.process], run_dir / "meter.jsonl", services=browser.services)
        record.update(_drive(ctx, browser, workload, token, Marks(sampler, browser, record), run_dir, record))
        record["ok"] = True
    except Invalid as e:
        record["error"] = str(e)
    except subprocess.CalledProcessError as e:
        record["error"] = f"command failed: {e}"
    finally:
        if sampler:
            try:
                Marks(sampler, browser, record)("quit", check_foreground=False)
            except Invalid:
                pass
        subprocess.run(["screencapture", "-x", str(run_dir / "screen.png")])
        browser.quit()
        if sampler:
            sampler.stop()
            record["marks"] = sampler.marks
        record["env"] = ctx.state.env.get(token, [])
        record["result"] = ctx.state.results.get(token)
        first = ctx.state.first_request.get(token)
        dispatched = record.get("dispatched")
        record["launch_ms"] = (first - dispatched) * 1000 if first and dispatched else None
        record["finished"] = time.time()
        (run_dir / "run.json").write_text(json.dumps(record, indent=1, default=str))
    if record["ok"]:
        problems = post_checks(record, run_dir, workload)
        if problems:
            record.update(ok=False, error="; ".join(problems))
            (run_dir / "run.json").write_text(json.dumps(record, indent=1, default=str))
    return record


def _viewport_problem(env, target=VIEWPORT, tolerance=VIEWPORT_TOLERANCE):
    w, h = env.get("innerWidth"), env.get("innerHeight")
    if w is None or abs(w - target[0]) > tolerance or abs(h - target[1]) > tolerance:
        return f"viewport {w}x{h} on {env.get('page')}{env.get('search', '')} differs from {target[0]}x{target[1]}"
    return None


def post_checks(record, run_dir, workload):
    """Validity that does not depend on the score: viewport, foreground, contamination."""
    problems = []
    if workload in SPEED:
        res = (record.get("result") or {}).get("env") or {}
        if res.get("innerWidth", 0) < SPEED_MIN_VIEWPORT[0] or res.get("innerHeight", 0) < SPEED_MIN_VIEWPORT[1]:
            problems.append(f"suite viewport {res.get('innerWidth')}x{res.get('innerHeight')} below minimum")
        if res.get("hiddenEvents"):
            problems.append(f"suite page was hidden {res['hiddenEvents']} time(s)")
    else:
        # Fail closed: the first blank page must have reported (every workload starts there), and
        # so must every local page the workload opened. The latest report of each page counts;
        # pages re-report after a resize. Live sites carry no probe; their tab shares the window.
        latest = {}
        for e in record["env"]:
            if "calibrate" not in e.get("search", ""):
                latest[e.get("page", "") + e.get("search", "")] = e
        first = [k for k in latest if k.startswith("/fixtures/blank.html") and "front=1" not in k]
        if not first:
            problems.append("no viewport report from the first page")
        expected = {f"/fixtures/{f}.html" for f in FIXTURES} if workload == "fixtures" else \
            {f"/fixtures/{workload.partition(':')[2]}.html"} if workload.startswith("fixture:") else set()
        missing = expected - {k.split("?")[0] for k in latest}
        if missing:
            problems.append(f"no viewport report from {sorted(missing)}")
        single_tab = workload == "idle"
        for key, e in latest.items():
            # In multi-tab workloads the first tab is in the background once the window is resized
            # for several tabs, and background tabs don't re-report, so its last size is stale.
            if not single_tab and key in first:
                continue
            p = _viewport_problem(e)
            if p:
                problems.append(p)
    for label, fg in record.get("foreground", {}).items():
        if fg and not fg.get("ok"):
            msg = f"{', '.join(fg.get('reasons') or ['not in foreground'])} at {label}"
            if IGNORE_PREFLIGHT:  # untrusted harness checks: record, don't discard
                record.setdefault("warnings", []).append(msg)
            else:
                problems.append(msg)
    try:
        result = analysis.analyze_run(run_dir)
        if result["contaminated"] and not IGNORE_PREFLIGHT:
            reasons = sum((w["system"]["reasons"] for w in result["windows"].values()), [])
            problems.append("contaminated: " + "; ".join(sorted(set(reasons))))
    except Exception as e:  # noqa: BLE001 - any analysis failure invalidates the run
        problems.append(f"analysis failed: {e}")
    return problems


def _launch(ctx, browser, url, mark, run_dir, record):
    mark("launch", check_foreground=False)
    record["dispatched"] = browser.launch(url, run_dir)
    time.sleep(TIMING["launch_settle"])
    _alive(browser)
    browser.place_window(multi=False)
    browser.activate()
    park_pointer()


def _alive(browser):
    """Before any command that would relaunch a browser (activate, open, AppleScript)."""
    if not browser.running():
        raise Invalid("browser is not running (crashed or did not start)")


def _open(browser, url, multi=False):
    _alive(browser)
    browser.open_tab(url)
    if multi:
        _alive(browser)
        browser.place_window(multi=True)


def _verify(browser, tabs):
    _alive(browser)
    if not browser.verifiable:
        return {"verified": False, "reason": "build cannot report its tabs"}
    counts = browser.counts()
    if counts is None:
        raise Invalid("could not read the window and tab count")
    windows, found = counts
    if windows != 1 or found != tabs:
        raise Invalid(f"expected 1 window and {tabs} tabs, found {windows} windows and {found} tabs")
    selected = browser.selected_url()
    return {"verified": True, "windows": windows, "tabs": found, "selected": selected}


def _expect_selected(verify, marker):
    """The last tab opened must be the selected one."""
    sel = (verify or {}).get("selected")
    if verify and verify.get("verified") and sel not in ("newest",) and marker not in (sel or ""):
        raise Invalid(f"the last opened tab is not selected (selected: {sel})")


def _drive(ctx, browser, workload, token, mark, run_dir, record):
    t = TIMING
    blank = ctx.url("/fixtures/blank.html", token)
    if workload in SPEED:
        _launch(ctx, browser, ctx.url(suites.path_for(workload), token), mark, run_dir, record)
        if not ctx.state.wait(lambda: token in ctx.state.claimed, 90):
            raise Invalid("suite page never loaded the reporter")
        mark("suite_start")
        done = ctx.state.wait(lambda: token in ctx.state.results or not browser.running(), SUITES[workload]["timeout"])
        mark("suite_end")
        result = ctx.state.results.get(token)
        if not done or result is None:
            raise Invalid("browser exited" if not browser.running() else "suite timed out")
        if not result.get("ok"):
            raise Invalid(f"suite error: {result.get('error')}")
        if workload == "motionmark":
            label = result.get("frameRateLabel") or ""
            if result.get("detectedFrameRate") != 60 or "Failed" in label:
                raise Invalid(f"MotionMark frame rate {result.get('detectedFrameRate')} ({label!r}), not a detected 60")
        return {"verify": _verify(browser, 1)}

    if workload == "idle":
        _launch(ctx, browser, blank, mark, run_dir, record)
        verify = _verify(browser, 1)
        time.sleep(t["idle_warmup"])
        mark("idle_start")
        time.sleep(t["idle_window"])
        mark("idle_end")
        return {"verify": verify}

    if workload.startswith(("fixture:", "site:")):
        kind, _, key = workload.partition(":")
        url = ctx.url(f"/fixtures/{key}.html", token, "&front=1") if kind == "fixture" else SITES[int(key)]
        _launch(ctx, browser, blank, mark, run_dir, record)
        mark("load_start")
        _open(browser, url, multi=True)
        time.sleep(t["single_load"])
        mark("load_end")
        verify = _verify(browser, 2)
        _expect_selected(verify, "front=1" if kind == "fixture" else url.split("//")[1].split("/")[0])
        mark("settled_start")
        time.sleep(t["single_settled"])
        mark("settled_end")
        return {"verify": verify, "url": url if kind == "site" else key}

    # Multi-tab scenarios: each tab opened selected, 2 s apart.
    if workload == "fixtures":
        urls = [ctx.url(f"/fixtures/{f}.html", token) for f in FIXTURES]
        front_blank = True
    else:
        urls = list(SITES)
        front_blank = workload in ("sites-still", "long-settle")
    _launch(ctx, browser, blank, mark, run_dir, record)
    mark("load_start")
    opened = time.time()
    for i, u in enumerate(urls):
        # The multi-tab size is set with the second tab, before later pages load.
        _open(browser, u, multi=(i == 0))
        time.sleep(t["tab_interval"])
    if front_blank:
        _open(browser, ctx.url("/fixtures/blank.html", token, "&front=1"))
    last_hidden = time.time()  # the last _open above hid the tab before it
    record["last_hidden"] = last_hidden
    expected = 1 + len(urls) + (1 if front_blank else 0)
    marker = "front=1" if front_blank else "apple.com"
    if workload == "long-settle":
        # Minutes from the first tab: load 0-2, window 2-9, then 12-15 after reclamation.
        verify = None
        # w1 also waits for WebKit's 120 s media cleanup after the last hide (hidden_settle).
        w1 = max(opened + 2 * t["long_minute"], last_hidden + t["hidden_settle"] - t["side_check_gap"])
        for label, at in (("load_end", opened + 2 * t["long_minute"]), ("w1_start", w1),
                          ("w1_end", opened + 9 * t["long_minute"]), ("w2_start", opened + 12 * t["long_minute"]),
                          ("w2_end", opened + 15 * t["long_minute"])):
            time.sleep(max(0, at - time.time()))
            mark(label)
            if label == "load_end":
                verify = _verify(browser, expected)
                _expect_selected(verify, marker)
        return {"verify": verify, "front_blank": front_blank}
    time.sleep(max(0, opened + t["load_window"] - time.time()))
    mark("load_end")
    verify = _verify(browser, expected)
    _expect_selected(verify, marker)
    # WebKit tidies hidden media 120 s after hide; settled windows start after that.
    time.sleep(max(0, last_hidden + t["hidden_settle"] - t["side_check_gap"] - time.time()))
    mark("settled_start")
    time.sleep(t["settled_window"])
    mark("settled_end")
    return {"verify": verify, "urls": [u.split("?")[0] for u in urls], "front_blank": front_blank}
