# Browser architecture

`BrowserCore` contains URL/search interpretation, browser/profile records, JSON persistence and one read-only legacy bookmark adapter. It has no UI dependency. `BrowserEngine` depends only on BrowserCore and system frameworks; it owns WebKit configuration, tab/session lifetimes, site settings, content blocking and transient reader extraction. No AI, EventKit or productivity package remains in the build. Optional CloudKit browser continuity uses an explicit metadata allowlist.

The Mac and iPhone apps provide their own native browsing UI, website dialogs, file selection and download handling. Mac supplies keyboard commands, printing and export. iPhone supplies Browse, Bookmarks, Settings and the standard page share sheet. There is no separate Share extension. The optional browser continuity transport is shared by both apps; dedicated signing configurations enable its iCloud capability.

## Browser lifetimes

Each tab creates a WebKit view on demand. Restored background pages wait for selection, and recently used live Mac pages switch under the existing destination cover. Detached Mac views use WebKit's idle suspension. WebKit keeps playing media and capture active, and Oriv keeps downloads and fullscreen or picture-in-picture presentations schedulable. Loading pages follow WebKit's active-load rules.

On Mac, a session checks once a minute for background GET pages unused for ten minutes. With more than eight live views, it can trim the oldest eligible views to eight after one minute of disuse. Memory-pressure warnings and critical events override the recent-live reserve while retaining a sixty-second use guard. Selected tabs in the active profile and pinned, private, edited, unsafe-request, media, capture and downloading pages keep their views. Selection, navigation, activity and age are checked again after bounded WebKit callbacks. iPhone shares the discard and restoration path and keeps its platform scheduling.

Discarded pages keep WebKit `interactionState`, view size and scroll coordinates only in RAM. Selection restores the same tab and website store, including back/forward history and scroll. The destination cover uses the last available snapshot until the replacement page has rendered and restored its scroll position. Full application restart restores URL metadata. A terminated selected GET page reloads once with a thirty-second crash-loop guard. Background failures wait for selection or profile activation. Edited fields and unsafe or unknown requests require manual recovery.

Each profile owns a browser session, site rules, blocker preferences and separate persistent website storage. Controllers are created when selected, or as inactive data sources after continuity opt-in. Sync does not activate their WebViews. Controllers remain available across profile switches. Idle views in inactive profiles are also reclamation candidates, including the last selected view after five minutes or under pressure. The existing profile boundary pauses playback, stops camera and microphone capture, and suppresses new website prompts. Existing downloads retain their owner.

Private tabs use separate ephemeral stores by default. WebKit popups share the opener’s store. With isolation off, new private tabs share a store scoped to the session. Each store is discarded when its last tab closes. Closing the last private tab also clears private site exceptions and rules. Private records never enter history, bookmarks, restored sessions or reopen history. Explicitly saved downloads can remain on disk; private browsing is not network anonymity.

`BrowserSession` owns URL/title bookmarks independently of any saved-content database. Snapshots are atomic, bounded and protected by a last-valid backup. Unknown future versions pause writes rather than silently rolling back. Bookmarks remain scoped to their profile and can optionally sync. Website login data always remains local to the device and profile.

## Tab order and closing

New Tab adds a tab at the end. A tab opened from a page (a link opened in a new or background tab, a page that opens a window, or Duplicate) goes right after that page and after the tabs it already opened, so links opened one after another keep their order. Moving a tab away or closing it ends its place in that run. Tabs opened from a pinned tab, or into the other privacy group, go at the end of their group. Which tab opened which is kept in memory only.

A page counts as edited only while it holds text you typed and haven't sent: text in a text area or rich editor, or in two or more single-line fields. Search and filter boxes, passwords, checkboxes, menus and sliders never count, and neither does text that was submitted, deleted, emptied by the site after sending, or removed with its form. Each frame reports separately, and only real typing counts, so page scripts can't mark a page edited. On Mac, ⌘W and the tab close button ask before closing an edited page; quitting Oriv asks too. iPhone closes regular tabs without asking, and Recently Closed can reopen them. Edited pages are also kept loaded in the background and aren't reloaded automatically after a crash.

## Upgrade and data preservation

Session format 3 removes old Workspace/dashboard/conversation destinations during restoration, preserving regular tabs, pinning, history and bookmarks. Formats 1 and 2 remain readable. Older builds cannot safely edit format 3 sessions and should preserve them as unsupported.

`LegacyBookmarkReader` recognizes the two historical Core Data models and opens the old `workspace.sqlite` read-only. It fetches only saved-link metadata. Active HTTP(S) links retain their UUID, title and creation date; archived/trashed links are excluded. The original database, notes, attachments, cloud replica files and credentials are neither rewritten nor deleted. An unknown/corrupt legacy database produces a visible migration notice and leaves ordinary browsing available.

The one-time import runs asynchronously outside browser construction. Its receipt is saved with the browser session. Subsequent bookmark edits/deletions do not alter the legacy database or re-import deleted bookmarks. Existing browser links added while import is running are retained. Synthetic tests verify historical formats, metadata preservation and byte-for-byte preservation of the old database.

A small launch-time compatibility cleanup removes only old `oriv.action.*` / `oriv.profile.<UUID>.action.*` notifications, without requesting permission. There is no notification scheduler, reminder UI or EventKit reconciliation. Credentials from removed integrations remain untouched in Keychain and are never read by this build.

## Privacy boundaries

Navigation permits HTTP(S) or safely encoded searches and rejects embedded credentials/executable URLs. WebKit handles TLS; the app has no trust bypass. Native dialogs identify their source. External application links require confirmation. Search suggestions use local records; the browser’s ordinary path contains no app-owned AI or analytics client. The browser-only CloudKit transport is constructed only after continuity opt-in. Website stores never enter its data model. See [continuity](browser-continuity.md).

WebKit supplies the web engine and its security behavior. The app supplies isolation and permission boundaries, content rules, safe file handling and visible controls. Static inspection is not a network privacy audit or proof of complete tracking/fingerprinting protection. See [browser quality](browser-quality.md) for the next acceptance gates.
