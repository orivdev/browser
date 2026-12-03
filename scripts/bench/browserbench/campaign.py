"""Unattended benchmark campaign: quiet the machine, validate the tools, run every session,
then put the machine back exactly as it was. See docs/benchmarking.md, "Campaign".

  nohup python3 -m scripts.bench.browserbench.campaign > build/browserbench/campaign.log 2>&1 &

Machine changes are recorded in build/browserbench/campaign-state.json before they are made,
and undone in `finally` (also on SIGTERM/SIGHUP). `--restore-only` undoes a killed campaign.
"""
import argparse
import json
import os
import signal
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

from . import config
from .browsers import QUIET_APPS

STATE = config.BUILD / "campaign-state.json"
PY = sys.executable
# Background helpers that would restart what we stop (paused with SIGSTOP, resumed with SIGCONT).
KEEPERS = ["keep-orbstack-ready"]
# open-fimra's autodeploy runs `orb start` and builds every 300 s unless its lock is held.
AUTODEPLOY_LOCK = Path.home() / ".config/open-fimra/autodeploy.lock"


def _hold_autodeploy_lock():
    """Hold the autodeploy lock for the campaign (released in restore). Returns the pid file."""
    if not AUTODEPLOY_LOCK.exists() or sh("which", "flock")[0]:
        return None
    holder = subprocess.Popen(["flock", str(AUTODEPLOY_LOCK), "sleep", "172800"], start_new_session=True,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    pid_file = config.BUILD / "autodeploy-lock.pid"
    pid_file.write_text(str(holder.pid))
    log("autodeploy lock requested by", holder.pid)
    return str(pid_file)

# Core scope (chosen November 2026). Validation first: its noise floor feeds every report.
SESSIONS = [
    ("validation", ["--browsers", "Oriv", "OrivRelease", "--workloads", "idle", "speedometer"]),
    ("validation-speed", ["--browsers", "Oriv", "OrivRelease", "--workloads", "speedometer"]),
    ("speedometer", ["--workloads", "speedometer"]),
    ("resources", ["--workloads", "idle", "fixtures"]),
    ("live-sites", ["--browsers", "Oriv", "Chrome", "Ardia", "--workloads", "sites-still", "sites-animated"]),
    ("jetstream", ["--workloads", "jetstream"]),
    ("motionmark", ["--workloads", "motionmark"]),
]


# Time-boxed plan (chosen 29 Nov 2026): minimal rounds, no warm-up rounds, combined sessions.
FAST = ["--minimal", "--warmup", "0", "--max-reruns", "1"]
FAST_SESSIONS = [
    ("fixtures-live", ["--workloads", "fixtures", "sites-still", "sites-animated", *FAST]),
    ("speed-suites", ["--workloads", "jetstream", "motionmark", *FAST]),
    ("motionmark", ["--workloads", "motionmark", *FAST]),
    ("jetstream", ["--workloads", "jetstream", *FAST]),
]

# December 2026 plan, step 3: one controlled Speedometer session in place of the one-off ablation.
# "engine" separates the engine version (WKHost vs Safari) from Oriv's own cost (Oriv vs WKHost);
# "rules" tests whether the block-list cost scales with the number of rules. About 1.6 h each.
CONTROLLED = ["--workloads", "speedometer", "--minimal", "--warmup", "1", "--max-reruns", "1"]
CONTROLLED_SESSIONS = [
    ("engine", ["--browsers", "Safari", "WKHost", "Oriv", "Oriv+noblock", "Oriv+alloff", *CONTROLLED]),
    ("rules", ["--browsers", "Oriv", "Oriv+rules0", "Oriv+rules100k", "Oriv+noexceptions", "Oriv+nocosmetics",
               *CONTROLLED]),
]
# Step 5: background tabs after WebKit's 8-minute grace period (15-minute runs, about 4.5 h).
LONG_SESSIONS = [
    ("long-settle", ["--browsers", "Oriv", "Oriv+live12", "Chrome", "Ardia", "--workloads", "long-settle",
                     "--minimal", "--warmup", "0", "--max-reruns", "1"]),
]
# 3 December 2026: step 4's list rebuild against the previous lists, then step 5 again with an
# earlier-discard arm in place of live12 (about 6.5 h).
LISTS_SESSIONS = [
    ("lists", ["--browsers", "Oriv", "Oriv+oldrules", "Oriv+rules0", "Oriv+noblock", *CONTROLLED]),
]
DISCARD_SESSIONS = [
    ("long-settle", ["--browsers", "Oriv", "Oriv+discard3m", "Chrome", "Ardia", "--workloads", "long-settle",
                     "--minimal", "--warmup", "0", "--max-reruns", "1"]),
]
PLANS = {"full": SESSIONS, "fast": FAST_SESSIONS, "controlled": CONTROLLED_SESSIONS, "long": LONG_SESSIONS,
         "overnight": CONTROLLED_SESSIONS + LONG_SESSIONS,  # steps 3 and 5 in one quiet machine state
         "lists-discard": LISTS_SESSIONS + DISCARD_SESSIONS}


def log(*parts):
    print(f"{datetime.now():%Y-%m-%d %H:%M:%S}", *parts, flush=True)


def sh(*cmd, timeout=600):
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, cwd=config.ROOT)
    except subprocess.TimeoutExpired:
        return 124, f"timed out after {timeout} s"  # never let one hung tool end the campaign
    return r.returncode, (r.stdout + r.stderr).strip()


