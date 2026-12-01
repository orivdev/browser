# Benchmark improvement plan (after the November 2026 campaign)

Sources:
- [benchmark-results-2026-11.md](benchmark-results-2026-11.md), the campaign results;
- Fable 5.2's root-cause analysis, with profiling and one-round ablations;
- Sol 6.2's WebKit source research;
- direct checks of the raw data.

Labels: **[V]** is verified; **[H]** is a hypothesis still to be tested.

## 1. What the results actually mean (corrections)

| Earlier reading | Correction |
|---|---|
| "Oriv and Safari run the same engine." | **[V]** Safari 27.2 runs its own staged WebKit (21625.2.8.18.4, in `/System/Cryptexes/App/System/Library/StagedFrameworks/Safari`). Oriv, like every WKWebView app, uses the system WebKit (21624.5.1.11.3) on macOS 26.7.4. Part of every Oriv–Safari gap is the engine version. |
| "Oriv's idle app process uses 85 times Safari's CPU." | **[V]** This is mostly a harness artefact. About 700 of 870 ms land 1 s and 11 s after `idle_start`, triggered by the foreground check's screen capture. Without it, Oriv measures 0.74 wake-ups/s and 0.008% CPU, the same as Safari. |
| "Oriv uses the least memory on live sites." | **[V]** Oriv's live-tab budget of 8 discarded 3–4 of the 10 tabs before `load_end` in every run. That is real product behaviour, but the comparison isn't like-for-like. |
| "Safari's GPU process wakes 22 times a second when settled." | **[V]** That figure is 11 s at about 55/s followed by zero. Safari's media cleanup fires 120 s after hide, inside the window, so settled windows must start at least 150 s after the last hide. |
| "Background tabs ignore `.suspend`." | **[V]** WebKit grants hidden views an 8-minute "recently visible" grace period on this system build (4 minutes in newer WebKit) before suspending their process, so timers at 172 s are expected. Safari's quieter tabs at about 130 s come from timer throttling in its newer engine or private settings, not from suspension. |

## 2. Verified Oriv issues and their causes

| # | Issue | Cause | Evidence |
|---|---|---|---|
| 1 | **Speedometer is 19% behind Safari.** NewsSite takes 1.85×, Perf-Dashboard 1.48×. | The network rule lists (198,462 rules) cost about 54 ms per iteration (about 8% of the score). The universal cosmetic selectors cost about 17 ms (about 3%). The remaining 10–12% is spread across all tests and is probably the engine version. | Ablation, one indicative round: blocker off gives 40.2 against 37.2. Everything off (39.2) is no better than blocker off. |
| 2 | **Warm launch is 751 ms** against 448–548 ms. | SwiftUI builds and lays out the whole window (about 175 ms) before `handleIncomingURL` runs, so the web processes start about 400 ms late. The main thread then stays busy, including 33 ms parsing the public-suffix list ([BrowserSite.swift:50](../Packages/BrowserKit/Sources/BrowserCore/BrowserSite.swift)). | Launch Time Profiler trace and campaign log |
| 3 | **Cookie consent costs** about 170 ms of WebContent CPU per page load and a 196–257 ms main-thread stall on first use. | JSON decoding and per-call regex matching on the main thread ([CookieConsent.swift:98,173](../Packages/BrowserKit/Sources/BrowserEngine/CookieConsent.swift)), plus the 712 KB script injected into every page. | Local loads: 1,079 and 1,021 ms with it, 328 and 387 ms without. |
| 4 | **The address bar stays focused, with its suggestion popover open, when a URL opens Oriv.** | The address field is focused for the initial empty tab ([BrowserWindow.swift:265](../Apps/macOS/Views/BrowserWindow.swift), [AddressField.swift:165](../Apps/macOS/Views/AddressField.swift)), and an empty tab is left behind. | Screenshots in every Oriv run |
| 5 | **Hidden tabs keep working.** A hidden timer tab triggers a display-link burst in the app for each tick (about 20 wake-ups/s). A hidden paused video keeps a GPU media queue polling at about 55/s indefinitely; Safari finalises it after 120 s. | **[H]** Rendering commits from runnable hidden pages start the app's display link (source path verified). The media queue may be an engine-version difference: newer WebKit detaches the player layer on hide. | Profiling with every Oriv feature switch off made no difference. |
| 6 | **Live-site load energy is 80 J** against 50–57 J. | WebContent in each tab's first 20 s: 55 J, against 27–29 J for Chrome and Ardia. Cookie consent and rule matching contribute **[H]**. | On local pages Oriv equals Safari (10.0 J against 10.4 J). |

