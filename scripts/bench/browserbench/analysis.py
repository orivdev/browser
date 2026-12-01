"""Turn an oriv-meter JSONL file into exact per-window figures.

A window is the span between two marks. Each mark forces a sample, so a process's
work in the window is its cumulative counters at the end mark minus those at the
start mark. A process born inside the window contributes everything it did since
birth; one that exits inside the window contributes up to its final reading.
"""
import json
from collections import defaultdict
from pathlib import Path

COUNTERS = ("cpu_ns", "p_cpu_ns", "cpu_energy_nj", "wakeups", "instructions", "disk_write_bytes")


def normalized(c):
    """Schema v1/v2 counters -> the fields used here. `wakeups_total` (v2) is the interrupt
    wake-up counter, which already includes package-idle wake-ups; never add the two."""
    out = dict(c)
    out["cpu_energy_nj"] = c.get("cpu_energy_nj", c.get("energy_nj", 0))
    out["wakeups"] = c.get("wakeups_total", c.get("interrupt_wakeups", 0))
    return out
# Outside CPU (percent of one core) allowed above the session's no-browser baseline. This Mac
# idles at about 20% of a core across system daemons, so an absolute limit can't work.
CONTAMINATION_MARGIN_PCT = 10.0
CONTAMINATION_ABSOLUTE_PCT = 30.0  # used only when the session has no baseline run
# With per-process snapshots at the marks (newer runs): an unrelated job shows up as one busy
# process. System services scale up a little under browser load; that is not contamination.
SINGLE_PROCESS_LIMIT_PCT = 25.0
# Chromium browsers make Spotlight/fseventsd index their profile writes: about 50-60% of a core
# above baseline under Speedometer. That is browser-induced cost (reported as such), not
# contamination; an unrelated job is caught by the single-process rule instead.
GROSS_MARGIN_PCT = 100.0
# The harness and its helpers, never counted as outside load.
HARNESS_NAMES = {"python3", "Python", "python3.13", "osascript", "screencapture", "ps", "pgrep", "pkill", "oriv-meter",
                 "caffeinate", "defaults", "open", "killall", "WindowServer", "sips", "zsh", "bash", "sh"}


def top_outside(ps0, ps1, seconds, browser_pids):
    """[(percent of a core, name, pid)] of processes outside the browser, busiest first."""
    rows = []
    for pid, (t1, name) in ps1.items():
        if int(pid) in browser_pids or name in HARNESS_NAMES:
            continue
        t0 = ps0.get(pid, [t1, name])[0] if pid in ps0 else 0.0
        if pid not in ps0:
            continue  # born inside the window: its whole CPU time is unknown-start; ignore
        pct = 100 * (t1 - t0) / seconds
        if pct > 0:
            rows.append((round(pct, 1), name, int(pid)))
    return sorted(rows, reverse=True)


def load(path):
    rows = [json.loads(line) for line in Path(path).read_text().splitlines() if line.strip()]
    header = next((r for r in rows if r["type"] == "header"), {})
    samples = [r for r in rows if r["type"] == "sample"]
    marks = {}
    for r in rows:
        if r["type"] == "mark":
            marks.setdefault(r["label"], r["monotonic_ns"])
    exits = [r for r in rows if r["type"] == "exit"]
    return header, samples, marks, exits


