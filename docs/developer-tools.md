# Developer tools

Oriv's developer tools are built in phases. What users see and what each tool can read is described in [privacy](privacy.md#developer-tools); shortcuts are in [keyboard shortcuts](keyboard-shortcuts.md).

| Phase | What it adds | Status |
| --- | --- | --- |
| 1 | **Allow Web Inspector** (Mac and iPhone): Safari's Develop menu can inspect regular tabs. Off in release builds, device-wide, never synced; private tabs never inspectable. | Built |
| 2 | Mac **Develop** menu while that setting is on: Show Page Source (⌥⌘U), Empty Caches (⌥⌘E), Disable JavaScript and User Agent for the selected tab. iPhone: View Page Source, and Request Desktop Website for everyone. | Built |
| 3 | Web Inspector inside Oriv on Mac: Show Web Inspector (⌥⌘I), JavaScript Console (⌥⌘C), Start Element Selection (⇧⌘C), Inspect Element in the context menu. | Not started; needs WebKit SPI |
| 4 | Optional on-device panel for iPhone (console, elements, network timings, storage). | Not planned |

Everything uses public WebKit API except Phase 3. `isInspectable` is the only public inspector switch in the macOS 27.2 SDK; it allows Safari to attach but doesn't give an in-app inspector.

## Phase 3 findings (December 2026)

A temporary test inside the sandboxed, ad-hoc-signed development app (macOS 26.7.4) confirmed that WebKit's private inspector works under App Sandbox:

- Setting the private `developerExtrasEnabled` preference by key-value coding, then calling `_inspector.show()` on the web view, connected and showed Web Inspector. `isConnected`, `isVisible`, `showConsole`, `close`, `attach`, `detach` and `toggleElementSelection` all exist on `_WKInspector`.
- The inspector docks by default and resizes the inspected web view itself (900×600 became 900×126 in the test). Oriv's `WebViewHost.layout()` rewrites the web view's frame on every pass, so Phase 3 should open a detached inspector first and dock later.
- Not verified: Hardened Runtime and Developer ID signing. These restrict code loading and memory, not messages to system frameworks, so no difference is expected; check with `scripts/release-mac.sh --verify-only` before shipping.

Phase 3 rules if it goes ahead: Mac only (never in the App Store iPhone build), every private call checked with `responds(to:)` first and its menu items hidden when it fails, a test that fails when a macOS update removes a call, and never for private tabs.
