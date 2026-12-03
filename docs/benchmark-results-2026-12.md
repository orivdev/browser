# Benchmark results, 2–3 December 2026 (steps 3, 5 and 6)

The overnight campaign `20261202-215602` (`campaign --plan overnight`). Build: Oriv-Bench 0.30.5 (56)
with the step 1 fixes, on the 2 December harness (side checks outside measured windows, 150 s
hidden settle, Oriv Pulse quit, Sparkle off). Engines: Oriv and WKHost use system WebKit
21624.5.1.11.3; Safari uses its staged WebKit 21625.2.8.18.4; Chrome 158.0.8127.90; Ardia runs
Chromium 158.0.8127.88.

| Session | Runs dir | Valid rounds | Status |
|---|---|---|---|
| engine (Speedometer) | `build/browserbench/runs/20261202-220207-engine` | 5 of 5 | complete, order balance kept |
| rules (Speedometer) | `build/browserbench/runs/20261203-005537-rules` | 5 of 5 | complete, order balance kept |
| long-settle (15-minute live sites) | `build/browserbench/runs/20261203-030038-long-settle` | 1 full round; 9 valid runs | **stopped at 06:32**, see below |

The meter's `calibrate` passed; `validate` was skipped because `footprint` waits on a Developer Tools
Access dialog that no one can answer unattended.

## Step 3: where Oriv's Speedometer gap comes from

Speedometer 3 score, median of 5 paired rounds (95% bootstrap interval):

| Browser | Score | Warm launch |
|---|---|---|
| Safari | 44.7 (44.5–45.2) | – |
| WKHost (bare `WKWebView`, system WebKit) | 41.9 (41.7–42.3) | 335 ms |
| Oriv, all feature switches off | 40.1 (39.9–40.4) | 582 ms |
| Oriv, content blocker off | 39.7 (39.4–39.9) | 655 ms |
| Oriv | 36.8 (36.4–37.6) | 584 ms |

| Ratio | Value | Meaning |
|---|---|---|
| Safari ÷ WKHost | 1.069 [1.057, 1.073] | Safari's newer staged engine: **6.5%** |
| Oriv ÷ Oriv+noblock | 0.927 [0.916, 0.944] | content blocking: **7.3%** |
| Oriv+alloff ÷ WKHost | 0.952 [0.947, 0.968] | Oriv's own overhead that no feature switch covers: **4.8%** |
| Oriv ÷ Safari | 0.822 [0.811, 0.845] | the whole gap |

The three parts multiply to 0.927 × 0.952 × (1 ÷ 1.069) = 0.825, against a measured 0.822: the gap is
fully accounted for. About a third of it is the engine version and cannot be fixed in Oriv.

**Launch:** warm launch with a URL is 584 ms (573–591), down from 751 ms in November; the target is
550 ms. WKHost launches in 335 ms, so about 250 ms is still Oriv's own.

### The rules session

| Browser | Rules | Score |
|---|---|---|
| Oriv+rules0 | 0 network rules (cosmetics on) | 38.3 (38.0–38.4) |
| Oriv+nocosmetics | 198k network rules, no cosmetics | 37.7 (37.6–38.1) |
| Oriv+rules100k | 100k, proportional across lists | 37.4 (37.2–37.7) |
| Oriv+noexceptions | 198k without the 3,170 `ignore-previous-rules` | 37.0 (37.0–37.1) |
| Oriv | 198,462 | 36.6 (36.6–36.8) |

- Network rules cost **4.2%** (Oriv ÷ rules0 = 0.958 [0.953, 0.964]).
- The cost **scales with rule count**: 0 → 100k costs 2.6%, 100k → 198k a further 2.0%, about 2.2% per
  100k rules.
- The 3,170 exception rules cost 1.1% (0.989 [0.988, 0.994]): per rule about 15 times as much as a
  block rule.
- Cosmetic filtering costs **3.1%** (0.969 [0.963, 0.975]).
- Network plus cosmetics comes to about 7.3%, which matches the engine session's blocker-off arm.
- Arms that change the rule set recompile their content rule lists on first launch (1.4–1.8 s), so
  their launch times are not comparable. That is also what a block-list update costs at the next
  launch.

## Step 5: background tabs after WebKit's grace period (partial)

