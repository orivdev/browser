# Benchmark improvement plan (after the November 2026 campaign)

Revised 2 December 2026, after a second look at the evidence and a rebase onto Oriv 0.30.5.

Sources:
- [benchmark-results-2026-11.md](benchmark-results-2026-11.md), the campaign results;
- Fable 5.2's root-cause analysis, with profiling and one ablation round;
- Sol 6.2's WebKit source research;
- direct checks of the raw data and the bundled rule lists.

Labels: **[V]** is verified; **[I]** is indicative (one uncontrolled measurement); **[H]** is a
hypothesis still to be tested.

## 1. What the results actually mean

| Earlier reading | Correction |
|---|---|
| "Oriv and Safari run the same engine." | **[V]** Safari 27.2 runs its own staged WebKit (21625.2.8.18.4, in `/System/Cryptexes/App/System/Library/StagedFrameworks/Safari`). Oriv, like every WKWebView app, uses the system WebKit (21624.5.1.11.3) on macOS 26.7.4. Part of every Oriv–Safari gap is the engine version. |
| "Oriv's idle app process uses 85 times Safari's CPU." | **[V]** The high number came from the harness: about 700 of 870 ms land 1 s and 11 s after `idle_start`, after the foreground check's window capture. Without it Oriv matches Safari (0.74 wake-ups/s, 0.008% CPU). **But** Safari barely reacted to the same side checks, so Oriv's reaction was real behaviour **[V]**; it did not reproduce on 0.30.5 in isolation (step 6). The side checks also ran inside the fixture and live-site windows, so those are slightly inflated. |
| "Oriv uses the least memory on live sites." | **[V]** Oriv's live-tab budget of 8 discarded 3–4 of the 10 tabs before `load_end` in every run. Not like-for-like. Its 80 J load energy was spent on fewer live tabs, so that gap is understated. |
| "Safari's GPU process wakes 22 times a second when settled." | **[V]** That is 11 s at about 55/s, then zero: Safari's media cleanup fires 120 s after hide, inside the window. |
| "Background tabs ignore `.suspend`." | **[V]** WebKit grants hidden views an 8-minute grace period on this build (4 minutes in newer WebKit) before suspending them. Every settled window so far was 60–180 s after hide, inside the grace period. Nothing has measured what happens after it. |
| "Network rule lists cost 8% and cosmetics 3% of Speedometer." | **[I]** From one uncontrolled round (no preflight, no contamination check) whose baseline (37.2) differed from the campaign (36.5), and in which "everything off" (39.2) scored *below* "blocker off" (40.2) although it includes it: noise of about 2.5%. The block-list effect is real but somewhere around 5–10%; the cosmetics +1.9% is inside the noise; the "remaining 10–12% is the engine" is a residual, not a measurement. |

Sample sizes: Speedometer had 10 valid rounds (solid). Local pages had 4 rounds and live sites 3
(only large gaps are resolved; Chrome vs Ardia on live-site energy is not). JetStream and MotionMark
have no valid data, so "slowest" rests on Speedometer alone.

## 2. Oriv issues and their causes

| # | Issue | Cause | Evidence |
|---|---|---|---|
| 1 | **Speedometer is 19% behind Safari.** NewsSite 1.83–1.87×, Perf-Dashboard 1.48×, Charts-observable-plot 1.41×. | Network block lists **[I]**: `network-0` (140,000) and `network-1` (58,462) are all resource-typed `block` rules plus 1,585 `ignore-previous-rules` each, no CSS. So the cost is URL matching per request. Whether it scales with rule count is **[H]**: if it is mostly per-request overhead, trimming won't help. Engine version for the rest **[H]**. | Campaign subtests **[V]**; one ablation round **[I]** |
| 2 | **Warm launch is 751 ms** against 448–548 ms. | SwiftUI builds and lays out the window (about 175 ms) before `handleIncomingURL`, so the web processes start about 400 ms late; the public-suffix list parse takes 33 ms on the main thread ([BrowserSite.swift](../Packages/BrowserKit/Sources/BrowserCore/BrowserSite.swift)). | Time Profiler **[V]** |
| 3 | **Cookie consent** costs about 170 ms of page CPU per load and a 196–257 ms main-thread stall on first use. | JSON decoding and per-call regexes on the main thread ([CookieConsent.swift](../Packages/BrowserKit/Sources/BrowserEngine/CookieConsent.swift)), plus the 712 KB script in every page. | Profiling **[V]**; load times from 2 samples each **[I]** |
| 4 | **The address bar is focused, with its popover open, when a URL opens Oriv**, and an empty tab is left behind. | [BrowserWindow.swift](../Apps/macOS/Views/BrowserWindow.swift) `prepareWindow()`, [AddressField.swift](../Apps/macOS/Views/AddressField.swift) | Every Oriv screenshot **[V]** |
| 5 | **Hidden tabs keep working** in the first minutes: timer ticks start display-link bursts in the app (about 20/s); a paused video keeps a GPU media queue at about 55/s. | **[H]** Rendering commits from runnable hidden pages; the media queue may be an engine difference. | Feature switches made no difference **[V]** |
| 6 | **Oriv used about 600 ms of app CPU after the harness's side checks** in November; Safari didn't. | Unknown; not reproduced on 0.30.5 in isolation. | November idle runs **[V]** |
| 7 | **Live-site load energy is 80 J** against 50–57 J, on fewer live tabs. | WebContent in each tab's first 20 s (55 J against 27–29 J); cookie consent and rule matching **[H]**. | Campaign **[V]** |