def quiet():
    """Stop simulators and OrbStack, pause their keepers. Records everything first.
    If a state file already exists (an earlier quiet() not yet restored), it is kept as the
    true "before" state and only the stopping is repeated."""
    if STATE.exists():
        state = json.loads(STATE.read_text())
        log("keeping the recorded machine state:", state)
        for pid in state.get("keepers", []):
            try:
                os.kill(pid, signal.SIGSTOP)
            except ProcessLookupError:
                pass
        if sh("orb", "status")[1].strip().lower() == "running":
            log("orb stop:", sh("orb", "stop", timeout=300))
        _quit_orbstack_app()
        quit_apps = _quit_quiet_apps()
        known = {a["command"] for a in state.get("quiet_apps", [])}
        state.setdefault("quiet_apps", []).extend(a for a in quit_apps if a["command"] not in known)
        STATE.write_text(json.dumps(state, indent=1))
        return
    booted = []
    code, out = sh("xcrun", "simctl", "list", "devices", "booted", "-j", timeout=120)
    if code == 0:
        for runtime in json.loads(out).get("devices", {}).values():
            booted += [d["udid"] for d in runtime if d.get("state") == "Booted"]
    keepers = []
    for name in KEEPERS:
        code, out = sh("pgrep", "-f", name)
        keepers += [int(p) for p in out.split()] if code == 0 else []
    orb_running = sh("orb", "status")[1].strip().lower() == "running"
    app_running = sh("pgrep", "-x", "OrbStack")[0] == 0
    quiet_apps = [{"name": name, "command": cmd} for name in QUIET_APPS for cmd in _commands_of(name)]
    state = {"booted_simulators": booted, "keepers": keepers, "orbstack_was_running": orb_running,
             "orbstack_app_was_running": app_running, "quiet_apps": quiet_apps, "quieted_at": time.time()}
    STATE.parent.mkdir(parents=True, exist_ok=True)
    STATE.write_text(json.dumps(state, indent=1))
    state["autodeploy_lock_pid_file"] = _hold_autodeploy_lock()
    STATE.write_text(json.dumps(state, indent=1))
    log("machine state:", state)
    for pid in keepers:
        os.kill(pid, signal.SIGSTOP)
    if orb_running:
        log("orb stop:", sh("orb", "stop", timeout=300))
    for udid in booted:
        log("simulator shutdown:", udid, sh("xcrun", "simctl", "shutdown", udid, timeout=300))
    sh("pkill", "-x", "Simulator")
    _quit_orbstack_app()
    _quit_quiet_apps()


def _commands_of(name):
    """Full command lines of running processes with this exact name (to reopen them identically)."""
    code, out = sh("pgrep", "-x", name)
    if code:
        return []
    return [sh("ps", "-ww", "-o", "command=", "-p", pid)[1] for pid in out.split()]


