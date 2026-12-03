"""Per-browser normalization, launch, tab control, verification and quit.

Profile policy: each browser's profile is reset once at session start, then one
discarded warm-up run fills caches the same way for every browser. Before every
run only window and tab state is reset, so no run inherits tabs or windows.
"""
import json
import os
import plistlib
import shutil
import signal
import subprocess
import time
from pathlib import Path

from .config import BUILD, ORIV_ARMS, ORIV_BENCH_APP, ORIV_RELEASE_APP, ROOT, WINDOW, WKHOST_APP

HOME = Path.home()


def osascript(source, language="AppleScript", timeout=20):
    args = ["osascript"] + (["-l", "JavaScript"] if language == "JavaScript" else []) + ["-e", source]
    try:
        r = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return None
    return r.stdout.strip() if r.returncode == 0 else None


def pids(process):
    out = subprocess.run(["pgrep", "-x", process], capture_output=True, text=True).stdout
    return [int(p) for p in out.split()]


def screen():
    """Main screen frame and visible frame in points (Cocoa, bottom-left origin)."""
    raw = osascript('ObjC.import("AppKit"); const s=$.NSScreen.mainScreen; const f=s.frame, v=s.visibleFrame;'
                    'JSON.stringify({frame:[f.origin.x,f.origin.y,f.size.width,f.size.height],'
                    'visible:[v.origin.x,v.origin.y,v.size.width,v.size.height],scale:s.backingScaleFactor,'
                    'maxFps:Number(s.maximumFramesPerSecond)})', "JavaScript")
    if not raw:
        raise RuntimeError("could not read the screen geometry (osascript failed)")
    return json.loads(raw)


def cocoa_frame_string(w):
    """NSWindow autosave frame for window w (top-left origin) on the main screen."""
    s = screen()
    _, _, sw, sh = s["frame"]
    vx, vy, vw, vh = s["visible"]
    y = sh - w["y"] - w["height"]
    return (f"{w['x']} {int(y)} {w['width']} {w['height']} "
            f"{int(vx)} {int(vy)} {int(vw)} {int(vh)} ")


def bounds_list(w):
    return f"{{{w['x']}, {w['y']}, {w['x'] + w['width']}, {w['y'] + w['height']}}}"


def bundle_info(app):
    with open(Path(app) / "Contents/Info.plist", "rb") as f:
        info = plistlib.load(f)
    return {"bundle_id": info.get("CFBundleIdentifier"), "version": info.get("CFBundleShortVersionString"),
            "build": info.get("CFBundleVersion")}


SYSTEM_WEBKIT = Path("/System/Library/Frameworks/WebKit.framework/Resources/Info.plist")
# Safari 26+ can ship its own, newer WebKit in the Safari cryptex instead of the system one.
SAFARI_WEBKIT = Path("/System/Cryptexes/App/System/Library/StagedFrameworks/Safari/WebKit.framework/Resources/Info.plist")


def engine_info(browser):
    """The engine build a browser actually runs. WKWebView apps (Oriv, WKHost) use the system
    WebKit; Safari may use its staged copy; Chromium browsers carry their own framework."""
    def read(plist, kind):
        try:
            with open(plist, "rb") as f:
                info = plistlib.load(f)
        except OSError:
            return None
        return {"engine": kind, "version": info.get("CFBundleShortVersionString"),
                "build": info.get("CFBundleVersion"), "source": str(plist)}

    frameworks = Path(browser.app) / "Contents/Frameworks"
    chromium = sorted(frameworks.glob("*Framework.framework/Resources/Info.plist")) if frameworks.exists() else []
    if chromium:  # "Google Chrome Framework", "Chromium Framework"
        return read(chromium[0], "Chromium")
    if browser.name == "Safari" and SAFARI_WEBKIT.exists():
        return read(SAFARI_WEBKIT, "WebKit (Safari staged)")
    return read(SYSTEM_WEBKIT, "WebKit (system)")


