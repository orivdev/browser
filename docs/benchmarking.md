# Cross-browser benchmarking

How Oriv is compared with Safari, Chrome and Ardia on speed, graphics, memory, CPU,
wake-ups, GPU time and CPU energy. A number from this harness is reported only when the
machine, browser state and workload were the same for every browser in the comparison, and
the recorded run proves it.

Status: Phase 0. The plan and the code were reviewed (Fable 5.2, November 2026), and the
review's required changes are included below.

## Why the earlier numbers are not trusted

The first comparison (November 2026, `build/bench-compare/`) is kept only as a record. It
broke most of the rules below:

- Other work ran during the runs: iOS simulators and OrbStack (load average above 100) and a
  Screen Sharing session that encoded the screen continuously.
- MotionMark targeted 60 fps in Oriv, 45 or 60 fps in Safari and 120 fps in Chrome and Ardia on
  a 120 Hz ProMotion display, so the scores measured different things.
- Safari opened the test sites as separate windows. The other browsers opened tabs.
- Ardia restored 13 saved tabs at launch until session restore was turned off.
- Only whole-browser totals were recorded, so wake-ups could not be attributed.
- Oriv was measured an hour after the others.

## Rules

1. **Same machine state.** Every run passes the preflight before it starts, and every measured
   window passes the contamination check. Otherwise the round is discarded and re-run, and the
   discarded round is never reported.
2. **Same browser state: warm steady-state.** Each browser's profile is reset once at session
   start, launched once for a 5-minute settle, then run through one discarded warm-up round.
   Website data and HTTP caches persist across rounds for every browser, and compiled
   content-rule lists and first-run downloads are complete before round 1. Window and tab state
   is reset before every run. First-launch cost is its own scenario and never part of another
   comparison.
3. **Same workload.** Suites are pinned to exact commits and served from loopback with the same
   parameters. Live sites are used only in the resource scenarios, always in the same order, are
   labelled **indicative**, and are reported separately from the deterministic local fixtures.
4. **Interleaved and paired.** A session is 8 rounds for 4 browsers: two Williams squares, so each
   browser holds each position and follows every other browser equally often. Every round is a
   block. For each pair of browsers, the report computes the per-round log ratio and gives the
   median ratio with a 95% bootstrap interval over rounds. A difference is stated only when that
   interval excludes 1 and the median ratio exceeds the noise floor measured in validation
   step 4.
   - A contaminated run discards its whole round, which is re-run at the end.
   - Discard criteria never use the score.
   - At most 3 rounds are re-run per session.
   - Every discard is listed in the report.
5. **One suite per session.** Speed suites are compared only within a session. Each session runs
   one suite, which keeps it to about 2–3 hours.
6. **Attributed.** Every process the system attributes to the browser is sampled individually,
   with its role, plus the browser's named helper services. Oriv tabs are mapped to processes.
7. **Reproducible.** Each session writes one self-describing directory. The report is
   regenerated from those files alone.

## Preflight and contamination

`oriv-meter preflight` returns pass or fail with reasons. The harness waits, re-checking for up
to 5 minutes, and refuses to start until all of these hold:

| Check | Pass condition |
|---|---|
| System CPU | total CPU (`host_processor_info`) below 3% of all cores over 10 s. The load average is recorded only. |
| Other CPU | two `ps -Ao pid,time,comm` readings 10 s apart: no non-browser process above 5% of one core |
| Thermal | `NSProcessInfo.thermalState` and the `com.apple.system.thermalpressurelevel` notify state are both 0 |
| Power | on AC, adapter of at least 60 W, Low Power Mode off, battery not charging |
| Memory | pressure normal, swap recorded |
| Screen Sharing and recording | no `screensharingd` process and no established connection on port 5900; no screen recording |
| Simulators and VMs | no `launchd_sim`, and no OrbStack, Docker, UTM or Virtualization process |
| Other apps | no browser and no Oriv Pulse (a process monitor; while it runs Oriv also writes a site list for it each second). The campaign quits Pulse and reopens it afterwards. Oriv's own Sparkle update checks are switched off in the bench and release profiles. |
| Session | on the console, screen unlocked, display awake. The harness holds `caffeinate -dimsu` for the session. |
| Display | the built-in display is in its default (native) mode. Each display's mode and refresh rate are recorded. |
| Foreground | at every mark, taken **outside** the measured window (before a `_start` mark, followed by a 20 s quiet gap; after an `_end` mark; never during a speed suite), because Oriv reacts to a window capture: the browser is the frontmost app, and no other window intersects its window (`oriv-meter foreground`). The pointer is parked outside the window. Do Not Disturb must be on and no notification banner may be showing; a banner over the window invalidates the run. |
| Browsers | none of the tested browsers is already running |
| Automation | Safari, Chrome and Ardia respond to AppleScript (the permission is granted) |

