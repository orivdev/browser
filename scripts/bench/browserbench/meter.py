"""Thin wrapper around tools/oriv-meter."""
import json
import subprocess
import time
from pathlib import Path

from .config import METER, ROOT, SAMPLE_INTERVAL_MS


def ensure_built():
    """Always ask cargo: a no-op when current, a rebuild when the sources changed."""
    cargo = Path.home() / ".cargo/bin/cargo"
    subprocess.run([str(cargo if cargo.exists() else "cargo"), "build", "--release", "--quiet", "--manifest-path",
                    str(ROOT / "tools/oriv-meter/Cargo.toml")], check=True)
    return METER


def version():
    return subprocess.run([str(METER), "--version"], capture_output=True, text=True).stdout.strip()


def preflight(window_s=10, forbid=(), require_mode=None):
    cmd = [str(METER), "preflight", "--json", "--window-s", str(window_s),
           # WindowServer composites every window (widgets included). It is measured and reported
           # separately against the no-browser baseline, never as outside load.
           "--allow-process", "WindowServer",
           # Re-check system CPU in place for up to 30 s rather than failing the whole preflight:
           # this Mac idles near the 3% limit, and each harness retry costs 40 s.
           "--wait-s", "30"]
    if require_mode:
        cmd += ["--require-mode", require_mode]
    from .config import THERMAL_ALLOW_FAIR
    if THERMAL_ALLOW_FAIR:
        cmd.append("--allow-thermal-fair")
    for name in forbid:
        cmd += ["--forbid-process", name]
    r = subprocess.run(cmd, capture_output=True, text=True)
    try:
        report = json.loads(r.stdout)
    except ValueError:
        report = {"pass": False, "error": (r.stderr or r.stdout)[-2000:]}
    report.setdefault("pass", r.returncode == 0)
    return report


class Sampler:
    """Runs `oriv-meter sample` for one browser; marks go to its stdin."""

    def __init__(self, roots, out, services=(), include_windowserver=True, interval_ms=SAMPLE_INTERVAL_MS):
        cmd = [str(METER), "sample", "--interval-ms", str(interval_ms), "--out", str(out)]
        if include_windowserver:
            cmd.append("--include-windowserver")  # read at marks only
        for name in roots:
            cmd += ["--root-name", name]
        for name in services:
            cmd += ["--service-name", name]
        self.err = open(str(out) + ".stderr", "w")
        self.proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stderr=self.err, text=True)
        self.marks = []
        time.sleep(0.5)
        if self.proc.poll() is not None:
            raise RuntimeError(f"oriv-meter exited early; see {out}.stderr")

    def mark(self, label):
        if self.proc.poll() is not None:
            raise BrokenPipeError(f"oriv-meter exited with {self.proc.returncode}")
        self.marks.append((label, time.time()))
        self.proc.stdin.write(f"mark {label}\n")
        self.proc.stdin.flush()

    def stop(self):
        try:
            self.proc.stdin.close()
            self.proc.wait(timeout=15)
        except subprocess.TimeoutExpired:
            self.proc.terminate()
            self.proc.wait(timeout=5)
        self.err.close()