class Browser:
    name = app = process = None
    script_name = None  # AppleScript application name, if scriptable
    services = ()  # helper processes the responsibility API doesn't attribute to the browser
    live_sites = True  # False: the profile can't be reset, so live sites would differ
    verifiable = True  # False: the build can't report its tabs (shipping Oriv)
    resizes_by_script = False  # True when place_window resizes a running window
    windows = None  # {"single": frame, "multi": frame}; set by viewport calibration

    def frame(self, multi=False):
        w = self.windows or {}
        return dict(w.get("multi" if multi else "single") or w.get("single") or WINDOW)

    def main_pid(self):
        found = pids(self.process)
        return min(found) if found else None

    def info(self):
        return {"name": self.name, "app": str(self.app), "process": self.process, **bundle_info(self.app),
                "engine": engine_info(self)}

    def settings(self):
        return {}

    def running(self):
        return bool(pids(self.process))

    def reset_profile(self, session_dir):
        """Once per session, before the first launch."""

    def restore_profile(self):
        """At session end: put back anything reset_profile changed in the user's data."""

    def reset_state(self, multi=False):
        """Before every run: no windows or tabs may be restored."""

    def launch(self, url, run_dir):
        """Start the browser on url. Returns the wall time the URL was handed over."""
        t = time.time()
        subprocess.run(["open", "-a", str(self.app), url], check=True)
        return t

    def open_tab(self, url):
        subprocess.run(["open", "-a", str(self.app), url], check=True)

    def place_window(self, multi=False, nudge=False):
        if self.script_name:
            if nudge:  # change the size first, so the page always gets a resize event and re-reports
                f = self.frame(multi)
                osascript(f'tell application "{self.script_name}" to set bounds of front window to '
                          f'{bounds_list({**f, "width": f["width"] - 40, "height": f["height"] - 40})}')
                time.sleep(0.5)
            osascript(f'tell application "{self.script_name}" to set bounds of front window to '
                      f'{bounds_list(self.frame(multi))}')

    def _ask(self, expression):
        # Never send an Apple Event to a browser that isn't running: it would relaunch it
        # with its default profile.
        if not self.script_name or not self.running():
            return None
        return osascript(f'tell application "{self.script_name}" to return {expression}')

    def counts(self):
        """(visible windows, tabs in front window), or None if unavailable."""
        # Visible windows only: Safari keeps invisible windows that AppleScript also counts.
        out = self._ask("{count of (windows whose visible is true), count of tabs of front window}")
        if not out:
            return None
        w, t = (int(x) for x in out.split(", "))
        return w, t

    def selected_url(self):
        return self._ask("URL of active tab of front window")

    def activate(self):
        osascript(f'tell application "{self.app}" to activate')

    def quit(self):
        if not self.running():
            return
        osascript(f'tell application "{self.app}" to quit', timeout=15)
        self._wait_exit(20)

    def _wait_exit(self, seconds):
        for _ in range(seconds):
            if not self.running():
                return
            time.sleep(1)
        for sig in (signal.SIGTERM, signal.SIGKILL):
            for pid in pids(self.process):
                try:
                    os.kill(pid, sig)
                except ProcessLookupError:
                    pass
            for _ in range(10):
                if not self.running():
                    return
                time.sleep(1)


WEBKIT_SERVICES = ("com.apple.Safari.SafeBrowsing.Service",)


