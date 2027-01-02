# Testing the browser

Use an isolated development profile and synthetic pages. The current source builds Oriv-Dev separately from Oriv; building does not install it. `scripts/run-mac.sh` explicitly replaces and opens the installed development app.

## Automated checks

Run `./scripts/check-browser.sh` with ports 8768 and 18768 free. It starts its own loopback fixtures, runs shared and native Mac tests, verifies the app signature and browser entitlements, and checks scope/whitespace. Results are retained under `build/browser-quality.*/`. Mac UI runs in background by default; foreground-only media/fullscreen checks skip with explicit reasons. Record skips separately.

`BrowserPerformanceTests` measures host-process elapsed time and memory for 1/10/30-tab JSON restoration using five iterations. It asserts that background restoration creates no WebKit views. These are setup microbenchmarks, not whole-app launch, page speed, total WebKit-process memory or energy evidence. Wider measurements remain required.

Tab-switch rendering, bounded transient snapshots and the recent-tab live reserve are covered by `TabSwitchRenderingTests` and BrowserKit's `TabSnapshotTests`. See [tab switching](tab-switching.md) for image budgets, privacy lifetime, frame evidence and the isolated 20-tab memory/CPU probe.

The Mac history/scroll regression first establishes a rendered source at 1200 points and verifies two stable readbacks before discarding it. WebKit can reset history scroll after acknowledging the setup command too; that must not silently turn the source into an unscrolled page. After selection, the original history, view-release and 1200-point restoration assertions remain unchanged. Its diagnostic callback records late resets and confirms the direct WebKit fixture performs no favicon document lookups.

The reading view and page summaries find a page's main text with the same script, `PageText`. BrowserKit's `PageReaderTests` checks it on made-up pages: links inside sentences, lists, quotes, code, tables, front pages, paged articles, Arabic, Japanese and a page that changes while it's read. `PageSummaryTests` and `PageTranslatorTests` check that a part left out of a summary and text that couldn't be translated are both mentioned. None of them use Apple's models.

Run `./scripts/check-iphone.sh` for the iPhone tests. It uses the `OrivMobile` scheme and an iOS Simulator destination. Its native WebKit tests use the same server on port 8768. The service-worker check explicitly skips when the platform capability is unavailable. Use `OrivBrowserMobile` only with the necessary managed browser grant and provisioning for device acceptance.

## Checks on GitHub

GitHub runs the full Mac and iPhone checks on every pull request. It sometimes has no free Mac and drops a job before any test starts. `retry-no-machine.yml` starts such a run again after ten minutes, up to six attempts in all. It leaves a run with a real failure alone.

After a merge, the checks are skipped when the pull request was up to date with `main` and already passed them on exactly the same files. Otherwise they run again on `main`.

## Running tests on your Mac

Run only what you're working on. Leave the full Mac and iPhone checks to GitHub: open the pull request and let it run them, so your Mac stays free and cool. A pull request still needs both to pass before it merges.

Run everything on your Mac only when a release can't wait and GitHub has had no free Mac for an hour, or when a failure on GitHub needs a closer look:

```sh
./scripts/check-browser.sh SidebarGlassTests PasswordsWindowTests/testExample  # chosen Mac suites or tests
./scripts/check-browser.sh --package TitleCountTests                           # chosen package tests
./scripts/check-iphone.sh MobilePasswordsTests                                 # chosen iPhone suites or tests
./scripts/check-browser.sh && ./scripts/check-iphone.sh                        # everything
```

`MobileLeavingTests` sends the app's phases and scene notifications itself. What needs a real iPhone: a browser call with Control Centre pulled down, and the app switcher's own picture of a private page, also with the keyboard up, a sheet open and a video full screen.

