"""browserbench: reproducible cross-browser measurements. See docs/benchmarking.md.

  python3 -m scripts.bench.browserbench prepare
  python3 -m scripts.bench.browserbench preflight
  python3 -m scripts.bench.browserbench session --workloads speedometer            # 8 rounds, 4 browsers
  python3 -m scripts.bench.browserbench session --browsers Oriv --workloads idle --label noise   # step 4
  python3 -m scripts.bench.browserbench noise build/browserbench/runs/<noise-session>
  python3 -m scripts.bench.browserbench report build/browserbench/runs/<session> [--noise noise.json]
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

from . import config, meter, runner, schedule, suites
from .browsers import ALL, CHOICES, FORBIDDEN, QUIET_APPS, make, screen
from .server import start

# One well-known place for the display mode to restore, so a session killed hard is
# undone by the next invocation.
DISPLAY_STATE = config.BUILD / "display-state.json"


def restore_display():
    if DISPLAY_STATE.exists():
        r = subprocess.run([str(config.METER), "display", "--restore", "--state", str(DISPLAY_STATE)],
                           capture_output=True, text=True)
        if r.returncode == 0:
            DISPLAY_STATE.unlink()
        else:
            print("could not restore the display mode:", r.stderr or r.stdout, file=sys.stderr)


def cmd_prepare(_):
    suites.prepare()
    meter.ensure_built()
    subprocess.run([str(config.ROOT / "scripts/bench/build-bench.sh")], check=True)
    print("ready:", meter.version(), config.ORIV_BENCH_APP)


def cmd_preflight(args):
    restore_display()
    report = meter.preflight(window_s=args.window, forbid=FORBIDDEN + QUIET_APPS)
    print(json.dumps(report, indent=1))
    sys.exit(0 if report.get("pass") else 1)


def _terminate(signum, _frame):
    raise SystemExit(f"stopped by signal {signum}")


def stale(app, *sources):
    """True when the app is missing or older than any source file it is built from."""
    info = app / "Contents/Info.plist"
    if not info.exists():
        return True
    # An incremental build relinks the executable but may leave Info.plist untouched.
    built = max([info.stat().st_mtime] + [p.stat().st_mtime for p in (app / "Contents/MacOS").glob("*")])
    for src in sources:
        for path in (config.ROOT / src).rglob("*"):
            if path.is_file() and path.suffix in (".swift", ".js", ".json", ".yml", ".plist", ".entitlements",
                                                  ".orivrules") \
                    and path.stat().st_mtime > built:
                return True
    return False


APP_SOURCES = ("Apps", "Packages/BrowserKit/Sources", "project.yml")


def cmd_session(args):
    restore_display()  # from a session that was killed before it could clean up
    make("Ardia").restore_profile()  # likewise: a pending Ardia restore after a hard kill
    if args.smoke:
        config.TIMING.update(launch_settle=6, idle_warmup=5, idle_window=10, tab_interval=1, load_window=20,
                             settled_window=10, single_load=10, single_settled=10, long_minute=4,
                             profile_settle=15, baseline=10)
    runner.IGNORE_PREFLIGHT = args.ignore_preflight
    # Never measure a stale build.
    if any(n == "Oriv" or n.startswith("Oriv+") for n in args.browsers) and stale(config.ORIV_BENCH_APP, *APP_SOURCES):
        subprocess.run([str(config.ROOT / "scripts/bench/build-bench.sh")], check=True)
    if "OrivRelease" in args.browsers and stale(config.ORIV_RELEASE_APP, *APP_SOURCES):
        subprocess.run([str(config.ROOT / "scripts/bench/build-release.sh")], check=True)
    if "WKHost" in args.browsers and stale(config.WKHOST_APP, "tools/wkhost"):
        subprocess.run([str(config.ROOT / "scripts/bench/build-wkhost.sh")], check=True)
    suites.prepare([w for w in args.workloads if w in runner.SPEED])
    meter.ensure_built()
    label = args.label or "-".join(args.workloads)[:40]
    session_dir = config.RUNS_DIR / f"{datetime.now():%Y%m%d-%H%M%S}-{label}"
    session_dir.mkdir(parents=True)
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, _terminate)  # run the cleanup below on kill or a closed terminal
    browsers = {n: make(n, args.oriv_disable) for n in args.browsers}
    meta = {"label": label, "args": {k: v for k, v in vars(args).items() if k != "func"}, "meter": meter.version(),
            "timing": config.TIMING, "viewport": config.VIEWPORT, "suites": config.SUITES, "sites": config.SITES,
            "started": time.time(), "calibration": {}, "first_launch": {},
            "browsers": {n: {**b.info(), "settings": None} for n, b in browsers.items()},
            "trusted": not (args.ignore_preflight or args.smoke)}
    (session_dir / "session.json").write_text(json.dumps(meta, indent=1, default=str))
    server, state = start(config.SUITES_DIR)
    # No display or idle sleep for as long as this process lives, even if it is killed.
    awake = subprocess.Popen(["caffeinate", "-dimsu", "-w", str(os.getpid())])
    ctx = runner.Context(session_dir, server.server_port, state, browsers)
    counter = [0]
    reset = []

    def run_dir(tag, name, workload):
        counter[0] += 1
        return session_dir / f"{counter[0]:03d}-{tag}-{name}-{workload.replace(':', '_')}"

    try:
        # Native display mode for every session; fixed 60 Hz for MotionMark.
        mode = args.mm_mode if "motionmark" in args.workloads and not args.native_fps else args.display_mode
        runner.REQUIRED_MODE = mode
        r = subprocess.run([str(config.METER), "display", "--set", mode, "--state", str(DISPLAY_STATE)],
                           capture_output=True, text=True)
        if r.returncode:
            raise SystemExit(f"could not set the display to {mode}: {r.stderr or r.stdout}")
        meta["display"] = json.loads(r.stdout) if r.stdout.strip().startswith("{") else r.stdout
        time.sleep(3)
        meta["screen"] = screen()
        for name in FORBIDDEN:
            subprocess.run(["pkill", "-x", name], capture_output=True)  # nothing may already be running
        time.sleep(2)
        print("baseline (no browser) ...", flush=True)
        runner.baseline(ctx, run_dir("baseline", "none", "baseline"), config.TIMING["baseline"])
        for name, b in browsers.items():
            print(f"{name}: profile reset and first-launch settle ...", flush=True)
            # Oriv arms share one container: reset it once, so each arm's compiled lists survive.
            shared = getattr(b, "container", None)
            if shared is None or shared not in [getattr(r, "container", None) for r in reset]:
                b.reset_profile(session_dir)
            reset.append(b)
            meta["first_launch"][name] = runner.settle_profile(ctx, b, config.TIMING["profile_settle"])
            meta["calibration"][name] = runner.calibrate_viewport(ctx, b)
            print(f"  viewport calibrated: {meta['calibration'][name]['viewport']}", flush=True)
        meta["browsers"] = {n: {**b.info(), "settings": b.settings(), "windows": b.windows}
                            for n, b in browsers.items()}
        (session_dir / "session.json").write_text(json.dumps(meta, indent=1, default=str))

        def run_round(workload, order, round_no, warmup=False):
            ok = True
            for name in order:
                tag = "warmup" if warmup else f"r{round_no}"
                print(f"{tag} {name} {workload} ...", end=" ", flush=True)
                rec = runner.run(ctx, name, workload, run_dir(tag, name, workload), round_no, warmup)
                score = (rec.get("result") or {}).get("score")
                print("ok" if rec["ok"] else f"INVALID: {rec.get('error')}", f"score={score:.4g}" if score else "",
                      flush=True)
                ok = ok and rec["ok"]
            return ok

        meta["balance"] = {}
        for workload in args.workloads:
            names = [n for n in args.browsers if browsers[n].live_sites or workload not in runner.LIVE]
            if args.warmup:
                # Every browser must enter round 1 equally warm.
                for name in names:
                    for attempt in range(3):
                        if run_round(workload, [name], 0, warmup=True):
                            break
                    else:
                        raise SystemExit(f"{name}: warm-up for {workload} failed three times")
            if args.smoke:  # pipeline checks only: exactly the requested rounds
                orders, note = schedule.rounds(names, args.rounds), "smoke: balance not required"
            elif args.minimal:
                # One Latin square: every browser once in every position (and, for an even number
                # of browsers, after every other browser once).
                orders = schedule.williams(names)[:len(names)]
                note = f"minimal: one Latin square of {len(names)} rounds"
            else:
                orders, note = schedule.balanced_rounds(names, args.rounds)
            print(f"{workload}: {len(orders)} rounds over {names} ({note})", flush=True)
            failed = [(r, o) for r, o in enumerate(orders, 1) if not run_round(workload, o, r)]
            next_round, reruns = len(orders) + 1, 0
            while failed and reruns < args.max_reruns:
                _, order = failed.pop(0)
                if not run_round(workload, order, next_round):
                    failed.append((next_round, order))
                next_round += 1
                reruns += 1
            meta["balance"][workload] = {
                "rounds": len(orders), "browsers": names, "note": note, "reruns": reruns,
                "unrecovered_rounds": len(failed),
                "balanced": not failed}  # a round lost for good breaks the Latin-square balance
            if failed:
                print(f"{workload}: {len(failed)} round(s) still invalid after {reruns} re-runs; "
                      "order balance is lost", flush=True)
    finally:
        for name in FORBIDDEN:
            subprocess.run(["pkill", "-x", name], capture_output=True)
        for b in reset:
            try:
                b.restore_profile()
            except Exception as e:  # noqa: BLE001 - report and keep cleaning up
                print(f"{b.name}: could not restore the profile: {e}", file=sys.stderr)
        restore_display()
        awake.terminate()
        server.shutdown()
        meta["finished"] = time.time()
        (session_dir / "session.json").write_text(json.dumps(meta, indent=1, default=str))
    print("session:", session_dir)
    from . import report
    report.write(session_dir)


def cmd_revalidate(args):
    """Re-judge runs discarded only for contamination under the current rule (same rule for every
    run and browser). The original verdict is kept in the run file."""
    from . import analysis
    changed = 0
    for run_json in sorted(args.session.glob("*/run.json")):
        rec = json.loads(run_json.read_text())
        error = rec.get("error") or ""
        # Contamination is checked last, so an error that starts with it had no other problem.
        if rec.get("ok") or not error.startswith("contaminated:"):
            continue
        result = analysis.analyze_run(run_json.parent)
        if result["contaminated"]:
            continue
        rec.setdefault("revalidated", []).append({"at": time.time(), "previous_error": error})
        rec["ok"], rec["error"] = True, None
        run_json.write_text(json.dumps(rec, indent=1, default=str))
        changed += 1
        print("revalidated", run_json.parent.name, "| was:", error)
    print(f"{changed} run(s) revalidated")


def cmd_noise(args):
    from . import report
    report.noise(args.session)


def cmd_report(args):
    from . import report
    report.write(args.session, noise_path=args.noise)


def main():
    p = argparse.ArgumentParser(prog="browserbench", description=__doc__,
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(required=True)
    sub.add_parser("prepare").set_defaults(func=cmd_prepare)
    pf = sub.add_parser("preflight")
    pf.add_argument("--window", type=int, default=10)
    pf.set_defaults(func=cmd_preflight)
    s = sub.add_parser("session")
    s.add_argument("--browsers", nargs="+", default=ALL, choices=CHOICES)
    s.add_argument("--workloads", nargs="+", required=True, choices=runner.WORKLOADS)
    s.add_argument("--rounds", type=int, default=8, help="rounded to whole Williams squares")
    s.add_argument("--warmup", type=int, default=1, help="1: one discarded warm-up run per browser first")
    s.add_argument("--max-reruns", type=int, default=3, help="invalid rounds re-run at the end")
    s.add_argument("--minimal", action="store_true", help="one Latin square: as many rounds as browsers")
    s.add_argument("--native-fps", action="store_true", help="MotionMark at ProMotion; never compare engines")
    s.add_argument("--mm-mode", default=config.MOTIONMARK_DISPLAY_MODE, help="display mode for MotionMark sessions")
    s.add_argument("--display-mode", default=config.DISPLAY_MODE, help="display mode for all other sessions")
    s.add_argument("--oriv-disable", nargs="*", default=[], help="ORIV_BENCH_DISABLE switches")
    s.add_argument("--label")
    s.add_argument("--smoke", action="store_true", help="short timings to check the harness only")
    s.add_argument("--ignore-preflight", action="store_true",
                   help="harness checks on a busy machine; results are marked untrusted")
    s.set_defaults(func=cmd_session)
    rv = sub.add_parser("revalidate", help="re-judge contamination-only discards under the current rule")
    rv.add_argument("session", type=Path)
    rv.set_defaults(func=cmd_revalidate)
    n = sub.add_parser("noise", help="validation step 4: spread of a single-browser session")
    n.add_argument("session", type=Path)
    n.set_defaults(func=cmd_noise)
    rp = sub.add_parser("report")
    rp.add_argument("session", type=Path)
    rp.add_argument("--noise", type=Path, help="noise.json from `noise`; differences below it are not stated")
    rp.set_defaults(func=cmd_report)
    args = p.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
