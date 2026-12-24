# Extensions on Mac

Oriv runs a fixed list of web extensions with WebKit's `WKWebExtension`. There is no way to add one that isn't on the list. What people are told is in [Privacy controls](privacy.md#extensions-on-mac).

## Rules

- **The list is in the app.** `ListedExtension.all` names each version's download, size and SHA-256. `scripts/check-browser-scope.py` fails if a download isn't a fixed GitHub release, if the check is gone, or if anything else loads an extension. The archive is kept, and checked again at each launch before its files are used.
- **Adding it is the consent.** `access` must say, in plain words, which pages the version can read and which services it contacts. The version then gets the permissions its manifest declares. Later requests are refused, and so are native messages.
- **One profile, regular tabs only.** The controller uses the profile's own website data store. Private tabs get no controller, and the tab list extensions see leaves them out.
- **Only while it's used.** An extension can open, move or close tabs, show its pages, or ask to open an app from its `apps` only in the two minutes after the person clicked its button or Options, or while its pop-up or page is in front. A button it adds to a website doesn't count, so options are also in Settings.

## Listing one, or moving to a new version

1. Take the maker's own release file, never a "latest" address, and read its manifest and what it contacts.
2. Try it inside Oriv: its button, its options, what it's for, and that pages go back to normal after it's removed.
3. Update the version, download, size, SHA-256 and `access`. The older version stops at once and the new one is downloaded at the next launch. If `access` changed, or the manifest declares more, it stays off until the person agrees again. If the manifest declares more, `access` must say what's new, since that's what the person reads. Otherwise, don't reword it without a reason.

## WebKit behavior to know

- A web view gets its extension controller only when it's created. A page in front changes only when the person reloads it, and then gets a new view if it needs one. That view keeps the history but not session storage, like a background tab that slept. Background pages with nothing to lose are put to sleep instead.
- `runtime.onInstalled` says "install" only when the controller is more than five seconds old. `BrowserExtensions.settleTime` waits for that, since SponsorBlock makes its own ID on that message.
- WebKit keeps a note of each extension identifier after its data is deleted, and then doesn't report a new install. Each time one is added it gets a new identifier.
- WebKit crashes when the last holder of a process pool that served extensions goes away, so `BrowserExtensions` keeps those pools until Oriv quits.
- Non-persistent website data counts as private browsing, so extensions never reach those pages. Tests that need one to run use the default store.
