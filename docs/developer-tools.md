# Developer tools

Oriv's developer tools are built in phases. What users see and what each tool can read is described in [privacy](privacy.md#developer-tools); shortcuts are in [keyboard shortcuts](keyboard-shortcuts.md).

| Phase | What it adds | Status |
| --- | --- | --- |
| 1 | **Allow Web Inspector** (Mac and iPhone): Safari's Develop menu can inspect regular tabs. Off in release builds, device-wide, never synced; private tabs never inspectable. | Built |
| 2 | Mac **Develop** menu while that setting is on: Show Page Source (⌥⌘U), Empty Caches (⌥⌘E), Disable JavaScript and User Agent for the selected tab. iPhone: View Page Source, and Request Desktop Website for everyone. | Built |
| 3 | Web Inspector inside Oriv on Mac: Show Web Inspector (⌥⌘I), Show JavaScript Console (⌥⌘C), Start Element Selection (⇧⌘C), and Inspect Element in the page's context menu. Opens in its own window. | Built (WebKit SPI) |
| 4 | Optional on-device panel for iPhone (console, elements, network timings, storage). | Not planned |

Everything uses public WebKit API except Phase 3. `isInspectable` is the only public inspector switch in the macOS 27.2 SDK; it allows Safari to attach but doesn't give an in-app inspector.

## Phase 3 findings (December 2026)

A temporary test inside the sandboxed, ad-hoc-signed development app (macOS 26.7.4) confirmed that WebKit's private inspector works under App Sandbox:

- Setting the private `developerExtrasEnabled` preference by key-value coding, then calling `_inspector.show()` on the web view, connected and showed Web Inspector. `isConnected`, `isVisible`, `showConsole`, `close`, `attach`, `detach` and `toggleElementSelection` all exist on `_WKInspector`.
- The inspector docks by default and resizes the inspected web view itself (900×600 became 900×126 in the test). Oriv's `WebViewHost.layout()` rewrites the web view's frame on every pass, so Phase 3 should open a detached inspector first and dock later.
- Not verified: Hardened Runtime and Developer ID signing. These restrict code loading and memory, not messages to system frameworks, so no difference is expected; check with `scripts/release-mac.sh --verify-only` before shipping.

## How Phase 3 is built

`WebInspector` (`Packages/BrowserKit/Sources/BrowserEngine/WebInspector.swift`) holds every private call, and only compiles on macOS, so the App Store iPhone build has none of it.

- Each tab's page gets WebKit's private developer extras only while Allow Web Inspector is on and the tab isn't private. That turns on the inspector and WebKit's own **Inspect Element** context menu item for that page. Each tab has its own `WKPreferences`, so a private tab never gets them.
- Calls go through typed method lookups, never key-value coding, so a missing call can't raise an exception. `WebInspector.missingCalls` lists any call this macOS lacks; when it isn't empty the Develop items are hidden and nothing private is called. `DeveloperToolsTests.testThisMacOSStillHasEveryWebInspectorCall` fails when a macOS update removes one.
- The inspector always opens in its own window. WebKit docks it into the page the first time; the Mac UI delegate's private `_webView:didAttachLocalInspector:` callback detaches it, and WebKit then remembers that. Docking isn't supported, because Oriv lays out the page view itself and moves it between tabs; the inspector's dock buttons put it back in its window.
- Turning Allow Web Inspector off closes open inspectors. Closing or discarding a tab closes its inspector, and a tab with an open inspector is never discarded in the background.
- `WebInspectorTests` checks the window, page size and element selection in the sandboxed app. It needs an approved foreground run (`ORIV_FOREGROUND_UI=1`), because background test runs can't show the inspector's window.
