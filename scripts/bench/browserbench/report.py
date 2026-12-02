"""Session report: paired per-round log ratios with bootstrap intervals."""
import json
import math
import random
import statistics as st
from collections import defaultdict
from itertools import combinations
from pathlib import Path

from .analysis import analyze_run

RESOURCE_METRICS = [("cpu_pct", "CPU % of a core", False), ("wakeups_per_s", "wake-ups/s", False),
                    ("mem_mb", "memory MB (mean)", False), ("mem_peak_mb", "memory MB (peak)", False),
                    ("cpu_energy_j", "CPU energy J", False), ("cpu_s", "CPU s", False)]
# Shown, never ratioed across engines: WebKit composites through WindowServer differently from
# Chromium, so a browser's own GPU time alone is not comparable (Fable review, item 7).
CONTEXT_METRICS = [("induced_cpu_pct", "system CPU induced, % of a core above the idle baseline"),
                   ("gpu_ms", "browser GPU ms"), ("ws_cpu_ms_s", "WindowServer CPU ms/s above baseline"),
                   ("ws_gpu_ms_s", "WindowServer GPU ms/s above baseline")]
BOOTSTRAP = 10000


def bootstrap_ci(values, reps=BOOTSTRAP, seed=1):
    rnd = random.Random(seed)
    meds = sorted(st.median(rnd.choices(values, k=len(values))) for _ in range(reps))
    return meds[int(0.025 * reps)], meds[int(0.975 * reps) - 1]


def collect(session):
    runs = []
    for run_dir in sorted(p for p in session.iterdir() if (p / "run.json").exists()):
        rec = json.loads((run_dir / "run.json").read_text())
        try:
            r = analyze_run(run_dir)
        except Exception as e:  # noqa: BLE001 - a broken run is reported, never silently dropped
            r = {"browser": rec.get("browser"), "workload": rec.get("workload"), "round": rec.get("round"),
                 "warmup": rec.get("warmup"), "ok": False, "windows": {}, "error": f"analysis failed: {e}"}
        r["dir"] = run_dir.name
        runs.append(r)
    baseline = next((r for r in runs if r.get("workload") == "baseline"), None)
    base = (baseline or {}).get("windows", {}).get("baseline", {}).get("system", {})
    seconds = (baseline or {}).get("windows", {}).get("baseline", {}).get("seconds") or 0
    ws_cpu0 = base.get("windowserver_cpu_ms", 0) / seconds if seconds else 0
    ws_gpu0 = base.get("windowserver_gpu_ms", 0) / seconds if seconds else 0
    for r in runs:
        for w in r.get("windows", {}).values():
            sec = w.get("seconds") or 0
            if sec:
                w["induced_cpu_pct"] = w["system"].get("induced_cpu_pct")
                w["ws_cpu_ms_s"] = w["system"]["windowserver_cpu_ms"] / sec - ws_cpu0
                w["ws_gpu_ms_s"] = w["system"]["windowserver_gpu_ms"] / sec - ws_gpu0
    return runs


def valid_rounds(runs, workload, browsers, allow_contaminated=False):
    """Rounds where every browser has an ok, uncontaminated run. Re-runs replace earlier attempts.
    allow_contaminated is for untrusted harness checks only, to inspect the numbers."""
    by_round = defaultdict(dict)
    discards = []
    for r in runs:
        if r.get("workload") != workload or r.get("warmup"):
            continue
        if not r.get("ok") or (r.get("contaminated") and not allow_contaminated):
            reasons = r.get("error") or "; ".join(
                sum((w["system"]["reasons"] for w in r.get("windows", {}).values()), []))
            discards.append({"round": r["round"], "browser": r["browser"], "reason": reasons})
            by_round[r["round"]].setdefault(r["browser"], None)
            continue
        by_round[r["round"]][r["browser"]] = r
    good = {k: v for k, v in by_round.items() if all(v.get(b) for b in browsers)}
    return good, discards