class Oriv(Browser):
    name, process = "Oriv", "Oriv-Bench"
    app = ORIV_BENCH_APP
    bundle = "local.personalbrowser.bench"
    services = WEBKIT_SERVICES  # WebKit's Safe Browsing service also works for Oriv
    tabmap_signal = True  # answers SIGUSR1 with a tab map

    def __init__(self, disable=(), env=None, name=None, privacy_rules=None):
        self.disable = tuple(disable)
        self.privacy_rules = privacy_rules  # repo-relative directory of alternative privacy lists
        # Network-rule options set in the harness's own environment apply to every Oriv browser;
        # an arm's environment overrides them.
        inherited = {key: os.environ[key] for key in ("ORIV_BENCH_NETWORK_RULES", "ORIV_BENCH_NETWORK_EXCEPTIONS")
                     if key in os.environ}
        self.env = {**inherited, **(env or {})}
        self.name = name or self.name
        self.log = None

    @property
    def container(self):
        return HOME / f"Library/Containers/{self.bundle}/Data"

    @property
    def domain(self):
        return self.container / f"Library/Preferences/{self.bundle}"

    def _pref(self, key):
        r = subprocess.run(["defaults", "read", str(self.domain), key], capture_output=True, text=True)
        return r.stdout.strip() if r.returncode == 0 else None

    def settings(self):
        # Read back what the app will actually use; anything unset is the shipping default.
        keys = ("browser.restoreTabs", "browser.openExternalLinksPrivately", "privacy.cookieBannerMode",
                "privacy.skipYouTubeAds", "adBlocking.mode", "browser.adBlockingMode",
                "SUEnableAutomaticChecks", "SUAutomaticallyUpdate")
        return {"build": f"{self.process} Release", "disabled_features": list(self.disable),
                "environment": self.env, "privacy_rules": self.privacy_rules or "bundled",
                "preferences": {k: self._pref(k) for k in keys}}

    def reset_profile(self, session_dir):
        for sub in ("Library/Application Support", "Library/Caches", "Library/WebKit", "Library/Preferences",
                    "Library/Saved Application State", "Library/HTTPStorages", "Library/Cookies"):
            shutil.rmtree(self.container / sub, ignore_errors=True)
        subprocess.run(["killall", "cfprefsd"], capture_output=True)  # drop cached preferences

    def reset_state(self, multi=False):
        shutil.rmtree(self.container / "Library/Saved Application State", ignore_errors=True)
        d = str(self.domain)
        subprocess.run(["defaults", "write", d, "browser.restoreTabs", "-bool", "false"], check=True)
        subprocess.run(["defaults", "write", d, "browser.openExternalLinksPrivately", "-bool", "false"], check=True)
        # Oriv updates itself through Sparkle (0.30.2+); no update checks or downloads during runs.
        for key in ("SUEnableAutomaticChecks", "SUAutomaticallyUpdate"):
            subprocess.run(["defaults", "write", d, key, "-bool", "false"], check=True)
        subprocess.run(["defaults", "write", d, "NSWindow Frame browser", cocoa_frame_string(self.frame(multi))],
                       check=True)

    def launch(self, url, run_dir):
        self.log = run_dir / f"{self.process}-stdout.log"
        env = {"ORIV_BENCH_TABMAP": "1", "ORIV_BENCH_DISABLE": ",".join(self.disable), **self.env}
        if self.privacy_rules:
            # The app is sandboxed: it can read its own container, not the repository.
            source = ROOT / self.privacy_rules
            if not (source / "manifest.json").exists():
                raise RuntimeError(f"no privacy lists at {source}")
            target = self.container / "Library/Application Support/OrivBench" / source.name
            if not (target / "manifest.json").exists():
                shutil.copytree(source, target, dirs_exist_ok=True)
            env["ORIV_BENCH_PRIVACY_RULES"] = str(target)
        cmd = ["open", "-a", str(self.app), "--stdout", str(self.log), "--stderr", str(self.log)]
        for k, v in env.items():
            cmd += ["--env", f"{k}={v}"]
        t = time.time()
        subprocess.run(cmd + [url], check=True)
        return t

    def place_window(self, multi=False, nudge=False):
        pass  # set through the NSWindow autosave frame before launch; the sidebar doesn't change with tabs

    def tabmap(self):
        """Latest ORIV_BENCH_TABS payload, or None."""
        if not self.log or not self.log.exists():
            return None
        last = None
        for line in self.log.read_text(errors="replace").splitlines():
            if line.startswith("ORIV_BENCH_TABS "):
                last = line.partition(" ")[2]
        return json.loads(last) if last else None

    def _tabs(self, m):
        # Oriv opens an initial New Tab that is never loaded (live false, no host); it costs nothing.
        return [t for t in m.get("tabs", []) if not t.get("private") and (t.get("live") or t.get("host"))]

    def counts(self):
        m = self.tabmap()
        if not m:
            return None
        return len(m.get("windows") or []), len(self._tabs(m))

    def selected_url(self):
        m = self.tabmap()
        if not m:
            return None
        tabs = self._tabs(m)
        selected = [t for t in tabs if t.get("selected")]
        # The map has hosts only; report whether the newest tab is the selected one.
        return "newest" if tabs and selected and selected[-1]["id"] == tabs[-1]["id"] else "other"

    def quit(self):
        # The bench build quits gracefully on SIGTERM (cookies and caches persist), as the
        # others do on an Apple Event quit. Escalates to SIGKILL after 20 s.
        if not self.running():
            return
        for pid in pids(self.process):
            try:
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
        for _ in range(20):
            if not self.running():
                return
            time.sleep(1)
        self._wait_exit(0)


