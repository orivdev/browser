# Extensions on Mac

Oriv runs a fixed list of web extensions with WebKit's `WKWebExtension`. There is no way to add one that isn't on the list. What people are told is in [Privacy controls](privacy.md#extensions-on-mac).

## Rules

- **The list is in the app.** `ListedExtension.all` names each version's download, size and SHA-256. `scripts/check-browser-scope.py` fails if a download isn't a fixed GitHub release, if the check is gone, or if anything else loads an extension.
- **Adding it is the consent.** `access` must say, in plain words, which pages the version can read and which services it contacts. The version then gets the permissions its manifest declares. Later requests are refused, and so are native messages.
- **Regular tabs only.** Private tabs get no controller, and the tab list extensions see leaves them out.
- **No interruptions.** Pages an extension opens by itself just after it starts, such as a welcome page, stay closed.

## Listing one, or moving to a new version

1. Take the maker's own release file, never a "latest" address, and read its manifest and what it contacts.
2. Try it inside Oriv: its button, its options, what it's for, and that pages go back to normal after it's removed.
3. Update the version, download, size, SHA-256 and `access`. An installed older version is replaced at the next launch.

## WebKit behavior to know

- A web view gets its extension controller only when it's created. A page that was open when an extension is added or removed is built again. One with typed text, media, a download or a sent form waits until it's reloaded, or until the tab moves to another page.
- `runtime.onInstalled` says "install" only when the controller is more than five seconds old. `BrowserExtensions.settleTime` waits for that, since SponsorBlock makes its own ID on that message.
- WebKit crashes when the last holder of a process pool that served extensions goes away, so `BrowserExtensions` keeps those pools until Oriv quits.
- Non-persistent website data counts as private browsing, so extensions never reach those pages. Tests that need one to run use the default store.