class Series:
    """Cumulative counters per process identity, ordered by time."""

    def __init__(self, samples, exits):
        self.points = defaultdict(list)  # identity -> [(t, counters, gpu_ns, footprint)]
        self.meta = {}
        for s in samples:
            t = s["monotonic_ns"]
            for p in s["processes"]:
                if not p.get("counters"):
                    continue
                key = (p["pid"], p["start_unix_us"])
                self.meta[key] = (p["name"], p["role"])
                c = normalized(p["counters"])
                self.points[key].append((t, c, p.get("gpu_time_ns"), c.get("phys_footprint_bytes", 0)))
        for e in exits:
            key = (e["pid"], e["start_unix_us"])
            if e.get("counters"):
                t = e.get("counters_monotonic_ns") or e["last_seen_monotonic_ns"]
                c = normalized(e["counters"])
                self.meta.setdefault(key, (e["name"], e["role"]))
                pts = self.points[key]
                if not pts or pts[-1][0] < t:
                    pts.append((t, c, e.get("gpu_time_ns"), 0))

    @staticmethod
    def at(points, t):
        """Last reading at or before t, or None."""
        best = None
        for p in points:
            if p[0] <= t:
                best = p
            else:
                break
        return best

    def window(self, a, b):
        """{identity: {counter deltas..., gpu_ns}} for every process alive during [a, b],
        including ones that did nothing (a suspended tab still holds memory)."""
        out = {}
        for key, pts in self.points.items():
            end = self.at(pts, b)
            if end is None:
                continue  # born after the window
            if end[0] < a and not any(p[0] > b for p in pts):
                continue  # gone before the window started
            start = self.at(pts, a)
            d = {k: end[1].get(k, 0) - (start[1].get(k, 0) if start else 0) for k in COUNTERS}
            g0 = start[2] if start and start[2] is not None else 0
            d["gpu_ns"] = (end[2] - g0) if end[2] is not None else 0
            out[key] = d
        return out


def footprint_stats(samples, a, b, include=lambda p: p.get("role") != "service"):
    """Mean and peak of the summed footprint over samples in [a, b]: every process present
    in each sample that `include` accepts (default: all but the associated services)."""
    totals = []
    for s in samples:
        if a <= s["monotonic_ns"] <= b:
            totals.append(sum(p["counters"]["phys_footprint_bytes"] for p in s["processes"]
                              if p.get("counters") and include(p)))
    if not totals:
        return None, None
    return sum(totals) / len(totals), max(totals)


def summarize(deltas, seconds):
    cpu = sum(d["cpu_ns"] for d in deltas)
    wake = sum(d["wakeups"] for d in deltas)
    return {"cpu_pct": 100 * cpu / 1e9 / seconds, "cpu_s": cpu / 1e9, "p_cpu_s": sum(d["p_cpu_ns"] for d in deltas) / 1e9,
            "cpu_energy_j": sum(d["cpu_energy_nj"] for d in deltas) / 1e9,
            "cpu_watts": sum(d["cpu_energy_nj"] for d in deltas) / 1e9 / seconds,
            "wakeups_per_s": wake / seconds, "gpu_ms": sum(d["gpu_ns"] for d in deltas) / 1e6,
            "gpu_pct": 100 * sum(d["gpu_ns"] for d in deltas) / 1e9 / seconds,
            "disk_write_mb": sum(d["disk_write_bytes"] for d in deltas) / 2**20}


def tab_for_pid(tabmap):
    """{webPid: tab} from one ORIV_BENCH_TABS payload."""
    return {t["webPid"]: t for t in (tabmap or {}).get("tabs", []) if t.get("webPid")}


