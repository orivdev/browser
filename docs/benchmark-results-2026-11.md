# Benchmark results, November 2026

The first trustworthy comparison from `browserbench` (method in [benchmarking.md](benchmarking.md)).
It was run 28–29 November 2026 on an M2 Pro MacBook Pro (16 GB, macOS 26), with the display in its
native 1512×982 mode and every browser at a 1200×700 viewport.

The Mac was quiet throughout. These were stopped for the duration and restored afterwards:
- Screen Sharing;
- simulators;
- OrbStack;
- open-fimra autodeploy.

Every run passed preflight before it started and the contamination check after it finished.
Rounds were interleaved (Latin squares).

| Browser | Version |
|---|---|
| Oriv | 0.30.0 (51), `Oriv-Bench` build |
| Safari | 27.2 |
| Chrome | 158.0.8127.89 |
| Ardia | 0.2.49 |

**The bench build is equivalent to the shipping build.** Oriv-Bench ÷ Oriv-Release:
- Speedometer 0.995 [0.993, 1.002];
- idle CPU 1.02;
- idle wake-ups 0.97;
- idle memory 1.00.

Every 95% interval includes 1, so these results apply to the app users run.

**Noise floor** (validation sessions):
- Speedometer coefficient of variation: 0.4–0.6%;
- idle CPU: about ±0.05 points of a core;
- idle wake-ups: about ±0.7 per second;
- idle memory coefficient of variation: 2–11%.

## Speed

### Speedometer 3.1 (8 rounds plus re-runs, 10 valid rounds)
| | Score | Warm launch |
|---|---|---|
| Chrome | **48.8** (48.7–48.9) | 548 ms |
| Safari | 44.8 (44.3–45.5) | not comparable (timed inside a running Safari) |
| Ardia | 43.6 (43.3–43.8) | **448 ms** |
| Oriv | 36.5 (36.2–36.7) | 751 ms |

- **Oriv ÷ Safari = 0.813 [0.808, 0.819].** Oriv is 19% slower on the same engine. That is
  about 30 times the noise floor.
- Oriv's warm launch is the slowest of the four.

### JetStream 3.0: not comparable
The Mac heat-soaked: runs were allowed to start at "fair" thermal state, and scores fell 30–50% by
round 2 for every browser. Only round 1 started from a cooler state:
- Safari 336;
- Ardia 329;
- Chrome 322;
- Oriv 294.

These are indicative only. JetStream needs a re-run with every run starting at nominal thermal state.

### MotionMark 1.3.2: not measured
Both runs that started reached the "serious" and "critical" thermal states (pressure level 4). The
campaign was stopped for the hardware's sake. MotionMark needs a cool, well-ventilated Mac (lid
open, nothing on top), and a fresh day.

## Resources (lower is better)

### Idle: one blank tab (6 rounds)
| | CPU % of a core | Wake-ups/s | Memory | CPU energy, 120 s |
|---|---|---|---|---|
| Safari | **0.025** | **1.8** | **161 MB** | **0.001 J** |
| Ardia | 0.22 | 3.5 | 285 MB | 0.038 J |
| Chrome | 0.25 | 4.3 | 199 MB | 0.035 J |
| Oriv | 0.78 | 5.0 | 166 MB | 0.154 J |

Oriv's own app process causes almost all of this: 0.775% CPU and 4.2 wake-ups/s. Safari's app
process uses 0.009% and 0.8 wake-ups/s.

### Seven local pages as tabs, settled 60 s with a still blank tab in front (4 rounds)
| | CPU % | Wake-ups/s | Memory |
|---|---|---|---|
| Chrome | **0.24** | 5.0 | 586 MB |
| Ardia | 0.53 | **4.3** | 706 MB |
| Safari | 1.41 | 30.7 | **417 MB** |
| Oriv | 3.09 | 89.8 | 567 MB |

Wake-ups by Oriv process role:
- GPU process: 62/s (Safari 22, Chrome under 1);
- app process: 21/s (Safari 6);
- all web content together: 7/s.

Oriv's background tabs are quiet on local pages (about 0.3 wake-ups/s each). The excess comes
from rendering and the app.

### Ten live sites (Oriv, Chrome, Ardia; 3 rounds; Safari excluded by design)
| | Load: CPU s | Load: CPU energy | Settled: CPU % | Settled: wake-ups/s | Settled: memory |
|---|---|---|---|---|---|
| Ardia | **28.2** | **50 J** | **3.7** | **8.6** | 2.02 GB |
| Chrome | 37.1 | 57 J | 4.6 | 28 | 2.25 GB |
| Oriv | 41.7 | 80 J | 9.1 | 131 | **1.71 GB** |

With apple.com animating in front, the results are similar: Oriv settles at 11.1% CPU and 129
wake-ups/s. Oriv uses the least memory when settled.

Oriv's settled wake-ups by role:
- GPU process: 67/s;
- web content: 41/s; each background tab wakes about 5 times a second while its policy reports
  `suspend`;
- app process: 13/s;
- network: 10/s.

### Cost outside the browser's own processes
Chrome and Ardia make Spotlight (`mds`, `mds_stores`, `spotlightknowledged`) and `fseventsd`
index their profile writes. Under Speedometer that cost about 50–60% of a core above the idle
baseline, against roughly zero for Safari and Oriv. It doesn't appear under the browser's name
in Activity Monitor.

## What to fix in Oriv, in priority order
1. **The app process at idle: 85 times Safari's CPU.** Something in the SwiftUI chrome runs while
   nothing happens. Candidates:
   - a continuous animation or timeline;
   - the address-bar suggestion popover left open at launch (seen in screenshots: "Switch to Tab,
     Already open");
   - observers or polling.

   Profile Oriv-Bench idle with Time Profiler and Animation Hitches.
2. **The GPU process at about 60 wake-ups/s with many tabs open** (Safari 22, Chrome 1).
   About 60 a second suggests something requesting display frames continuously, such as the
   sidebar loading ring or another `repeatForever` animation for a tab still marked loading. It
   could also be compositing of offscreen views.
3. **Background tabs aren't suspended.** On live sites each wakes about 5 times a second while its
   policy reports `suspend`; Ardia freezes them.
4. **Speedometer is 19% behind Safari.** Measure the per-feature cost with `--oriv-disable`
   (cosmetics, cookie-consent, page-colour and the others) in an Oriv-only session on a cool Mac.
5. **Warm launch is 751 ms**, against 448–548 ms for the others.
6. **Live-site loading costs** 80 J against 50–57 J.

## Raw data
Each session directory holds a `report.md`, an `analysis.json`, and the per-run sampler output
and screenshots.

| Session | Directory under `build/browserbench/runs/` |
|---|---|
| Validation, idle | `20261128-161924-validation` |
| Validation, Speedometer | `20261128-174705-validation-speed` |
| Speedometer | `20261128-194913-speedometer` |
| Idle | `20261128-231520-resources` |
| Local pages and live sites | `20261129-012440-fixtures-live` |
| JetStream (not comparable) | `20261129-041703-speed-suites` |
| MotionMark (aborted) | `20261129-051811-motionmark` |