## 3. Plan, in order

### Step 1: fixes that need no more measurement (Neon)
- **Launch:** handle the incoming URL before the first layout; prewarm WebContent and Networking; parse the public-suffix list off the launch path; defer site icons. Target: warm launch at or below 550 ms.
- **Cookie consent:** decode and match off the main thread with precompiled regexes (no main-thread block over 16 ms); inject the 712 KB script only where a cheap probe finds a consent platform, if that keeps coverage.
- **Address bar:** no focus, no popover and no leftover empty tab when Oriv opens with a URL.

### Step 2: harness changes (done 2 December 2026)
- Foreground capture and Oriv's tab-map snapshot run **outside** measured windows: before a `_start` mark with a 20 s quiet gap, after an `_end` mark, and never during a speed suite.
- Settled windows start at least 150 s after the last tab was hidden.
- Oriv Pulse fails preflight; the campaign quits it and reopens it with its arguments.
- Oriv's Sparkle checks and installs are off for the bench and release bundle IDs.
- Each session records the engine build (system WebKit, Safari's staged WebKit, or the Chromium framework) and the report shows it.
- **Oriv arms** run as browsers `Oriv+<arm>` in one session (see `ORIV_ARMS` in `config.py`): `noblock`, `nocosmetics`, `alloff`, `rules0`, `rules50k`, `rules100k`, `noexceptions`, `live12`. Arms share Oriv-Bench's container, reset once per session, so each keeps its compiled lists.
- Bench-only Swift: `ORIV_BENCH_LIVE_TABS`, the `pulse-sharing` switch, `benchWebPid` now uses `main`'s `webContentProcessID`.
- With Sol: `ORIV_BENCH_NETWORK_RULES`, `ORIV_BENCH_NETWORK_EXCEPTIONS`, and **WKHost**, a bare `WKWebView` app on the system WebKit.
- `speedometer-ab.py` is marked as an uncontrolled local check.

### Step 3: one controlled Oriv session (`campaign --plan controlled`, about 3.5 h, quiet and cool Mac)
- **engine:** Safari, WKHost, Oriv, Oriv+noblock, Oriv+alloff. WKHost ÷ Safari is the engine's share; Oriv+alloff ÷ WKHost is Oriv's own remaining overhead.
- **rules:** Oriv (198k rules), Oriv+rules100k, Oriv+rules0, Oriv+noexceptions, Oriv+nocosmetics. Shows whether the block-list cost scales with the number of rules, and whether the exception rules drive it.
- Also measures step 1's launch fix against the November baseline.

### Step 4: the block-list decision (owner)
Taken on step 3's data. If the cost scales with rules, trim to the rules that fire (Strict keeps the full list). If it doesn't, look at the exception rules or list structure instead, and blocking strength needn't change.

### Step 5: background tabs after the grace period (`campaign --plan long`, about 4.5 h)
Oriv, Oriv+live12, Chrome, Ardia on the 15-minute live-site run (windows at 2–9 and 12–15 minutes). Phase C below starts only for the costs that remain.

### Step 6: why Oriv reacted at the November marks
In every November idle round, Oriv's app used about 240 ms and 350 ms of CPU 1–2 s and 11–12 s
after `idle_start`, right after the tab-map signal and the window capture. On 2 December, on the
0.30.5 bench build, neither the capture, the signal, the pointer park nor all of them together
after loading a page reproduced it (about 10 ms). Either 0.30.1–0.30.5 fixed it or it needs
something else from the November harness. The new harness keeps it outside windows either way;
the step 3 and 5 sessions' samples before each `_start` mark will show whether it still happens,
and only then is it worth profiling.

### Step 7: the full re-run night (cool Mac, lid open)
MotionMark, then JetStream, each run starting at nominal thermal state; then before-and-after Speedometer and resources with every fix in place.

### Phase C (after step 5): background experiments
1. `DebugWebProcessSuspensionDelay=130` (diagnostic only), to confirm hidden-tab wake-ups stop when WebContent suspends.
2. Detached versus hidden, for the video media queue.
3. Earlier discard of cold tabs (keep the 3-tab recent reserve; discard tabs with paused media after about 2 minutes). **Owner decision.**
4. Hidden-page timer throttling SPI: diagnostic only.

## 4. Decisions for the owner
1. **Network list trimming:** after step 3.
2. **Earlier discard:** after step 5.
3. **Engine baseline:** recommended: WKHost (same engine as Oriv) as the primary fairness measure, Safari as context, and a "blocking off" row in every report, since only Oriv blocks.

## 5. Ownership
| Work | Who |
|---|---|
| Step 1 (launch, cookie consent, address bar) | Neon |
| Step 2 harness, steps 3, 5 and 7 campaigns | Claude |
| Rule-count switches and WKHost | Sol |
| Phase C | Sol |
| Review of each step | Fable 5.2 |