def _quit_quiet_apps():
    """Quit apps that must not run during measurements (QUIET_APPS). Returns what was running."""
    found = []
    for name in QUIET_APPS:
        commands = _commands_of(name)
        if not commands:
            continue
        found += [{"name": name, "command": c} for c in commands]
        sh("osascript", "-e", f'quit app "{name}"', timeout=60)
        time.sleep(5)
        sh("pkill", "-x", name)
        log(f"{name} quit")
    return found


def _reopen(app):
    """Reopen a quit app in the background with its original arguments."""
    command = app["command"]
    bundle, sep, rest = command.partition(".app/Contents/MacOS/")
    if not sep:
        log(f"{app['name']}: cannot reopen from {command!r}")
        return
    args = rest[len(app["name"]):].split()  # executable name, then its arguments
    log(f"{app['name']} reopen:", sh("open", "-g", "-a", bundle + ".app", *(["--args", *args] if args else []),
                                    timeout=120))


def _quit_orbstack_app():
    """The stopped VM leaves OrbStack's app running; preflight treats it as a VM runtime."""
    if sh("pgrep", "-x", "OrbStack")[0] == 0:
        sh("osascript", "-e", 'quit app "OrbStack"', timeout=60)
        time.sleep(5)
        sh("pkill", "-x", "OrbStack")
        log("OrbStack app quit")


def restore():
    """Undo quiet(). Safe to call more than once."""
    if not STATE.exists():
        return
    state = json.loads(STATE.read_text())
    if state.get("orbstack_app_was_running") or state.get("orbstack_was_running"):
        log("OrbStack app:", sh("open", "-g", "-a", "OrbStack", timeout=120))
        time.sleep(10)
    if state.get("orbstack_was_running"):
        log("orb start:", sh("orb", "start", timeout=600))
    for pid in state.get("keepers", []):
        try:
            os.kill(pid, signal.SIGCONT)
        except ProcessLookupError:
            pass
    for app in state.get("quiet_apps", []):
        _reopen(app)
    for udid in state.get("booted_simulators", []):
        log("simulator boot:", udid, sh("xcrun", "simctl", "boot", udid, timeout=600))
    lock_pid_file = state.get("autodeploy_lock_pid_file")
    if lock_pid_file and Path(lock_pid_file).exists():
        # A held `flock` on open-fimra's autodeploy.lock paused deploys; releasing it resumes them.
        try:
            pid = int(Path(lock_pid_file).read_text().strip())
            try:
                os.killpg(pid, signal.SIGTERM)  # flock and its sleep (own session)
            except (ProcessLookupError, PermissionError):
                os.kill(pid, signal.SIGTERM)
            log("autodeploy lock released")
        except (ProcessLookupError, ValueError):
            pass
        Path(lock_pid_file).unlink()
    STATE.unlink()
    log("machine restored")


def accuracy(out_dir):
    """Validation steps 1-2: the sampler against ps/footprint and calibrated loads."""
    results = {}
    code, out = sh(str(config.METER), "calibrate", "--check", timeout=900)
    results["calibrate"] = {"pass": code == 0, "output": out[-4000:]}
    finder = sh("pgrep", "-x", "Finder")[1].split()
    if finder:
        code, out = sh(str(config.METER), "validate", "--pid", finder[0], timeout=300)
        if code == 124:
            # footprint (the reference) waits on a "Developer Tools Access" password dialog when
            # macOS wants authorisation to inspect another process (2 Dec 2026). Nobody is there
            # to answer, and the dialog would sit over every browser window, so cancel any that
            # appeared during this check. The meter is unchanged since its last passing run.
            sh("pkill", "-x", "footprint")
            for pid in sh("pgrep", "-x", "SecurityAgent")[1].split():
                elapsed = _elapsed_s(pid)
                if elapsed is not None and elapsed <= 320:
                    sh("kill", "-9", pid)
                    log("cancelled a Developer Tools Access dialog raised by footprint")
            results["validate"] = {"pass": None, "skipped": "footprint did not respond", "output": out}
        else:
            results["validate"] = {"pass": code == 0, "output": out[-4000:]}
    (out_dir / "accuracy.json").write_text(json.dumps(results, indent=1))
    log("accuracy:", {k: v["pass"] for k, v in results.items()})
    return results