class OrivRelease(Oriv):
    """The shipping Release configuration (no ORIV_BENCH), for validation step 5 only.
    It has no tab map and must never receive SIGUSR1, whose default action kills it."""
    name, process = "OrivRelease", "Oriv-Release"
    app = ORIV_RELEASE_APP
    bundle = "local.personalbrowser.release"
    verifiable = False
    tabmap_signal = False

    def __init__(self, disable=()):
        super().__init__(())
        self.env = {}  # the shipping build ignores bench options

    def launch(self, url, run_dir):
        t = time.time()
        subprocess.run(["open", "-a", str(self.app), url], check=True)
        return t

    def counts(self):
        return None

    def selected_url(self):
        return None

    def quit(self):
        if self.running():
            osascript(f'tell application "{self.app}" to quit', timeout=15)  # no edited fields in these runs
        self._wait_exit(20)


class WKHost(Browser):
    name = process = "WKHost"
    app = WKHOST_APP
    services = WEBKIT_SERVICES
    resizes_by_script = True

    def __init__(self):
        self.control_dir = None

    @property
    def executable(self):
        return self.app / "Contents/MacOS/WKHost"

    def settings(self):
        version = subprocess.check_output([str(self.executable), "--version"], text=True).strip()
        return {"profile": "default persistent WebKit store, cleared per session", "webkit_version": version}

    def reset_profile(self, session_dir):
        if self.running():
            raise RuntimeError("WKHost must be closed before resetting its profile")
        subprocess.run([str(self.executable), "--reset-profile"], check=True, timeout=60)

    @staticmethod
    def frame_arg(frame):
        return ",".join(str(frame[k]) for k in ("x", "y", "width", "height"))

    def launch(self, url, run_dir):
        self.control_dir = run_dir / "wkhost-control"
        self.control_dir.mkdir(parents=True, exist_ok=True)
        (self.control_dir / "state.json").unlink(missing_ok=True)
        log = str(run_dir / "WKHost-stdout.log")
        cmd = ["open", "-a", str(self.app), "--stdout", log, "--stderr", log, "--args",
               "--frame", self.frame_arg(self.frame()), "--control-dir", str(self.control_dir), url]
        t = time.time()
        subprocess.run(cmd, check=True)
        return t

    def _resize(self, pid, frame):
        pending = self.control_dir / "frame.tmp"
        pending.write_text(self.frame_arg(frame))
        pending.replace(self.control_dir / "frame")
        os.kill(pid, signal.SIGUSR1)

    def place_window(self, multi=False, nudge=False):
        pid = self.main_pid()
        if not pid or self.control_dir is None:
            return
        frame = self.frame(multi)
        if nudge:
            self._resize(pid, {**frame, "width": frame["width"] - 40, "height": frame["height"] - 40})
            time.sleep(0.5)
        self._resize(pid, frame)

    def activate(self):
        subprocess.run(["open", "-a", str(self.app)], check=True)

    def state(self):
        if self.control_dir is not None:
            try:
                return json.loads((self.control_dir / "state.json").read_text())
            except FileNotFoundError:
                pass
        return None

    def counts(self):
        state = self.state()
        return (state["windows"], state["tabs"]) if state else None

    def selected_url(self):
        state = self.state()
        return state["selected"] if state else None

    def quit(self):
        pid = self.main_pid()
        if pid:
            try:
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            self._wait_exit(5)