def metric(run, window, key):
    if key == "launch_ms":
        # Safari is timed from "make new document" in an already-running Safari, not a cold start.
        return None if run.get("browser") == "Safari" else run.get("launch_ms")
    if window == "suite":
        res = run.get("result") or {}
        return res.get("score")
    w = run["windows"].get(window)
    return None if w is None else w.get(key)


def paired(rounds, a, b, window, key):
    logs = []
    for runs in rounds.values():
        x, y = metric(runs[a], window, key), metric(runs[b], window, key)
        if x and y and x > 0 and y > 0:
            logs.append(math.log(x / y))
    if len(logs) < 3:
        return None
    lo, hi = bootstrap_ci(logs)
    return {"ratio": math.exp(st.median(logs)), "ci": (math.exp(lo), math.exp(hi)), "n": len(logs)}


def noise(session):
    """Validation step 4: the per-metric spread of one browser across rounds, written to
    noise.json as the noise floor for `report --noise`."""
    session = Path(session)
    runs = [r for r in collect(session) if r.get("ok") and not r.get("contaminated") and not r.get("warmup")
            and r.get("workload") != "baseline"]
    out = {}
    for r in runs:
        for window, w in r.get("windows", {}).items():
            keys = [("score", "score")] if window == "suite" else [(k, k) for k, _, _ in RESOURCE_METRICS]
            for key, _ in keys:
                v = metric(r, window, key)
                if v is not None:
                    out.setdefault(f"{r['browser']}|{r['workload']}|{window}|{key}", []).append(v)
    floor = {}
    for k, vals in out.items():
        if len(vals) >= 3 and st.mean(vals) > 0:
            cv = st.stdev(vals) / st.mean(vals)
            logs = [math.log(v) for v in vals if v > 0]
            floor[k] = {"n": len(vals), "mean": st.mean(vals), "cv": cv,
                        "log_spread": (max(logs) - min(logs)) if logs else None}
    (session / "noise.json").write_text(json.dumps(floor, indent=1))
    lines = ["| Measure | n | mean | CV |", "|---|---|---|---|"]
    lines += [f"| {k} | {v['n']} | {v['mean']:.4g} | {100 * v['cv']:.1f}% |" for k, v in sorted(floor.items())]
    print("\n".join(lines))
    print(session / "noise.json")


def noise_floor_for(noise, workload, window, key):
    """Largest log-spread any browser showed for this measure in the noise session, or 0."""
    spreads = [v["log_spread"] or 0 for k, v in (noise or {}).items()
               if k.split("|")[1:] == [workload, window, key]]
    return max(spreads) if spreads else 0.0