- **One heavy job at a time.** Checks, captures, packages, development installs and releases share a lock (`scripts/local-checks.sh`), across every checkout of this repository. A second one says what it's waiting for and starts by itself. If [Oriv Layer](https://github.com/orivdev/layer) is installed, they wait in its line first, together with heavy jobs from other projects, and take the lock after that. Layer can also pass a check to another Mac if it's set up to. That Mac runs the same files on its own simulator, and the results come back to `build/`. Commands you run directly, such as `xcodebuild` or `swift test`, don't take the lock.
- **One simulator.** `check-iphone.sh` makes a simulator called **Oriv local tests** once and reuses it. A new simulator spends more than ten minutes setting itself up, with hundreds of processes, while tests time out. Any simulator also spends minutes after each start drawing widgets and wallpapers, so the script turns those jobs (`chronod`, `PosterBoard`, `photoanalysisd`) off inside this one simulator when it makes it. Before and after each run the script removes the app with its data and permissions and resets that simulator's keychain, then shuts it down. A newer iOS runtime gets a new simulator; delete the old one yourself. Set `ORIV_IOS_SIMULATOR_ID` to use another simulator. CI still makes a new one each time.
- **Shared builds.** Mac tests and `capture-mac-visuals.sh` share `build/tests-mac`; captures copy that app and give it their own name and bundle ID. The iPhone compile in `check-browser.sh` and the tests in `check-iphone.sh` share `build/tests-iphone`. Keep plain builds out of both folders: `build` and `build-for-testing` lay out the packages differently, and mixing them can compile against old modules. CI also compiles the iPhone app for Intel simulators; local runs don't.
- **Heat.** macOS turns cores off when the Mac is hot, and tests then time out for no other reason. Compiling comes first; before the tests start, the scripts wait up to four minutes until every core is available (`kern.sched_recommended_cores`) and at least half of them are idle for about ten seconds, then go on with a warning that timings are unreliable. The run that makes the simulator waits up to 15 minutes, once. The warning is repeated at the end and kept in `cores.log` beside the results. Rerun failed tests on their own when the Mac is cool before deciding what they mean; don't raise their time limits.

## Off-screen tab-memory benchmark

```sh
ORIV_BACKGROUND_UI=1 python3 scripts/tab-memory.py --product --label mac-tab-memory \
  --policies native discard pressure --settle 30 --seconds 20 --focus-twenty
```

The isolated probe uses a synthetic page with 60 boxes, 120 paragraphs and a 1 Hz DOM timer. It opens tabs through WebKit's `target=_blank` delegate with the same site store as the opener. At 1, 10, 20 and back to 1 tab, it records the total physical footprint across responsible processes, CPU and wakeups per second for the full tree and WebContent, and the number of live views, released objects and snapshots. Each checkpoint starts after the requested settle time. `--focus-twenty` samples for two seconds at the other checkpoints and uses the full sampling interval at 20.

The `native` arm uses the build's WebKit scheduling policy and turns off the automatic reclamation monitor to measure a live working set and closure. With `--product`, the `discard` and `pressure` arms age background views by 75 seconds and run the product reclamation pass. The pressure case injects the policy without triggering system-wide pressure. Run the same script against both revisions, or reuse a saved isolated probe with `--reuse-app`. Results and the individual process samples stay under `build/tab-memory/<label>/`.

The probe uses an off-screen window and prohibits app activation. The selected page can be occluded, so treat the CPU and memory results as a matched off-screen comparison. Use the installed-app foreground benchmark separately for visible energy, compositor timing and site behavior.

## Manual browser acceptance