class Safari(Browser):
    name, process, script_name = "Safari", "Safari", "Safari"
    resizes_by_script = True
    app = Path("/Applications/Safari.app")
    services = WEBKIT_SERVICES + ("com.apple.Safari.History", "SafariBookmarksSyncAgent")
    live_sites = False  # uses the user's profile (decided November 2026)

    def settings(self):
        ext = subprocess.run(["pluginkit", "-mA", "-p", "com.apple.Safari.web-extension"],
                             capture_output=True, text=True).stdout.strip()
        blockers = subprocess.run(["pluginkit", "-mA", "-p", "com.apple.Safari.content-blocker"],
                                  capture_output=True, text=True).stdout.strip()
        return {"profile": "user default", "web_extensions": ext.splitlines(), "content_blockers": blockers.splitlines()}

    def reset_state(self, multi=False):
        shutil.rmtree(HOME / "Library/Containers/com.apple.Safari/Data/Library/Saved Application State",
                      ignore_errors=True)

    def launch(self, url, run_dir):
        osascript('tell application "Safari" to activate', timeout=30)
        time.sleep(3)
        # Whatever Safari opened at launch (start page, restored windows) is closed.
        osascript('tell application "Safari" to close every window')
        t = time.time()
        osascript(f'tell application "Safari" to make new document with properties {{URL:"{url}"}}')
        return t

    def open_tab(self, url):
        osascript('tell application "Safari" to tell front window to set current tab to '
                  f'(make new tab at end of tabs with properties {{URL:"{url}"}})')

    def selected_url(self):
        return self._ask("URL of current tab of front window")

    def quit(self):
        if self.running():
            osascript('tell application "Safari" to close every window')
        super().quit()


class Chrome(Browser):
    name, process, script_name = "Chrome", "Google Chrome", "Google Chrome"
    resizes_by_script = True
    app = Path("/Applications/Google Chrome.app")
    services = ("GoogleUpdater",)
    flags = ("--no-first-run", "--no-default-browser-check", "--use-mock-keychain",
             "--disable-search-engine-choice-screen")

    def __init__(self):
        self.profile = None

    def settings(self):
        return {"profile": "fresh --user-data-dir per session", "flags": list(self.flags)}

    def reset_profile(self, session_dir):
        self.profile = session_dir / "chrome-profile"
        shutil.rmtree(self.profile, ignore_errors=True)
        self.profile.mkdir(parents=True)

    def launch(self, url, run_dir):
        t = time.time()
        subprocess.run(["open", "-na", str(self.app), "--args", f"--user-data-dir={self.profile}", *self.flags, url],
                       check=True)
        return t

    def open_tab(self, url):
        osascript(f'tell application "Google Chrome" to tell front window to make new tab with properties {{URL:"{url}"}}')