def merge_noise(sources, out_dir):
    """One noise floor from every validation session (idle from one, Speedometer from another)."""
    merged = {}
    for session in sources:
        sh(PY, "-m", "scripts.bench.browserbench", "noise", str(session))
        if (session / "noise.json").exists():
            merged.update(json.loads((session / "noise.json").read_text()))
    if not merged:
        return None
    path = out_dir / "noise.json"
    path.write_text(json.dumps(merged, indent=1))
    log("noise floor:", path, len(merged), "measures")
    return path


def _elapsed_s(pid):
    """Seconds since a process started (ps etime: [[dd-]hh:]mm:ss), or None."""
    code, out = sh("ps", "-o", "etime=", "-p", str(pid))
    if code or not out:
        return None
    days, _, clock = out.strip().rpartition("-")
    parts = [int(x) for x in clock.split(":")]
    while len(parts) < 3:
        parts.insert(0, 0)
    return (int(days) if days else 0) * 86400 + parts[0] * 3600 + parts[1] * 60 + parts[2]


def newest_session(label, after):
    found = [p for p in config.RUNS_DIR.glob(f"*-{label}") if p.stat().st_mtime >= after]
    return max(found, key=lambda p: p.stat().st_mtime) if found else None


def summarize(out_dir, sessions, accuracy_result):
    lines = [f"# Benchmark campaign {out_dir.name}", "",
             "Each session's full report (tables, paired ratios, per-tab rows, discards) is linked below.", "",
             "## Tool accuracy", ""]
    for k, v in accuracy_result.items():
        verdict = f"skipped ({v['skipped']})" if v.get("skipped") else "pass" if v["pass"] else "FAIL"
        lines.append(f"- {k}: {verdict}")
    lines += ["", "## Sessions", ""]
    for label, info in sessions.items():
        lines.append(f"- **{label}**: exit {info['exit']}, {info['minutes']:.0f} min, "
                     f"{info.get('session') or 'no session directory'}")
    (out_dir / "campaign.md").write_text("\n".join(lines) + "\n")
    log("summary:", out_dir / "campaign.md")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--restore-only", action="store_true")
    p.add_argument("--only", nargs="*", help="labels of the sessions to run")
    p.add_argument("--plan", choices=list(PLANS), default="full")
    p.add_argument("--reuse", nargs="*", default=[], metavar="LABEL=SESSION_DIR",
                   help="completed sessions to use instead of running them (noise floor, reports)")
    args = p.parse_args()
    if args.restore_only:
        restore()
        return
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, lambda s, _f: (_ for _ in ()).throw(SystemExit(f"signal {s}")))
    out_dir = config.BUILD / "campaigns" / f"{datetime.now():%Y%m%d-%H%M%S}"
    out_dir.mkdir(parents=True)
    sessions, noise, noise_sources = {}, None, []
    reused = dict(item.split("=", 1) for item in args.reuse)
    for label, path in reused.items():
        sessions[label] = {"exit": 0, "minutes": 0, "session": path, "reused": True}
        if label.startswith("validation"):
            noise_sources.append(Path(path))
    if noise_sources:
        noise = merge_noise(noise_sources, out_dir)
    try:
        quiet()
        time.sleep(30)  # let the machine settle after stopping things
        acc = accuracy(out_dir)
        for label, extra in PLANS[args.plan]:
            if (args.only and label not in args.only) or label in reused:
                continue
            started = time.time()
            log(f"session {label} starting")
            with open(out_dir / f"{label}.log", "w") as f:
                code = subprocess.run([PY, "-u", "-m", "scripts.bench.browserbench", "session", "--label", label,
                                       *extra], cwd=config.ROOT, stdout=f, stderr=subprocess.STDOUT).returncode
            session = newest_session(label, started)
            sessions[label] = {"exit": code, "minutes": (time.time() - started) / 60,
                               "session": str(session) if session else None}
            log(f"session {label} finished: exit {code}, {sessions[label]['minutes']:.0f} min, {session}")
            if label.startswith("validation") and session:
                noise_sources.append(session)
                noise = merge_noise(noise_sources, out_dir)
            if session:
                cmd = [PY, "-m", "scripts.bench.browserbench", "report", str(session)]
                sh(*(cmd + (["--noise", str(noise)] if noise else [])))
            summarize(out_dir, sessions, acc)
    finally:
        restore()
        summarize(out_dir, sessions, locals().get("acc", {}))


if __name__ == "__main__":
    main()