def system_window(samples, a, b, header, browser_cpu_ns, harness_ns=0, baseline_other_pct=None, outside=None):
    """Machine-level figures and the contamination verdict for [a, b]. "Other" CPU is the
    host's busy time minus the browser (with services), the sampler, the harness and
    WindowServer, which composites every app's windows and is reported separately."""
    inside = [s for s in samples if a < s["monotonic_ns"] <= b]
    hz = header.get("host_cpu_tick_hz") or 0
    busy = sum((s.get("host_cpu_delta_ticks") or {}).get(k, 0) for s in inside for k in ("user", "system", "nice"))
    self_ns = sum((s.get("self_cpu_delta") or {}).get(k, 0) for s in inside for k in ("process_cpu_ns", "child_cpu_ns"))
    seconds = (b - a) / 1e9
    host_ns = busy * 1e9 / hz if hz else None
    ws = [s.get("windowserver") or {} for s in inside]
    ws_ns = sum(w.get("cpu_delta_ns") or 0 for w in ws)
    other_pct = None if host_ns is None else \
        100 * (host_ns - browser_cpu_ns - self_ns - harness_ns - ws_ns) / 1e9 / seconds
    thermal = sorted({(s.get("system") or {}).get("thermal_state") for s in inside} - {None})
    pressure_levels = sorted({(s.get("system") or {}).get("thermal_pressure_level") for s in inside} - {None},
                             key=str)
    pressure = sorted({(s.get("system") or {}).get("memory_pressure") for s in inside} - {None})
    swaps = [((s.get("system") or {}).get("swap") or {}).get("used_bytes") for s in inside]
    swaps = [x for x in swaps if x is not None]
    reasons = []
    if outside is not None:
        # Per-process rule (runs with ps snapshots at their marks).
        limit = (baseline_other_pct if baseline_other_pct is not None else CONTAMINATION_ABSOLUTE_PCT) + GROSS_MARGIN_PCT
        busy = [o for o in outside if o[0] > SINGLE_PROCESS_LIMIT_PCT]
        if busy:
            reasons.append("busy outside process: " + ", ".join(f"{n} {p}%" for p, n, _ in busy[:3]))
        if other_pct is not None and other_pct > limit:
            reasons.append(f"other CPU {other_pct:.1f}% of a core (gross limit {limit:.1f})")
    else:
        limit = CONTAMINATION_ABSOLUTE_PCT if baseline_other_pct is None else baseline_other_pct + CONTAMINATION_MARGIN_PCT
        if other_pct is not None and other_pct > limit:
            reasons.append(f"other CPU {other_pct:.1f}% of a core (limit {limit:.1f})")
    # Every run starts nominal (preflight). Warming to "fair" under the browser's own load is part
    # of the measurement; only throttling (serious/critical, or pressure level 2 "heavy" and up)
    # invalidates a window.
    if any(t in ("serious", "critical") for t in thermal):
        reasons.append(f"thermal {thermal}")
    # Pressure level 2 ("heavy") under an all-core suite such as JetStream is this Mac's normal
    # sustained-load behaviour and part of the measurement. Level 3+ (trapping/sleeping) is not.
    if any(str(level) not in ("0", "1", "2", "nominal", "moderate", "heavy") for level in pressure_levels):
        reasons.append(f"thermal pressure {pressure_levels}")
    if any(p != "normal" for p in pressure):
        reasons.append(f"memory pressure {pressure}")
    if len(swaps) > 1 and swaps[-1] > swaps[0]:
        reasons.append(f"swap grew {(swaps[-1] - swaps[0]) / 2**20:.0f} MB")
    induced = None if other_pct is None or baseline_other_pct is None else other_pct - baseline_other_pct
    return {"other_cpu_pct": other_pct, "induced_cpu_pct": induced, "other_cpu_limit_pct": limit,
            "top_outside": (outside or [])[:5],
            "sampler_cpu_pct": 100 * self_ns / 1e9 / seconds if seconds else None,
            "harness_cpu_pct": 100 * harness_ns / 1e9 / seconds if seconds else None,
            "thermal": thermal, "thermal_pressure": pressure_levels, "memory_pressure": pressure,
            "windowserver_cpu_ms": ws_ns / 1e6,
            "windowserver_gpu_ms": sum(w.get("gpu_delta_ns") or 0 for w in ws) / 1e6,
            "contaminated": bool(reasons), "reasons": reasons}


def windows_for(workload):
    """(name, start mark, end mark) pairs measured for a workload."""
    if workload == "idle":
        return [("idle", "idle_start", "idle_end")]
    if workload == "baseline":
        return [("baseline", "idle_start", "idle_end")]
    if workload == "long-settle":
        return [("load", "load_start", "load_end"), ("settle-2-9min", "w1_start", "w1_end"),
                ("settle-12-15min", "w2_start", "w2_end")]
    if workload in ("speedometer", "jetstream", "motionmark"):
        return [("suite", "suite_start", "suite_end")]
    return [("load", "load_start", "load_end"), ("settled", "settled_start", "settled_end")]


_baselines = {}