## 3. Plan

### Phase A: make the next comparison fair (harness, about half a day)
1. **The foreground check stays out of measured windows.** Run it immediately before each start mark and after each end mark, with no screen capture inside a window.
2. **Settled windows start at least 150 s after the last tab is hidden**, so they come after WebKit's 120 s media cleanup.
3. **Engine parity arms**, so Oriv's own cost can be separated from the engine version:
   - **WKHost**: a bare `NSWindow` plus `WKWebView` app on the system WebKit, the floor for any WKWebView browser.
   - **Oriv on Safari's engine** (bench only): launch Oriv-Bench with `DYLD_FRAMEWORK_PATH` pointing at Safari's staged frameworks. This may need the staged XPC services; treat it as an experiment.
   - **Oriv with blocking off**, beside the default.
4. **Report the engine build** of each browser, Oriv's discarded tabs, and Speedometer's suite wall time (23.8 s against 18.1 s, beyond the scored time).
5. **Add a like-for-like live-site arm** with the bench switch `live-tab-budget=12`, beside Oriv's shipping budget of 8.
6. **Retire `speedometer-ab.py`** for comparisons, because it has no contamination check. Use `browserbench --oriv-disable` instead.

### Phase B: quick wins in Oriv (about 2–3 days)
| Change | Target (browserbench proof) | UX risk |
|---|---|---|
| **Launch:** prewarm WebContent and Networking at app init; handle the incoming URL before the first layout; defer the public-suffix list and site icons; don't focus the address field, or leave an empty tab, when launched with a URL | Warm launch at or below 550 ms | Low |
| **Cookie consent:** decode and match off the main thread with precompiled regexes; inject the 712 KB script only when a cheap probe finds a consent platform | WebContent CPU per local load at or below 60% of today's; no main-thread stall over 16 ms | Rare consent platforms handled later |
| **Network rule lists:** keep the rules that actually fire (hit counts from the fixtures, the live sites and a top-sites crawl); keep the full list in Strict mode | Speedometer Oriv ÷ WKHost at or above 0.95; NewsSite at or below 1.2× Safari | Some ads or trackers get through in Balanced mode. **Your decision.** |
| **Cosmetic selectors:** drop universal selectors that never match | About +3% Speedometer | Rare unhidden ad placeholders |

### Phase C: background efficiency experiments (bench switches, about 2–3 days)
Run in this order. Each is an `ORIV_BENCH_DISABLE`-style switch measured on the fixture and live-site settled windows.
1. **Diagnostic:** `DebugWebProcessSuspensionDelay=130` (debug only), to confirm that hidden-tab wake-ups stop when WebContent suspends.
2. **Detached versus hidden inside the window**, for the video media queue (the 120 s cleanup path).
3. **Earlier discard of cold tabs:** keep the 3-tab recent reserve, and discard tabs holding paused media after about 2 minutes. Measure tab-switch-to-first-paint and state restoration.
4. **Hidden-page timer throttling SPI** (`_hiddenPageDOMTimerThrottlingAutoIncreases`): diagnostic only, never shipped without approval.

Targets: settled fixtures with GPU at or below 1 wake-up/s and the app at or below 6, and live-site background tabs at or below 1 wake-up/s each, with no tab-switch regression.

### Phase D: the next campaign (one night, cool Mac, lid open)
- **Order:** heavy suites first (MotionMark, then JetStream) on a cold machine, with the strict nominal-start rule.
- **Then:** Speedometer with the ablation arms (baseline, cosmetics off, blocker off, everything off, WKHost, Oriv on Safari's engine).
- **Then:** resources with the Phase A fixes, and the 15-minute long settle.
- **Rounds:** one Latin square per workload; 8 rounds only where the noise floor needs it (resource metrics).

## 4. Decisions for the owner
1. **Network list trimming** (Phase B): about +8% speed against slightly weaker blocking in Balanced mode.
2. **Earlier discard** (Phase C): lower background cost against reloads when switching back to old tabs.
3. **Engine baseline:** compare against Safari, which runs a newer engine, or report against WKHost (the same engine as Oriv) as the primary parity measure, with Safari as context.

## 5. Ownership
| Work | Who |
|---|---|
| Phase A harness | Claude (orchestrator) |
| Phase B launch and cookie consent | Neon |
| Phase B rule-list hit counting | Sol |
| Phase C background experiments | Sol (WebKit-side context) |
| Review of each phase | Fable 5.2 |
| Phase D campaign | Claude, with the reports |