1. Launch into search. Confirm there is no Workspace, chat, dashboard or tracker navigation. Optional Mac & iPhone continuity is accessible through Settings; other-device tabs are in Library.
2. Create an isolated profile. Verify separate tabs, bookmarks, history, website logins and permissions. Switch back and confirm form/page state survives; archive/restore only the test profile.
3. Bookmark a synthetic page with Command-D, reopen it from Bookmarks, export/import HTML, undo the import from the notice and the Edit menu, and delete it. Repeat after relaunch. Private tabs cannot create persistent bookmarks. With a private window in front, Library → Import Bookmarks… adds them to the current profile, and the question names it.
4. Open `http://127.0.0.1:8768/quality`. Exercise navigation, find, zoom, reader text, PDF/webarchive export, HTTP authentication, uploads, downloads, pause/resume and edited-field protection. On a front page, **Read Page Text** says above the text that it found no main article.
5. Inspect per-origin permissions, private exceptions, data removal and protection modes. Use disposable website data when testing deletion. Actual OS permission grants/default-browser changes are separate user-controlled checks.
6. Exercise visible video/audio/fullscreen, conferencing, keyboard-only navigation, VoiceOver, large text and narrow layouts on supported devices.
7. Developer tools (attaching an inspector can't be automated). In a release build, with **Allow Web Inspector** off, Safari → Develop lists no Oriv pages. Turn it on (Mac: Settings → General → Developer; iPhone: Settings → Developer, plus Web Inspector in iOS Settings → Apps → Safari → Advanced and a cable or network connection to the Mac). Each regular tab is listed and inspectable without reloading, and private tabs are never listed. Turn it off and confirm open pages leave the list.
8. With a synthetic pre-upgrade database, verify active saved links appear as bookmarks, archived/trashed links stay excluded, other records remain intact and deleted bookmarks do not return on later launches. Keep a backup before any real upgrade.

No live account, shopping purchase, submitted form, cloud operation or external message is part of the automated checks. Current local builds are not a distribution or standards-conformance certification.

## Background Mac UI testing

The native Mac test scheme and `scripts/capture-mac-visuals.sh` default to `ORIV_BACKGROUND_UI=1`. The shared `BackgroundUIMode` installs accessory activation policy before SwiftUI shows a window and suppresses the normal launch window. Test/capture windows use its `Window` subclass, which places them 20,000 points beyond the union of all display frames and overrides frame constraints and placement so AppKit cannot pull them on-screen. They are layer-backed and ordered at the back; key-window tests may call `makeKey()` without activating the application. `--key` requests key-window behaviour; the legacy `--active` flag does not grant foreground permission.

Captures continuously audit `NSWorkspace.shared.frontmostApplication`, activation notifications, and every test-app window frame against every screen. Move/resize/update notifications and a 50 ms timer check placement. SwiftUI's own hidden measurement windows are moved before ordering and counted separately as `hiddenAuxiliaryRelocations`; any visible overlap fails the run and is immediately ordered out. Native Mac test teardown checks the cumulative audit too. Manifests must report accessory policy, positive frame/frontmost sample counts, and zero display/frontmost/activation violations after placement. Geometry checks use coordinates relative to the window. No window is moved onto a display or an active Space to repair rendering.

Background runs skip compositor and Liquid Glass captures before requesting WindowServer pixels. The PNG bridge is reserved for separately approved foreground runs and attempts only the isolated process's validated window IDs. Separately labelled `WKWebView.takeSnapshot` page images and opaque `cacheDisplay` candidates permit off-screen fallback review. A page snapshot does not verify Liquid Glass, and a cache candidate must be visually inspected before accepting non-glass chrome. `cacheDisplay` paints the glass that AppKit puts behind standard toolbar buttons and the selected Settings tab as plain white, so in dark pictures their light symbols disappear. A plain macOS toolbar does the same; it is not an Oriv defect. Never silently replace glass evidence with a 2D render.

System full screen, menu reveal and rendered video playback are foreground-only checks and are explicitly skipped in background mode. Sidebar full-screen layout can still be exercised by a clearly labelled geometry fixture in a normal background window; that is not a system transition test. `ORIV_FOREGROUND_UI=1` overrides the background default only after explicit orchestrator approval. Do not enable it during ordinary work. Use device tools for Simulator tests and never open the Simulator.app GUI.

The shared privacy compatibility fixtures use the same off-screen `BackgroundUIMode.Window` policy. A per-case observer checks the cumulative audit across native and shared cases; `BACKGROUND_UI_FINAL` records the final totals.

Shield geometry and real-popover presentation have separate native tests. The real-popover test opens Site Privacy, Site Information and Password AutoFill Help in off-screen windows. It checks the focus loop, Escape dismissal and address focus restoration using window-targeted events. It also checks actual key-window handoff when AppKit allows the inactive accessory app's browser window to be key.

Run `python3 scripts/check-background-ui.py` to catch direct Mac activation/raising calls and window construction outside the shared policy, including shared compatibility tests. Normal app usage without either UI-mode environment variable keeps its usual activation behaviour.


## Opt-in physical-device QA

`Tests/DeviceQATests` contains device XCUITest cases; `Tests/DeviceResourceTests` contains app-hosted hardware resource measurements. Both require `ORIV_DEVICE_QA=1`, reject simulator execution, and require a `.qa` bundle identity. They are deliberately excluded from the regular project and CI schemes.

Generate the local QA project under ignored `build/ios-device-qa/`, with a separate application identifier formed from the release identifier plus `.qa`, display name `Oriv QA`, development signing, empty app entitlements, and no continuity container, Handoff activity or URL-scheme registration. Keep the project specification, device selection, signing team and fixture LAN address in ignored local configuration. Verify the signed app and runner entitlements before installation. Never point these tests at the release app.

Run the ignored project's `OrivDeviceQA` UI scheme and `OrivDeviceResources` hosted scheme using `xcodebuild test` with the locally configured physical-device destination. Keep derived products separate when building UI and hosted suites: a UI-only build can remove the hosted test plug-in from the app bundle. Use `-collect-test-diagnostics never` to avoid collecting broad device diagnostics after a test infrastructure failure. Results and traces belong under `build/ios-device-qa/`.

For device fixtures, `scripts/qa-server.py --bind <Mac-LAN-address> --port <local-port>` explicitly binds that interface; its default stays loopback. The QA app may request Local Network permission. Do not use the Mac's loopback address from the phone. Only synthetic fixtures and read-only public pages are allowed; never sign in.

The QA build alone supports `ORIV_QA_REDUCE_MOTION=1` through the `ORIV_DEVICE_QA` compilation condition. This exercises Oriv's reduced-motion path without changing the system accessibility setting. A local memory-warning notification exercises only the QA process; it does not certify behavior under real system memory pressure. Display-link callbacks do not establish composited frame rate. Keep app-process footprint separate from WebKit helper-process memory, and distinguish process launches with warm caches from a reboot-cold launch.

### Release performance isolation

Use an optimized QA configuration with the diagnostic compilation condition absent. Exclude local native gesture probes as well as Swift diagnostic writers and signposts; inspect the app executable for their marker strings before accepting a measured run. Keep frame/signpost evidence in a separate diagnostic build. Retained XCTest video is evidence of recorded frames, not proof of the display refresh rate; report its actual frame rate.

For total memory, Activity Monitor can target all processes; VM Tracker requires individual process targets. Do not sum every WebKit process on the phone. The opt-in resource test records the identities of its own views' WebContent, Networking and GPU helpers, with epoch timestamps for aligning settled checkpoints. This debugging SPI lives exclusively in the device test bundle and is not included in either app target or distribution archive. Missing identity support must be reported, not replaced with an ownership assumption.

The navigation fixture compares full Oriv chrome against a bare view with the same timing-only observer and physical viewport. Report fresh-view and reused-view samples separately. Fresh views and ephemeral stores do not establish reboot-cold caches. Navigation request-to-commit and paint-message delivery are app-side intervals; JavaScript Navigation/Paint Timing values are document-relative and must not be labelled tap latency.

## Shortcuts, icons and local suggestions

`BrowserShortcutTests` sends actual AppKit key-down events through `NSApp` while
WebKit content and the native address editor own
focus. It checks wrapping/sidebar order, both hard-reload focus paths, and unique
reload menu equivalents. `AddressCompletionTests` verifies suffix selection,
Backspace suppression and Right Arrow acceptance with the real editor.

`SiteIconAndSuggestionTests` runs on Mac and headless Simulator. The privacy
fixture on port 18768 serves a cookie-protected SVG icon, exercising WebKit-cookie
transfer, regular persistence, private erasure, lazy sleeping-tab lookup, and
cache bounds. `LocalSuggestionTests` measures eight indexed queries over 10,000
history records with an open tab; each must complete within 16 ms. Normalization
and index construction run separately on the suggestion actor. Results print
`SUGGESTION_QUERY` and `SUGGESTION_PERF` timings.

For the four background sidebar/favicon and suggestion captures, run
`ORIV_BACKGROUND_UI=1 ORIV_BATCH_VISUALS=1 ./scripts/capture-mac-visuals.sh build/batch-0.14/visuals`.
Use a fresh empty output directory for each run. These app-owned, off-screen
layout snapshots do not establish foreground Liquid Glass/compositor fidelity.

## Safari-like Mac sidebar

`SidebarGlassTests` covers metadata filtering, memory-only private pins on Mac, explicit
section drops and scoped row reorder, context-menu command dispatch, spoken
labels, rail geometry/toggle, search focus/Escape and arrow/Return navigation, including 60 lazy rows in
expanded and rail modes after the real keyboard toggle.
BrowserKit additionally round-trips pin/order persistence and the existing
continuity pin metadata allowlist. Existing Ctrl+Tab tests exercise pinned-first
order with actual native events.

`SidebarBehaviorTests` also loads the cookie-protected `rel=icon` fixture in a
live off-screen window, checks the row and rail's rendered green artwork within
ten seconds, and verifies sleeping rows read only their regular profile's disk
cache. Its 780 pt window test invokes the native key equivalent, checks that an
explicit overlay stays open after 1.5 seconds without changing the WKWebView or
JavaScript viewport width, and exercises repeat toggle, menu request, native
button click, Escape and outside-click dismissal. The direct history-scroll
fixture disables the optional completion callback to retain its icon-free
control; the compatibility test separately verifies discovery remains blocked
through restoration and resumes automatically after the destination cover clears.

For opt-in real-site favicon comparisons, set `ORIV_BACKGROUND_UI=1`,
`ORIV_GLASS_SCENE=sidebar-live` and an explicit comma-separated `ORIV_LIVE_SITES`
list of HTTPS URLs, then run `./scripts/capture-mac-visuals.sh --glass --key`
with a fresh output directory. This captures expanded, 780 pt rail and explicit
overlay states without seeding icons or manually requesting discovery. Geometry
receipts include both native and JavaScript page widths and per-tab cache status.

Run `ORIV_BACKGROUND_UI=1 ORIV_GLASS_SCENE=sidebar-b ./scripts/capture-mac-visuals.sh --glass build/sidebar-b/after`
for 18 real-window scenes: light/dark × 820/1280 pt × expanded/rail × 12/60 tabs,
plus expanded/rail views of a private link tab. The pages are locally generated and
tinted; favicons are generated PNGs read through the production cache. All data
is synthetic and isolated. Background output explicitly labels opaque layout
fallbacks and page snapshots; it never establishes live Liquid Glass fidelity.
Use a fresh empty output directory. Keep side-by-side comparisons under ignored
`build/sidebar-b/` and review the actual images.

The 100-tab probe scrolls the real native scroll view for 180 steps with the
same sleeping metadata records, first with solid accessibility material and
then system glass. It reports p50/p95/max main-thread native layout/display CPU,
steps over 16.67 ms, and verifies zero WebView creation. The p95 must fit a 60 Hz
CPU frame budget. Search and toggle/reorder probes also cover 12/50/100 tabs.
These are off-screen CPU measurements, not compositor FPS, GPU hitch, loaded-page
memory or total WebKit-process measurements. Live tinted-page glass, inactive
window material, VoiceOver reading/focus and real pointer drag/menu tracking
remain foreground acceptance checks. The native AX-tree test explicitly skips
when SwiftUI exposes no descendants in an off-screen accessory window; model
labels and native key-event tests continue to run.

### Sidebar drag frame pacing

The Debug app can measure display-link delivery during a manual drag. Set
`ORIV_SIDEBAR_DRAG_FRAMES=1` in the app's launch environment, or set the Debug
app's `SidebarDragFramePacing` user default to true. For an owner-run test from
the checkout, launch the rebuilt bundle with the environment variable.

```sh
ORIV_SIDEBAR_DRAG_FRAMES=1 build/tests-mac/Build/Products/Debug/Oriv-Dev.app/Contents/MacOS/Oriv-Dev
```

Each ended drag appends one JSON record to
`Library/Containers/local.personalbrowser.qa/Data/Library/Application Support/Oriv/sidebar-drag-frames.jsonl`
under the current user's home directory. The record contains the interval
count, p50, p95 and maximum in milliseconds for the drag and each sampled
phase. Each hitch includes its phase and the expected interval. A hitch is
an interval greater than 1.5 times the preceding callback's expected frame
duration. Compare each hitch with the `mainThreadWork` entries for that drag.
Each entry has its phase, the next interval's frame number, its start offset in
milliseconds from recorder creation, and its main-thread duration. The
`dragBegin` offset can be slightly negative because recording starts inside it.

- `dragBegin` covers drag registration and taking the cached preview pair.
- `dragSetup` covers source concealment and any empty drop heading.
- `previewSwap` covers installing the cached row or tile image.
- `dropRelease` covers accepting the drop and giving AppKit the landing frame.
- `dropCommit` covers publishing the move and reconciling the collection after
  the landing handoff.

The log contains timing and drag phases only. Delivery gaps measure
main-run-loop pacing. WindowServer render time requires separate measurement.

### Live sidebar drag trace

With permission for foreground QA, start the reviewed debug bundle at
`build/tests-mac/Build/Products/Debug/Oriv-Dev.app` with synthetic test
tabs. From the checkout, attach Instruments to the already running QA process.

```sh
oriv_qa_pid=$(pgrep -fx "$PWD/build/tests-mac/Build/Products/Debug/Oriv-Dev.app/Contents/MacOS/Oriv-Dev")
xcrun xctrace record --template 'Animation Hitches' --instrument 'os_signpost' \
  --attach "$oriv_qa_pid" --time-limit 60s \
  --output "build/sidebar-drag-$(date +%Y%m%d-%H%M%S).trace"
```

If the bundle was launched from a different path, use the PID of that QA
process. While recording, drag a row to Pinned and a pin back to Tabs. Reorder
inside both sections and in the collapsed rail, cross a grid row boundary,
hold at the scroll edges, and cancel with Escape. Repeat with Reduce Motion.
Compare dropped frames and hitch duration near each gesture at the display's
actual refresh rate.

Filter the signpost instrument to subsystem `Oriv` and category
`SidebarDrag`. `DragImage` measures preview rendering, normally before the drag.
`DragStart`
and `DragSetup` identify the native session start and preparation of any empty
target. `DraggingUpdated` measures pointer validation and routing.
`DragRelayout` measures the applied gap and temporary section changes.
`DropCommit` measures the model move after the destination handoff. Compare these
intervals with the Hitches, Core Animation Commits and Frame Lifetimes tracks.

The off-screen frame-sequence test attaches per-display-link JSON samples with
item presentation frames and opacity, projected targets, scroll position and the
simulated dragging item's frame. It covers both reorder formats, both pin
crossings, the rail, edge scroll, cancellation and the drop handoff. The native
drag image is owned by AppKit, so its screen compositing and physical pointer
tracking remain manual checks.

The off-screen 100-tab drag probe measures callback and layout CPU at 60 and
120 Hz input cadences. A separate test asserts that equivalent slots schedule
zero additional relayouts as a guard against layout-attribute allocation churn,
and that neighboring views survive the committed move. For live heap evidence,
use the Allocations template with the same gestures and inspect allocation
stacks inside `DraggingUpdated` and `DragRelayout`.

Run `ORIV_BACKGROUND_UI=1 ORIV_GLASS_SCENE=sidebar-v3 ./scripts/capture-mac-visuals.sh --glass build/sidebar-v3`
for full browser window layouts in Light, Dark, Black, Sky and Rose, including
the rail, 220 and 360 pt widths, private states, Increase Contrast and RTL.
The manifest labels the synthetic glass input and records the background UI audit.

For sidebar contrast regression evidence, run
`ORIV_BACKGROUND_UI=1 ORIV_GLASS_SCENE=sidebar-contrast ORIV_CAPTURE_TICKS=600 ./scripts/capture-mac-visuals.sh --glass build/release-0.15.0/contrast`
with a fresh output directory. It covers window light/dark appearances ×
white/black/purple pages × expanded/rail/search, plus the same 18 cases with
Reduce Transparency and Increase Contrast (54 cases). Search contains `wiki`.
The normal cases inject a known sampled colour in place of the compositor's
glass output and render the production contrast backing and controls. The
PNG suffix `synthetic-composite` and manifest distinguish this from live glass.
The sidebar is hosted separately from the header's remote glass layers; the
page is a labelled colour swatch and the header is a layout spacer.
Accessibility cases exercise the opaque material and selection outline through
local capture overrides, without changing system accessibility settings.

`scripts/check-contrast.py` reads the backing and highlight opacities from the
sidebar source, composites them over both page extremes, purple, grey, teal and orange, and
checks text at 4.5:1 and icons/indicators at 3:1, including nested fields,
selection, hover, pressed utility buttons and opaque accessibility variants.
The dedicated sidebar palette also applies inside T3 profiles. `--negative-sidebar-test` removes the backing
in the model and must catch the original fixed-foreground/glass mismatch.
Appearance → Sidebar sets the backing live for all Mac windows. Balanced
(70%) is the default, High is 92%, and Solid omits the glass. Reduce Transparency
and Increase Contrast force the opaque backing at every step. To capture all
three steps in Light, Dark and T3 Code for the expanded sidebar and rail, plus the settings control, off-screen, run
`ORIV_BACKGROUND_UI=1 ORIV_GLASS_SCENE=sidebar-opacity ./scripts/capture-mac-visuals.sh --glass build/sidebar-opacity`.
The captures blend the production backing over a synthetic desktop pattern. Row fills composite over that backing.
The filled Mac address capsule follows the page colour with a guarded 10% dark
lift / 6% light shade;
plain header glyphs use the page's explicit contrasting foreground. It avoids colour-scheme flips
during navigation or scrolling. Foreground compositor fidelity remains a
separate, explicitly authorized acceptance check.

For the focused toolbar, sidebar and start-page evidence, run
`ORIV_BACKGROUND_UI=1 ORIV_GLASS_SCENE=p2 ./scripts/capture-mac-visuals.sh --glass --key build/p2-2026-11-20/visuals`.
The fixtures include populated and cleared history, a private start page, duplicate
titles, native traffic-light geometry and a tab menu command inventory. The colour
cases use a synthetic glass input and the two opaque accessibility fallbacks in
both appearances. Native menu tracking and live glass require foreground acceptance.

## Mac Settings materials

Run the Settings capture matrix using a fresh output directory.

```sh
ORIV_BACKGROUND_UI=1 ORIV_GLASS_SCENE=settings-v3 \
  ./scripts/capture-mac-visuals.sh --glass build/design-v3-settings/after
```

The 63 PNGs cover seven toolbar panes in Light, Dark and Black with standard,
Reduce Transparency and Increase Contrast settings. The two accessibility modes
use local environment overrides. The native toolbar and views render in owned,
off-screen windows. Standard Light and Dark use the opaque chrome token in
off-screen snapshots because AppKit's behind-window compositor is unavailable.
The manifest records the foreground-only skips and activation and display audit.

`SettingsToolbarTests` uses the native toolbar actions to check selection,
content geometry, pane sizing and profile switches. The Settings contrast model
checks opaque cards over extreme material outputs, opaque canvas variants and
stronger Increase Contrast boundaries. Run
`python3 scripts/check-contrast.py --negative-settings-test` to verify that a
translucent group fails the model.

In an owner-approved foreground pass, open Settings with and without a browser
window, move it over white, dark and saturated wallpapers and a busy window,
and switch between active and inactive states. Check native toolbar selection
and scrolling beneath it, fully opaque accessibility and Black variants,
VoiceOver, Full Keyboard Access, and resizing on the smallest supported display.
Switch profiles with Settings open and verify the selected pane, any draft
profile edits and the scope of a pending data sheet.

## Opt-in pre-release accessibility audit

Get the owner's approval before running the foreground XCUITest audit. Run
`ORIV_A11Y_AUDIT=1 ./scripts/check-accessibility.sh mac` for the Mac start page,
expanded sidebar, rail, and Settings. Run
`ORIV_A11Y_AUDIT=1 ORIV_IOS_SIMULATOR_ID=<isolated-simulator-id> ./scripts/check-accessibility.sh iphone`
for the iPhone start page, tab grid, Library, and Settings. The runner reports
all issues from `performAccessibilityAudit` and stores its result bundle under
`build/accessibility.*/`. Both audit schemes are separate from the browser and
iPhone gates and CI. The audited app launches with disposable browser state.

For the 30-private-tab grid timing workload, run
`ORIV_GRID_TIMING_ONLY=1 ./scripts/check-iphone.sh` headlessly. The original
workload measures callback gaps over three open, close and select cycles. Its
150 ms limit holds while macOS lets the Mac use all its cores. It waits for that
first, and measures again when cores were held back during a pass over the limit;
every pass prints an `ORIV_GRID_CALLBACK` row with its cores, and the last pass
always counts. The
opening matrix tests 30 private tabs with isolated and shared stores, with and
without thumbnail capture. Each configuration uses a fresh grid with two
mounted-in-turn WebKit fixtures and 28 lazy tabs. It records the first open
and three warm reopens. `ORIV_GRID_OPEN` rows report actual callback gaps,
main run-loop wake-to-wait duration, first observed motion and settlement.
The matrix has signposts and records timing without a hard threshold.
These simulator scheduling measurements do not measure physical frame delivery.

For visual changes to the iPhone grid or bottom controls, collect before and
after runs on the same simulator. Compare the open, close and tap-to-open
callback maxima and the 30-private-tab opening matrix. Keep the capture
inventory separate from timing runs. In the iPhone design inventory, compare
Light, Dark and accessibility XL, including the address editor and suggestions.
On a physical iPhone, verify both grid gestures, mode and profile switching,
and the suggestions panel with the keyboard visible in portrait and landscape.
Check VoiceOver order and Dynamic Type with the keyboard, and test control
glass with Reduce Transparency and Increase Contrast.

## CloudKit timing on Mac and iPhone

The DEBUG timing probe uses the ContinuityDevelopment CloudKit environment and
a private zone named `OrivSyncTiming-<run UUID>`. Its `OrivSyncTimingV1`
records contain only a synthetic trial number. The two apps alternate writes,
waiting for the counterpart's record before moving to the next trial. The
Mac deletes the run's zone and all its records after trial 20 or a handled
failure. Leave regular continuity disabled and keep the timing app in the
foreground on iPhone. The Mac starts with its window suppressed.

Run only in a separately authorized owner session, with both devices signed
into the same iCloud account and automatic date and time enabled. Use the
development signing configuration in [Contributing](../CONTRIBUTING.md).
CloudKit Development must permit creation of the synthetic record type.
Keep the run UUID, logs and local signing configuration under ignored
`build/`. No push subscription is used. Report these numbers as write-to-poll
latency with a one-second nominal poll interval, request time, possible CloudKit
backoff and cross-device clock uncertainty. A shared-account cross-device
latency is distinct from the regular browser's APNs delivery or reconciliation.

1. Generate a new run UUID, then build the signed Mac timing app without installing it.

   ```sh
   mkdir -p build/sync-timing
   uuidgen > build/sync-timing/run.txt
   xcodebuild -project PersonalBrowser.xcodeproj -scheme OrivContinuityMac \
     -configuration ContinuityDevelopment -destination 'platform=macOS' \
     -derivedDataPath build/sync-timing/mac -xcconfig Config/Local.xcconfig build
   ```

2. In Xcode, select `OrivContinuityMobile` and the owner's iPhone. In the Run
   action, use `ContinuityDevelopment` and the local signing team. Set the
   environment variable `BROWSER_TESTING=1` and add two launch arguments,
   `--oriv-sync-timing` and the UUID from `build/sync-timing/run.txt`. Run
   the development app. Wait for the CloudKit Timing screen.
3. Start the Mac command and tap **Start 20 Trials** on the iPhone within two
   minutes. Leave both running to completion.

   ```sh
   set -o pipefail
   run_id=$(cat build/sync-timing/run.txt)
   mac_executable="build/sync-timing/mac/Build/Products/ContinuityDevelopment/Oriv-Continuity-Dev.app/Contents/MacOS/Oriv-Continuity-Dev"
   ORIV_BACKGROUND_UI=1 BROWSER_TESTING=1 "$mac_executable" \
     --oriv-sync-timing "$run_id" | tee build/sync-timing/mac.log
   ```

4. Tap **Export Timing Log** on the iPhone and save the JSONL file. Transfer it
   locally as `build/sync-timing/iphone.jsonl`, then summarize the two logs.

   ```sh
   python3 scripts/sync-timing.py "$(cat build/sync-timing/run.txt)" \
     build/sync-timing/mac.log build/sync-timing/iphone.jsonl
   ```

   The report requires paired send/receive events for all 20 trials in each
   direction, matching UUIDs, two completions and the Mac cleanup event. It
   reports the median and nearest-rank p95. Local parser and statistics tests
   run with `python3 scripts/test-sync-timing.py` and require no CloudKit access.
5. If the Mac was interrupted or reports unsuccessful cleanup, stop both runs
   and use the original UUID and same development account to remove that exact
   zone. Start any retest with a new UUID.

   ```sh
   ORIV_BACKGROUND_UI=1 BROWSER_TESTING=1 "$mac_executable" \
     --oriv-sync-timing "$(cat build/sync-timing/run.txt)" --oriv-sync-timing-cleanup
   ```