def session_baseline_other(session_dir):
    """Outside CPU (% of a core) in the session's no-browser baseline window, or None."""
    session_dir = Path(session_dir)
    if session_dir not in _baselines:
        value = None
        for run in sorted(session_dir.glob("*-baseline-none-baseline")):
            try:
                value = analyze_run(run, baseline_other=False)["windows"]["baseline"]["system"]["other_cpu_pct"]
            except Exception:  # noqa: BLE001 - no usable baseline: fall back to the absolute limit
                value = None
        _baselines[session_dir] = value
    return _baselines[session_dir]


def analyze_run(run_dir, baseline_other=None):
    """baseline_other: None looks up the session's baseline; False means no baseline (the
    baseline run itself)."""
    run_dir = Path(run_dir)
    if baseline_other is None:
        baseline_other = session_baseline_other(run_dir.parent)
    elif baseline_other is False:
        baseline_other = None
    rec = json.loads((run_dir / "run.json").read_text())
    header, samples, marks, exits = load(run_dir / "meter.jsonl")
    series = Series(samples, exits)
    tabmaps = rec.get("tabmaps", {})
    out = {"browser": rec["browser"], "workload": rec["workload"], "round": rec["round"], "ok": rec.get("ok"),
           "warmup": rec.get("warmup"), "error": rec.get("error"), "windows": {}}
    for name, m0, m1 in windows_for(rec["workload"]):
        if m0 not in marks or m1 not in marks:
            continue
        a, b = marks[m0], marks[m1]
        seconds = (b - a) / 1e9
        deltas = series.window(a, b)
        main = {k: v for k, v in deltas.items() if series.meta[k][1] != "service"}
        services = {k: v for k, v in deltas.items() if series.meta[k][1] == "service"}
        mean_fp, peak_fp = footprint_stats(samples, a, b)
        win = {"seconds": seconds, **summarize(main.values(), seconds),
               "mem_mb": (mean_fp or 0) / 2**20, "mem_peak_mb": (peak_fp or 0) / 2**20,
               "services": summarize(services.values(), seconds) if services else None,
               "processes": len(main)}
        roles = defaultdict(list)
        for k, d in main.items():
            roles[series.meta[k][1]].append(d)
        win["roles"] = {r: summarize(ds, seconds) for r, ds in roles.items()}
        tabs = tab_for_pid(tabmaps.get(m1) or tabmaps.get("quit"))
        if tabs:
            per_tab, mapped = {}, set()
            order = {t["id"]: i for i, t in enumerate((tabmaps.get(m1) or tabmaps.get("quit") or {}).get("tabs", []))}
            for k, d in main.items():
                tab = tabs.get(k[0])
                if tab and series.meta[k][1] == "webcontent":
                    # Keyed by tab, not host: local fixtures all share 127.0.0.1.
                    label = (f"{order.get(tab['id'], 0):02d} {tab.get('host') or 'blank'}"
                             f"{' (selected)' if tab.get('selected') else ''}")
                    mem, _ = footprint_stats(samples, a, b, lambda p, pid=k[0]: p["pid"] == pid)
                    per_tab[label] = {**summarize([d], seconds), "mem_mb": (mem or 0) / 2**20,
                                      "inactivePolicy": tab.get("inactivePolicy"), "attached": tab.get("attached")}
                    mapped.add(k)
            unmapped = [d for k, d in main.items() if series.meta[k][1] == "webcontent" and k not in mapped]
            win["tabs"] = per_tab
            win["unmapped_webcontent"] = summarize(unmapped, seconds) if unmapped else None
        harness = rec.get("harness_cpu_s") or {}
        harness_ns = (harness[m1] - harness[m0]) * 1e9 if m0 in harness and m1 in harness else 0
        ps = rec.get("ps") or {}
        outside = top_outside(ps[m0], ps[m1], seconds, {k[0] for k in deltas}) if m0 in ps and m1 in ps else None
        win["system"] = system_window(samples, a, b, header, sum(d["cpu_ns"] for d in deltas.values()), harness_ns,
                                      baseline_other, outside)
        out["windows"][name] = win
    out["contaminated"] = any(w["system"]["contaminated"] for w in out["windows"].values())
    out["result"] = rec.get("result")
    out["launch_ms"] = rec.get("launch_ms")
    return out