class Ardia(Browser):
    name, process, script_name = "Ardia", "Ardia", "Ardia"
    app = Path("/Applications/Ardia.app")
    data = HOME / "Library/Application Support/com.ardia.browser"
    session = data / "session.json"
    cache = HOME / "Library/Caches/com.ardia.browser"
    # A pending restore survives a hard kill; the next session start finishes it.
    pending = BUILD / "ardia-restore.json"
    # Chromium website and prediction state: moved aside at session start for a fresh profile,
    # put back at the end. Built-in extensions and preferences stay (documented).
    website_data = ("Cookies", "Cookies-journal", "Cache", "Code Cache", "GPUCache", "DawnGraphiteCache",
                    "DawnWebGPUCache", "Local Storage", "Session Storage", "IndexedDB", "Service Worker",
                    "File System", "History", "History-journal", "Network Persistent State", "DIPS", "DIPS-wal",
                    "Favicons", "Favicons-journal", "Shared Dictionary", "SharedStorage", "WebStorage",
                    "Network Action Predictor", "Network Action Predictor-journal", "Site Characteristics Database",
                    "Top Sites", "Top Sites-journal", "Visited Links", "Ardia Tab History", "Trust Tokens",
                    "Trust Tokens-journal", "TransportSecurity", "Reporting and NEL", "Reporting and NEL-journal")

    def __init__(self):
        self.backup = None

    def settings(self):
        s = json.loads(self.session.read_text())["settings"]
        keep = ("restoreSession", "openLinksInLittleArdia", "cleanUpInactiveTabsAfterMinutes")
        return {"profile": "website data moved aside per session", **{k: s.get(k) for k in keep}}

    def reset_profile(self, session_dir):
        self.quit()
        self.backup = session_dir / "ardia-backup"
        self.backup.mkdir(parents=True, exist_ok=True)
        shutil.copy2(self.session, self.backup / "session.json")
        default = self.data / "Chromium/Default"
        moved = []
        for name in self.website_data:
            if (default / name).exists():
                shutil.move(str(default / name), str(self.backup / name))
                moved.append(name)
        if self.cache.exists():
            shutil.move(str(self.cache), str(self.backup / "Caches"))
            moved.append("Caches")
        (self.backup / "moved.json").write_text(json.dumps(moved))
        self.pending.parent.mkdir(parents=True, exist_ok=True)
        self.pending.write_text(json.dumps({"backup": str(self.backup)}))

    def restore_profile(self):
        self.quit()  # never touch the profile under a running or dying Ardia
        if self.running():
            raise RuntimeError("Ardia is still running; its profile was not restored")
        backup = self.backup
        if backup is None and self.pending.exists():
            backup = Path(json.loads(self.pending.read_text())["backup"])
        if not backup or not backup.exists():
            return
        moved = set(json.loads((backup / "moved.json").read_text())) if (backup / "moved.json").exists() else set()
        default = self.data / "Chromium/Default"
        for name in self.website_data + ("Caches",):
            target = self.cache if name == "Caches" else default / name
            # Remove whatever the benchmark created, then put back the original if there was one.
            if target.is_dir():
                shutil.rmtree(target, ignore_errors=True)
            elif target.exists():
                target.unlink()
            if name in moved and (backup / name).exists():
                shutil.move(str(backup / name), str(target))
        if (backup / "session.json").exists():
            shutil.copy2(backup / "session.json", self.session)
        self.pending.unlink(missing_ok=True)

    def reset_state(self, multi=False):
        # Session restore is off, so saved tabs are ignored at launch. Only settings and the window
        # frame change; Ardia rejects a hand-edited window with no tabs as unreadable.
        s = json.loads(self.session.read_text())
        s["settings"]["restoreSession"] = False
        s["settings"]["openLinksInLittleArdia"] = False
        self.session.write_text(json.dumps(s))
        subprocess.run(["defaults", "write", "com.ardia.browser", "ArdiaLastWindowFrame",
                        cocoa_frame_string(self.frame(multi))], check=True)

    def place_window(self, multi=False, nudge=False):
        pass  # Ardia's dictionary has no bounds; set through its saved frame before launch


def make(name, oriv_disable=()):
    if name.startswith("Oriv+"):
        arm = ORIV_ARMS[name.partition("+")[2]]
        return Oriv(tuple(oriv_disable) + tuple(arm.get("disable", ())), arm.get("env"), name,
                    arm.get("privacy_rules"))
    return {"Oriv": lambda: Oriv(oriv_disable), "OrivRelease": OrivRelease, "Safari": Safari, "Chrome": Chrome,
            "Ardia": Ardia, "WKHost": WKHost}[name]()


ALL = ["Oriv", "Safari", "Chrome", "Ardia"]
CHOICES = ALL + ["OrivRelease", "WKHost"] + [f"Oriv+{arm}" for arm in ORIV_ARMS]
# Never running when a session starts or during preflight.
FORBIDDEN = ["Oriv", "Oriv-Bench", "Oriv-Release", "Oriv-Compare", "Oriv-Dev", "Safari", "Google Chrome", "Ardia",
             "WKHost"]
# Other apps that must not run during a measurement (preflight fails); the campaign quits and reopens them.
# Oriv Pulse samples every process, and while it runs Oriv also writes a site list for it each second.
QUIET_APPS = ["Oriv Pulse"]