The session was stopped at 06:32, partway through round 3. From about 05:56 another job built the
iOS app and resumed the paused OrbStack keeper, which restarted OrbStack (up to 250% of a core; the
load average reached about 210). Every run after that failed preflight or was discarded. The
campaign restored the machine and the user's Ardia profile. **Indicative only**: the valid runs are
Oriv 1 (round 1, which was the session's cold first run for every browser), Oriv+live12 2,
Chrome 3, Ardia 3. Medians over each browser's valid runs:

| Window | Metric | Oriv | Oriv+live12 | Chrome | Ardia |
|---|---|---|---|---|---|
| minutes 2–9 (within grace period) | CPU % of a core | 4.2 | 4.9 | 2.4 | 1.8 |
| | wake-ups/s | 65 | 78 | 28 | 15 |
| | memory MB | 1,528 | 2,009 | 2,187 | 1,756 |
| minutes 12–15 (after grace period) | CPU % of a core | **0.73** | 0.70 | 1.08 | 1.19 |
| | CPU energy J | 0.11 | 0.11 | 0.13 | 0.26 |
| | wake-ups/s | **78** | 78 | 24 | 7 |
| | memory MB | **1,251** | 1,084 | 1,985 | 1,542 |

Wake-ups per second by process role:

| Window | Role | Oriv / live12 | Chrome | Ardia |
|---|---|---|---|---|
| 2–9 | WebContent (all tabs) | 31–46 | 21–28 | 4 |
| | GPU | 11–14 | 0.7 | 0.6 |
| | Networking | 9.5 | 1.7–2.4 | 0.4 |
| | app | 13–14 | 1.8 | 9–22 |
| 12–15 | WebContent (all tabs) | **1.0–1.3** | 19 | 3.2 |
| | GPU | 1–10 | 0.7 | 0.5 |
| | Networking | 5 | 1.1 | 0.4 |
| | app | **62–72** | 1.6 | 2.2 |

Findings:
1. **Suspension works after the grace period [V].** Oriv's hidden WebContent drops from 31–46 to
   about 1 wake-up a second once WebKit suspends it, about 8 minutes after hide. CPU and energy after
   that are the lowest of the four browsers, and memory is the lowest (or second lowest against
   live12). Phase C item 1 (`DebugWebProcessSuspensionDelay`) is no longer needed to confirm this.
2. **The cost is in the first 8 minutes [V].** Inside the grace period Oriv's tabs, GPU and Networking
   processes wake 3–20 times as often as Chromium's, and CPU is about twice Chrome's.
3. **Oriv already discards idle tabs after 10 minutes [V].** `TabDiscardPolicy.idleInterval` (10
   minutes) discarded 1 tab (default) or 5 tabs (live12) at 11.0 minutes, leaving 7 live in both.
   So `live12` differs from the default (8 live) only before then, where it costs more wake-ups and
   about 480 MB more memory.
4. **New: the app process wakes about 130 times a second in roughly 60-second bursts [V, in all 4
   Oriv runs, the discarded one included].** The bursts start 0–60 s after the 10-minute discard
   pass, then alternate about 60 s on, 60 s off until the end. The rate matches a 120 Hz display link
   plus a little more. WindowServer shows no extra GPU, so nothing is drawn. No tab was loading, so
   it is not the sidebar spinner. CPU cost is small (0.2% of a core), but this is why Oriv's settled
   wake-ups are 78/s against Ardia's 7. It needs a Time Profiler or `sample` capture (Developer
   Tools Access) on a session left 12 minutes after 12 tabs were opened.
5. Load-window energy is not comparable here: Oriv's only valid run was the cold first run. The
   second-round runs: Oriv+live12 81 J, Chrome 63 J, Ardia 50 J.

## Step 6: closed

The November reaction (240–350 ms of app CPU 1–12 s after the side checks) did not occur. In the
20 s quiet gap before each `w1_start` and `w2_start`, Oriv's app used 3–95 ms, the same as in the
first 20 s of the window itself (the larger values follow the bursts in finding 4).

## 3 December, morning: step 4 list rebuild and issue 8

### The network list had 92,091 rules that could never match

ABP's `^` means "separator or end of URL", and WebKit has no alternation, so the converter wrote two
rules for every pattern ending in `^`: one ending in a separator class and one ending in `$`. For a
bare host (`||tracker.example^`) the `$` twin is `^https?://([^/]+\.)?tracker\.example$`. An http(s)
URL always has a path after its host (at least `/`), so that twin never matches; the separator twin
covers every real URL, ports included. 91,919 of the 195,292 block rules and 172 exceptions were such
twins, and 362 more in the cookie list.

`scripts/convert-privacy-lists.py` (converter version 4) no longer writes them. Checked:
- the converter reproduced the previous bundle byte for byte before the change;
- the new lists are exactly the old lists minus the dead twins: nothing added, and every removed
  rule's separator twin is still present;
- the network rules now fit one WebKit list, so the exceptions are stored once instead of twice.

| | Before | After |
|---|---|---|
| Network lists | 2 (140,000 + 58,462 rules) | 1 (104,766 rules) |
| Block rules | 195,292 | 103,373 |
| Exception entries | 3,170 (1,585 in each list) | 1,393 |
| Compiled size on disk | 78 MB | 53 MB |

Blocking is unchanged, so this is not the trimming decision; it is measured tonight (`lists`
session: Oriv, Oriv+oldrules with the November lists, Oriv+rules0, Oriv+noblock). The step 3 data
predicts about 2–2.5% of Speedometer back.

WebKit's store also kept every previous build's compiled lists: nothing removed core lists after an
update. `AdBlocker.removeStaleCoreLists` now deletes the bundled namespace's other core lists once
the current ones have compiled (not in bench builds, whose arms alternate list builds).

### Issue 8: the app's display-link bursts

A per-thread sampler (`scripts/bench/thread-sampler.py`, `proc_pidinfo`, no Developer Tools Access
needed) showed the bursts are Oriv's `CVDisplayLink` thread plus the main thread and WebKit's
`libpas` scavenger, starting and stopping exactly on the 60-second tab reclaim poll.

Cause: an idle discard first asks the page for its media state. Tabs holding paused media
(Wikipedia, YouTube, NYTimes and Reddit here) always refuse, but every poll asked again. Each ask
wakes a WebContent process that WebKit had suspended, and the woken page left the UI process's
display link running until the next ask.

Fix (`BrowserTab.discardBackgroundWebView`): a page that refused because of media is not asked again
for another idle interval (10 minutes). Memory pressure and an over-budget working set still ask
every time. Bench builds log each attempt as `ORIV_BENCH_DISCARD <host> <outcome>`.

One diagnostic run on a busy Mac (indicative), minutes 12–15:

| | Before | After |
|---|---|---|
| App process wake-ups/s | 62–72 (in bursts) | 1.2 |
| All Oriv processes wake-ups/s | 78 | 15.8 |
| WebContent wake-ups/s | 1.0–1.3 | 0.5 |

What remains after suspension is the GPU process (about 9/s) and Networking (about 5/s), against
under 1/s each for Chromium.

The trace also shows why `live12` and the default ended with 7 live tabs: 4 of the 10 sites hold
paused media and are never discarded, and 3 more are the recent-use reserve.