**Contamination.** A run is contaminated if, in any measured window, any of these holds:
- CPU outside the browser averages more than 5% of one core. The browser here includes its
  services; the sampler, the harness's own process tree and WindowServer are also excluded,
  with WindowServer reported separately against the no-browser baseline;
- either thermal signal leaves 0;
- memory pressure leaves normal;
- swap grows;
- the browser is not frontmost, or its window is occluded.

The machine is recorded too: model, chip, core counts, RAM, macOS build, WebKit version, each
browser's build, the display mode, and the battery state.

## Browser normalization

| | Oriv | Safari | Chrome | Ardia |
|---|---|---|---|---|
| Build | `Oriv-Bench` Release (`scripts/bench/build-bench.sh`) | installed | installed | installed |
| Profile | bench container and preferences reset at session start | the user's profile (see below) | new `--user-data-dir` for each session | website data moved aside at session start and put back at the end; restore and Little Ardia off |
| Flags | `ORIV_BENCH_TABMAP=1`, plus any `ORIV_BENCH_DISABLE` | none | `--no-first-run --no-default-browser-check --use-mock-keychain --disable-search-engine-choice-screen` | none |
| Open a tab | `open -a` (opens selected) | AppleScript `make new tab`, then select it | AppleScript `make new tab` (selects it) | `open -a` (opens selected) |
| Window | saved frame set before launch | AppleScript bounds | AppleScript bounds | saved frame set before launch |
| Quit | `SIGTERM`, handled by the bench build as a normal AppKit quit | AppleScript quit after closing windows | AppleScript quit | AppleScript quit |
| Blocking | Balanced (shipping default); a "blocking off" arm is separate | none | none | its default, recorded |

**Safari uses the user's profile, so it runs only the speed suites and the local fixtures.** Its
cookies, logins and cache would change what live sites serve. Live-site scenarios compare Oriv,
Chrome and Ardia, each with a fresh profile. (Decided November 2026. A dedicated macOS user
account would allow Safari on live sites later.)

**WKHost** is an opt-in baseline for the system WebKit used by Oriv. Build it with
`scripts/bench/build-wkhost.sh` or select it with `--browsers WKHost` to build it
as needed. To open a URL manually, run
`open -a build/bench/WKHost.app 'https://example.com/'`. Its executable at
`build/bench/WKHost.app/Contents/MacOS/WKHost` also takes URLs directly, prints
the WebKit framework build with `--version`, and accepts `--ephemeral` to use a
single non-persistent store across that instance's tabs. The adapter always
uses the default persistent WebKit store and clears its website data once
per session. Use the dedicated WKHost bundle for disposable browsing data.

WKHost uses AppKit tabs with one web view per tab and has no navigation
controls, custom scripts, content blockers or per-tab process map. The adapter
verifies the number of windows and tabs and the URL originally opened in the
selected tab. Page probes verify viewport dimensions and page readiness. The
outer window frame is specified in points from the top-left of the main display
with `--frame x,y,w,h`. The harness updates a frame file in its control directory
and sends `SIGUSR1` to resize the running app. `SIGTERM` requests a normal quit.