def write(session, noise_path=None):
    session = Path(session)
    meta = json.loads((session / "session.json").read_text())
    noise_data = json.loads(Path(noise_path).read_text()) if noise_path else None
    runs = collect(session)
    (session / "analysis.json").write_text(json.dumps(runs, indent=1, default=str))
    workloads = sorted({r.get("workload") for r in runs if r.get("workload") not in (None, "baseline")})
    lines = [f"# Benchmark session {meta['label']}", ""]
    if not meta.get("trusted", False):
        lines += ["> **UNTRUSTED:** preflight was ignored or timings were shortened. Harness check only; "
                  "do not compare these numbers.", ""]
    lines += [
             f"- Meter: {meta['meter']}", f"- Screen: {meta['screen']}",
             f"- Viewport target: {meta.get('viewport') or meta.get('window')}", ""]
    lines += ["| Browser | Version | Engine | Settings |", "|---|---|---|---|"]
    for name, b in (meta.get("browsers") or {}).items():
        e = b.get("engine") or {}
        number = e.get("version") if e.get("engine") == "Chromium" else e.get("build")
        engine = f"{e.get('engine')} {number}" if e else "not recorded"
        lines.append(f"| {name} | {b.get('version')} ({b.get('build')}) | {engine} | {json.dumps(b.get('settings'))} |")
    if not noise_data:
        lines += ["", "No noise floor given (`--noise`): differences are stated on the bootstrap interval alone."]
    for workload in workloads:
        browsers = sorted({r["browser"] for r in runs if r.get("workload") == workload})
        rounds, discards = valid_rounds(runs, workload, browsers, allow_contaminated=not meta.get("trusted", False))
        bal = (meta.get("balance") or {}).get(workload) or {}
        lines += ["", f"## {workload}", "", f"Valid rounds: {len(rounds)}. Discarded runs: {len(discards)}. "
                  f"Order balance: {'kept' if bal.get('balanced') else 'LOST (a round could not be recovered)'}"
                  f" ({bal.get('note', 'unknown')})."]
        for d in discards:
            lines.append(f"- round {d['round']} {d['browser']}: {d['reason']}")
        sample = next(iter(rounds.values()), {})
        windows = ["suite"] if workload in ("speedometer", "jetstream", "motionmark") else \
            list(next(iter(sample.values()))["windows"]) if sample else []
        for window in windows:
            metrics = [("score", "score", True)] if window == "suite" else RESOURCE_METRICS
            if window in ("suite", "idle") or window == "load":
                metrics = metrics + [("launch_ms", "warm launch ms", False)]
            lines += ["", f"### {window}", "", "| Metric | " + " | ".join(browsers) + " |",
                      "|---|" + "---|" * len(browsers)]
            for key, label, _ in metrics:
                cells = []
                for b in browsers:
                    vals = [metric(rr[b], window, key) for rr in rounds.values()]
                    vals = [v for v in vals if v is not None]
                    cells.append(f"{st.median(vals):.3g} ({min(vals):.3g}–{max(vals):.3g})" if vals else "–")
                lines.append(f"| {label} | " + " | ".join(cells) + " |")
            for key, label in ([] if window == "suite" else CONTEXT_METRICS):
                cells = []
                for b in browsers:
                    vals = [rr[b]["windows"].get(window, {}).get(key) for rr in rounds.values()]
                    vals = [v for v in vals if v is not None]
                    cells.append(f"{st.median(vals):.3g}" if vals else "–")
                lines.append(f"| {label} (context only) | " + " | ".join(cells) + " |")
            lines += ["", "Paired ratios (first ÷ second, median over rounds, 95% bootstrap CI):", ""]
            for a, b in combinations(browsers, 2):
                for key, label, higher in metrics:
                    p = paired(rounds, a, b, window, key)
                    if not p:
                        continue
                    lo, hi = p["ci"]
                    floor = noise_floor_for(noise_data, workload, window, key)
                    sig = (lo > 1 or hi < 1) and abs(math.log(p["ratio"])) > floor
                    lines.append(f"- {a} ÷ {b}, {label}: {p['ratio']:.3f} [{lo:.3f}, {hi:.3f}] (n={p['n']})"
                                 f"{' **different**' if sig else ''}")
            tab_rows = [rr.get("Oriv", {}).get("windows", {}).get(window, {}).get("tabs") for rr in rounds.values()]
            tab_rows = [t for t in tab_rows if t]
            if tab_rows:
                lines += ["", "Oriv per tab (median over rounds):", "",
                          "| Tab | CPU % | wake-ups/s | memory MB | policy |", "|---|---|---|---|---|"]
                for label in sorted({k for t in tab_rows for k in t}):
                    rows = [t[label] for t in tab_rows if label in t]
                    lines.append(f"| {label} | {st.median(r['cpu_pct'] for r in rows):.2f} | "
                                 f"{st.median(r['wakeups_per_s'] for r in rows):.1f} | "
                                 f"{st.median(r.get('mem_mb', 0) for r in rows):.0f} | {rows[-1].get('inactivePolicy')} |")
    (session / "report.md").write_text("\n".join(lines) + "\n")
    print(session / "report.md")