**Viewport.** The harness sizes each browser's window so the page viewport is 1200×760 CSS px
(±8 px), measured by the in-page probe. That size fits Oriv's sidebar on the native 1512×982
display mode. Calibration runs once per session, measuring two window sizes per browser: one
for a single tab and one for several tabs (Safari shows a tab bar only from two tabs). The
harness switches to the multi-tab size as soon as a second tab opens. Both the windows and the
viewports are recorded. Speed suites only require a viewport of
at least 1000×700. Fixture and live-site runs whose viewport differs from the target by more
than 1% in either dimension are discarded.

**Frame rate.** WebKit draws at 60 fps and Chromium at the panel's 120 Hz.
- MotionMark sessions set the built-in display to a fixed 60 Hz mode (`oriv-meter display --set`)
  and restore it afterwards. MotionMark's own frame-rate detection is not overridden. A run is
  valid only if MotionMark detected 60 in that run.
- A separate "native frame rate" MotionMark session runs at ProMotion and is never compared
  across engines.
- Every other session runs at ProMotion, recorded.

**Tabs.** In every multi-tab scenario each tab is opened selected, 2 s apart, and the final
selection is verified.

## Workloads

### Speed (deterministic)
- Speedometer 3.1, JetStream 3.0 and MotionMark 1.3.2, pinned to exact commits and served through the
  loopback reporter (`scripts/bench/browserbench/reporter.js`).
- Each suite runs in its own session, and the per-test results are kept.

### Resources
Each scenario starts from a fresh launch:

| Scenario | Browsers | What it shows |
|---|---|---|
| **Idle** | all | One local blank page, 120 s after a 45 s warm-up. Shows the browser's baseline cost. |
| **Local fixtures** | all | Seven deterministic loopback pages (blank, static article, DOM-heavy news page, 1 Hz timer, CSS animation, muted looping video, 20 iframes). Each is loaded alone, then all together as tabs. |
| **Single site** | Oriv, Chrome, Ardia | Each live site alone in a fresh launch: 30 s loading, then 60 s settled. Four rounds, labelled descriptive. This is the cross-browser per-tab measure. |
| **Ten tabs, still front tab** | Oriv, Chrome, Ardia | The 10 live sites, then a local blank page selected last. Isolates background-tab cost. |
| **Ten tabs, animated front tab** | Oriv, Chrome, Ardia | The same, with apple.com in front. |
| **Long settle** | Oriv, Chrome, Ardia | Ten tabs for 15 minutes, reported as two windows: minutes 2–9, and minutes 12–15 (after Oriv's 10-minute reclamation and other browsers' tab freezing). |
| **No browser** | none | 60 s with no browser running, once per session. A system baseline. |

### Timing measured in Phase 0
- **Warm launch:** from `open` to the probe's first request.
- **Page load on fixtures:** first contentful paint and `loadEventEnd`, read by the probe.
- **Deferred to Phase 1:** tab-switch latency, input latency and scroll smoothness. These need
  synthetic input and frame-presentation timing; in-page `requestAnimationFrame` can't see
  compositor scrolling. Live-site load time needs record and replay.

### Oriv-only ablations
`ORIV_BENCH_DISABLE` switches measure each Oriv feature's cost on its own. Compare them in one
browserbench session as **arms**, browsers named `Oriv+<arm>` (defined in `ORIV_ARMS`,
`config.py`), so they are interleaved, preflighted and contamination-checked like any browser:

| Arm | Launch environment |
|---|---|
| `noblock` | `ORIV_BENCH_DISABLE=content-blocker` |
| `nocosmetics` | `ORIV_BENCH_DISABLE=cosmetics` |
| `alloff` | every switch below |
| `rules0`, `rules50k`, `rules100k` | `ORIV_BENCH_NETWORK_RULES=<n>`: n network rules in total, every network list kept in proportion (104,766 ship since 3 December 2026; 198,462 before) |
| `noexceptions` | `ORIV_BENCH_NETWORK_EXCEPTIONS=off`: no `ignore-previous-rules` |
| `live12` | `ORIV_BENCH_LIVE_TABS=12`: like-for-like live sites (the shipping budget of 8 unloads tabs) |
| `discard3m` | `ORIV_BENCH_IDLE_DISCARD=180`: background tabs idle 3 minutes are discarded (10 minutes ship) |
| `oldrules` | `ORIV_BENCH_PRIVACY_RULES=<dir>`: the privacy lists from `build/bench/privacy-2026-11-21` (the bundle before the 3 December rebuild), copied into the container at launch because the app is sandboxed |

Arms share Oriv-Bench's container, which is reset once per session, so each arm keeps its own
compiled rule lists. **WKHost** (`scripts/bench/build-wkhost.sh`), a bare `WKWebView` app on the
system WebKit, is the engine baseline: WKHost ÷ Safari is the engine's share of a gap, and
Oriv ÷ WKHost is Oriv's own. `scripts/bench/speedometer-ab.py` is an uncontrolled local check
only; its numbers are never compared.

Switches (`--oriv-disable` applies them to every Oriv browser in a session):
- `cosmetics`
- `content-blocker` (network and cosmetic rule lists only)
- `cookie-consent`
- `youtube`
- `password-fields`
- `edit-tracker`
- `tab-audio`
- `display-capture`
- `link-menu`
- `page-colour`
- `tab-paint`
- `tab-kvo`
- `snapshot`
- `history`
- `site-icons`
- `pulse-sharing` (Oriv's site list for Oriv Pulse; Pulse itself is quit for measurements)

For a network rule size sweep, set `ORIV_BENCH_NETWORK_RULES=N` in the environment
of either launcher (or use the arms). The bench app keeps N rules in total, shared
across the network chunks in proportion to their size (each keeps the
first rules of its own chunk), so every N has every list. Since 3 December 2026 there is one
chunk, `network-0`; the `oldrules` lists have two. A retained chunk keeps all of its original
`ignore-previous-rules` entries in source order. Every chunk carries the same exceptions. Zero omits both chunks. An unset, invalid, negative
or out-of-range integer leaves the budget unlimited. A valid budget larger
than the available block rules keeps all of them. Set
`ORIV_BENCH_NETWORK_EXCEPTIONS=off` to drop all exceptions from these chunks,
with or without a block budget. Other values keep exceptions.

With both switches unset, the current bundle has 103,373 block rules and 1,393
exception entries in one chunk (before 3 December: 195,292 block rules and 3,170 exception
entries in two). Oriv emits `ORIV_BENCH_NETWORK_RULE_COUNT <count>` once on
startup for these chunks, including retained exceptions. Global content-blocker
disable and an active profile with blocking Off report zero. Both switches
change only the shared network chunks. The Strict supplement, CNAME rules,
cosmetics and cookie rules still follow their own settings.

Modified chunks use the digest of their new payload as their WebKit cache
identifier suffix. A cache miss compiles the changed chunk. The first-launch
settle should finish before measuring it. Tuned launches decode the affected
source chunks to select and count the rules, even when WebKit reuses its
compiled entry.

## Metrics and tools

### `oriv-meter` (Rust, `tools/oriv-meter`)
A low-overhead sampler for macOS on Apple silicon that needs no root. Its README specifies the
JSONL schema and units.

- **Process set.** The processes whose responsible process is one of the browser's root
  processes, plus their descendants. A process is identified by its PID and start time, so a
  reused PID is never merged, and a process that exits keeps its last reading.
- **Associated services** (`--service-name`), sampled with role `service` and reported as a
  second total:
  - Safari: `com.apple.Safari.SafeBrowsing.Service`, `com.apple.Safari.History`,
    `SafariBookmarksSyncAgent`.
  - Chrome: `GoogleUpdater`.

  These are needed because the responsibility API does not attribute them to their browser.
- **Per process, from `proc_pid_rusage` (`RUSAGE_INFO_V6`):**
  - CPU time: user and system, total and on performance cores;
  - instructions and cycles;
  - **CPU energy** (`ri_energy_nj`; CPU only, never called "energy" alone);
  - wake-ups: the total is the primary figure, with the package-idle and interrupt parts;
  - physical footprint;
  - disk writes;
  - runnable time and CPU time by QoS class.

  Mach ticks are converted to nanoseconds.
- **GPU time per process** from the IORegistry (`accumulatedGPUTime`, in ns, summed over each
  PID's user clients). It is read every 5 s and at every mark. WebKit renders through one GPU
  process, so GPU time is per browser, never per tab.
- **WindowServer** CPU and GPU time are read at marks. They are system-level, shared by every app,
  and never attributed to a browser. The report shows them against the no-browser baseline.
- **System totals** at every sample: all-process CPU, load average, both thermal signals, memory
  pressure and swap.
- **Marks.** The harness writes `mark <label>` to the sampler's stdin. Each mark forces an
  immediate full sample on the same clock (`mach_continuous_time`), so window totals are exact.
- **Self-cost.** Under 1% of one core at a 1 s interval, measured and reported in every run.

### Oriv tab map
In `ORIV_BENCH` builds only (`#if os(macOS) && ORIV_BENCH`), when `ORIV_BENCH_TABMAP=1` is set,
Oriv prints `ORIV_BENCH_TABS {json}` at every tab change. It also prints one on `SIGUSR1`, which
the harness sends at every mark. There is no periodic timer, because one would add wake-ups to
Oriv alone.

Each tab entry has:
- its ID and profile;
- its selected, pinned, private, live, discarded, loading, audible and attached state;
- its inactive scheduling policy;
- its site (host only);
- its WebContent PID, read through WebKit's private `_webProcessIdentifier`, compiled into the
  bench build only.

Site isolation is off in current WebKit, so each tab has one WebContent PID. WebContent
processes that belong to no tab (prewarmed, cached, service workers) are reported as
`unmapped`.

### Orchestrator (Python, `scripts/bench/browserbench/`)
`python3 -m scripts.bench.browserbench prepare | preflight | session | report`

- Fetches and verifies the suites.
- Runs preflight, normalizes and launches each browser, opens tabs and drives the scenarios.
- Writes marks, sends Oriv `SIGUSR1` at each mark, and checks tab counts, the viewport and the
  foreground.
- Schedules the rounds and re-runs contaminated ones.

### Report
`browserbench report <session-dir>` produces Markdown and JSON with:

- per-round paired log ratios with 95% bootstrap intervals;
- medians by role, and by tab for Oriv;
- the environment and settings table;
- the system and WindowServer figures against the no-browser baseline;
- every discarded run with its reason.

## Validating the tools

Before any browser result is used:

1. **Accuracy.** For the calibration process, over at least 2 s of CPU, the sampler's CPU time
   matches `ps` within 1% and its footprint matches `footprint` within 1%.
2. **Calibration.** Load children at 25% and 50% of one core, a known allocation, and timed
   wake-ups: CPU within 3%, footprint within 1%, and wake-ups within 2% of the child's own
   achieved count.
3. **Attribution.** Oriv-Bench with three local tabs reports exactly three tab entries, each with
   a live WebContent PID that is present in the sampler output.
4. **Repeatability and noise floor.** With preflight passing, 8 rounds of one browser:
   - Speedometer and footprint vary by less than 3% (coefficient of variation);
   - idle CPU stays within ±0.05 points of one core;
   - idle wake-ups stay within ±2 per second.

   The measured spread is the noise floor used in Rule 4.
   `browserbench noise <session>` writes `noise.json`. `browserbench report --noise noise.json`
   then states a difference only when it exceeds that spread.
5. **Equivalence.** Oriv-Bench with nothing disabled matches the shipping Release configuration
   within the noise floor on Speedometer and Idle, so bench-build results apply to the shipped
   app.
   - The shipping configuration is built by `scripts/bench/build-release.sh` as `Oriv-Release`
     and run as browser `OrivRelease`.
   - That script checks the binary for `ORIV_BENCH_*` markers and benchmark tab-map symbols.

## Campaign (first trustworthy comparison)

`python3 -m scripts.bench.browserbench.campaign` runs everything unattended (about 20 hours on
the M2 Pro), in this order. Validation comes first because its noise floor feeds every report.

| # | Session | Browsers | Workloads | Rounds |
|---|---|---|---|---|
| 0 | Accuracy | none | `oriv-meter calibrate --check`; `validate` against Finder | n/a |
| 1 | validation | Oriv, OrivRelease | idle, Speedometer (noise floor and bench-versus-shipping equivalence) | 8 |
| 2 | speedometer | all four | Speedometer 3.1 | 8 |
| 3 | resources | all four | idle, local fixtures (the fixture tabs also check tab-to-process attribution) | 8 |
| 4 | live-sites | Oriv, Chrome, Ardia | ten tabs with a still front tab, ten tabs with an animated front tab | 6 |
| 5 | jetstream | all four | JetStream 3.0 | 8 |
| 6 | motionmark | all four | MotionMark 1.3.2, display fixed at 60 Hz | 8 |

**Quieting the machine.** Before the campaign it:
- shuts down booted simulators;
- stops OrbStack and quits its app;
- pauses `keep-orbstack-ready` (`SIGSTOP`), which would otherwise restart OrbStack.

Every change is recorded in `build/browserbench/campaign-state.json` first, and undone at the end,
including after a signal. `campaign --restore-only` undoes the changes of a campaign that was
killed.

**Clearing the screen.** Before each run's preflight, any visible notification banner is
dismissed by restarting Notification Center. Any unanswered system prompt is dismissed by
restarting UserNotificationCenter, which leaves its permission undecided. This is needed because
Do Not Disturb can't be switched on from the command line.

**Deferred** (optional, about 11 hours): long settle and single-site runs.

## Lessons from the first campaign (28–29 November 2026)

Results: [benchmark-results-2026-11.md](benchmark-results-2026-11.md).

- **Thermal: always start runs at nominal.** Allowing "fair" starts let heat build up. JetStream
  lost 30–50% by round 2, and MotionMark later drove the Mac to "critical". Keep the Mac open and
  ventilated, and schedule heavy suites first in a session, on a cool machine.
- **This Mac idles at about 20% of one core.** That comes from system daemons, WindowServer and
  the agent tooling. Contamination is therefore judged per process (any unrelated process above
  25% of a core) and against the session's no-browser baseline, never as an absolute total.
- **Browser-induced system work is real cost.** Chromium makes Spotlight and `fseventsd` index its
  profile writes (about 0.5 core under load). The report shows it as "system CPU induced".
- **Other automation restarts what you stop.** open-fimra's autodeploy (every 5 minutes) runs
  `orb start` and builds on new commits. Its keeper is a system LaunchDaemon with KeepAlive.
  Pause autodeploy by holding its `flock`, and pause the keeper with `SIGSTOP`.
- **The screen must stay clear.**
  - A persistent "App Background Activity" banner covers the top right, so windows start at
    y = 170.
  - Local Network permission prompts appear on live sites; a guard dismisses them.
  - Do Not Disturb can't be set from the command line.
- **Calibration must force a resize** (Safari reopens at its last size), and Safari needs separate
  window sizes for one tab and for several.

## Phase 0 deliverables

1. `tools/oriv-meter`: sample, preflight, calibrate, validate, display, foreground and pointer.
   Done; the second round of review fixes is in progress.
2. The Oriv-Bench tab map and the new ablation switches, with an updated `speedometer-ab.py`. Done.
3. `scripts/bench/browserbench/`: orchestrator, scenarios, normalization, viewport calibration,
   contamination, noise floor and report, with unit tests (`python3 -m unittest
   scripts.bench.browserbench.test_browserbench`). Done; awaiting the code-review re-check.
4. Local bench builds launch without manual re-signing (`ENABLE_HARDENED_RUNTIME=NO` for the bench
   build only). Done.
5. A validation run that passes all five checks, then the first trustworthy comparison.
