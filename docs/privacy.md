# Privacy controls

Oriv uses the same privacy engine on Mac and iPhone. Settings → Privacy applies to the selected profile, including its private tabs. Existing users retain their saved Off/Balanced/Strict blocker choice. New settings default to link cleaning on, HTTPS upgrades on, native Global Privacy Control on where available, YouTube filtering on (Mac only), and cookie-banner handling set to Reject. A saved cookie-banner Off or Hide choice is preserved.

Open **Site Privacy** from the page menu. Each layer shows its effective setting, the blocker mode, and the bundled list version. Turn off one layer for the current exact hostname, or choose **Turn Off Protections for This Site**. Changes offer a reload; until you choose it, the page and what you typed stay as they are. Reset Site Protections removes overrides. Off in profile settings takes priority over a site's switch. Scheme/port changes share an exception, while subdomains have separate exceptions. Private exceptions remain memory-only and are erased with the last private tab.

## Crash reports

**On Mac**, Oriv sends nothing automatically. After the first window opens, Oriv keeps a small local marker with its version, build, start time and a value that changes when the Mac restarts. A normal quit removes it. If it's still there and your Mac hasn't restarted, you may see a notice in a regular window. Force Quit can leave the same marker as a crash. Turn the notice off in Settings → Privacy → Crash reports.

You can always choose **Help → Report a Crash…**. Oriv can read only the file you choose in the Mac file picker. Look for the newest Oriv file ending in `.ips` that matches the crash. If there's no file, there's nothing to send. Oriv checks that the report has the same bundle identifier as this copy of Oriv. It keeps no copy of the file or permission to reopen it.

The sheet shows a report made on your Mac. It can include the Oriv and macOS versions, build number, Mac model, processor type, error codes and stack frames from known Oriv and Apple binaries. It leaves out web addresses, page titles, file paths, account names, device identifiers, exception messages and text you typed. **Copy** and **Save** give you the complete filtered report. Closing the sheet forgets the report.

**Open Issue on GitHub** sends the title and the exact GitHub preview to GitHub in a regular tab. A long report is shortened to the first frames of the crashed thread. Oriv keeps this draft address out of saved tabs, History and Handoff. GitHub receives it when the page opens, even if you decide against posting. You need a GitHub account and the issue becomes public when you submit it. Never attach the original crash file.

**On iPhone**, Oriv has no crash reporting screen and sends no crash reports itself. For App Store downloads, [Apple's analytics sharing setting](https://support.apple.com/en-us/108971) controls whether Apple shares crash reports with developers. See Settings → Privacy & Security → Analytics & Improvements → Share With App Developers. For beta builds, [TestFlight automatically shares crash logs and usage information](https://www.apple.com/legal/privacy/data/en/test-flight/) with the developer regardless of that setting.

## Private tab isolation

**Isolate each private tab** is on by default on Mac and iPhone and applies to tabs opened after a setting change. The setting applies to every profile on this device. New private tabs, duplicates and links explicitly opened in another tab by Oriv start with fresh, non-persistent cookies, local storage, IndexedDB, caches and service worker state.

WebKit-created windows, including sign-in popups and site links that request a new window, use their opener’s store to preserve login and opener behavior. The store lasts until the last tab in that group closes. Turn isolation off to let newly opened private tabs share one ephemeral store within their session. Closing the last tab using that store discards it. Private tabs stay out of saved sessions and Reopen Closed Tab.

A [link opened privately from another app](browser-continuity.md#links-from-other-apps) always starts with its own temporary store, even with isolation off. Its popups use that store. Duplicating the tab or choosing to open a link in a new private tab follows the usual isolation setting.

On iPhone, Oriv covers private pages and the private tab grid whenever it isn’t in front, so the app switcher doesn’t show them. The cover is also there while Control Centre, Notification Centre or a system question is open, and goes when you return. Regular pages aren’t covered.

A link that may sign you in or work only once asks where to open before anything loads. Oriv decides that on your device from the address alone. It makes no request for it, and waiting links are kept only in memory: never in History, saved sessions, sync, logs or crash reports.

Content blockers still apply in each tab. Oriv’s favicon requests use their own cookieless transport. Private icons stay in the session’s in-memory favicon cache. Explicitly saved downloads can remain on disk. More isolated tabs can increase WebKit memory use because they keep separate website state.

## Links to other apps

A page can ask to open another app, such as a mail app or the app a sign-in belongs to. Oriv asks **Open in another app?**, names the site, and on Mac names the app. Nothing opens until you agree, and there is no setting to always allow a site. In a private tab, the question adds that the other app will know about the link.

- A page may ask after you click or tap, or once as it loads a page you opened, so a sign-in can return to its app. After that it can't ask again until you click.
- Tabs in the background, pages an agent opened, and frames you haven't clicked in never ask.
- Links that would open a file, run a script or connect to a server never leave the page. On Mac, neither do links that macOS would open with an app such as Terminal, Finder, Script Editor or Shortcuts.
- If an address leads straight to an app, the tab says so. **Try Again** asks once more.
- If no app can open the link, Oriv says so.

## Clean links

Copy Link, full-URL Copy in the address editor, and Share remove the original, conservative table of tracking keys below. Copy Original Link preserves the complete URL. Selection of ordinary text is unchanged. The same cleaned URL is carried by Handoff, Open on Device and outgoing continuity tab records. Local tab records keep their original URL. Cleaning needs no network request.

- Any `utm_*` key; `fbclid`, `gclid`, `dclid`, `msclkid`, `mc_eid`, `mc_cid`, `igshid`, `yclid`, `_hsenc`, `_hsmi`, `gbraid`, `wbraid`, `twclid`, `ttclid`, `li_fat_id`, `mkt_tok`, `vero_id`, `vero_conv`, `_gl`, `srsltid`, `igsh`, `oly_enc_id`, `oly_anon_id`, `irclickid`, `ysclid`, `_openstat`, `rb_clickid`, `s_cid`.
- `si` only on `youtu.be` and the explicitly listed YouTube hosts in `URLCleaner`. Generic `ref`, `source`, `id`, `si` and nested redirect values are retained elsewhere.

Names match case-insensitively after one percent decode; values are never decoded or changed. Remaining query bytes, ordering, duplicates, empty fields and fragments are preserved. URLs with credentials or known authentication/signature/payment keys and paths are left byte-for-byte unchanged, including `sig`, `signature`, `X-Amz-*`, `X-Goog-*`, tokens, OAuth code/state, SAML, expiry, checkout/login/oauth/callback paths and password-reset/magic-link paths. Unknown signing schemes cannot be inferred; Copy Original Link and the navigation-cleaning exception are the recovery paths.

Navigation cleaning applies to typed, pasted, external and eligible page-initiated loads. It can go directly to the single explicit HTTP(S) destination of known HTTPS wrappers at Google `/url`, Facebook `/l.php` and Instagram `l.instagram.com/`. The destination then receives the normal signed-link-aware cleanup. The wrapper's credentials, cookies and referrer headers do not accompany a replacement to another origin. Links such as `t.co` that require a network lookup follow their normal redirects. Copy and Share clean the link's own parameters and preserve wrapper destinations.

Page-initiated cleaning applies to main-frame GETs without a request body and excludes downloads, same-document changes, reloads and back/forward. Ordinary parameter cleaning skips exact same-host clicks. Known wrappers can unwrap from same-host pages such as Google search. Site exceptions apply to the source, wrapper and destination as applicable. Server redirects may already have contacted the original endpoint before WebKit reports them.

## Cookie banners

- **Reject** uses the bundled DuckDuckGo Autoconsent opt-out recipes. If no supported recipe succeeds, Oriv applies matching EasyList Cookie cosmetics in that document. Hidden banners leave consent undecided. Site Privacy can show that an opt-out recipe completed or that Oriv only hid a banner.
- **Hide** uses the EasyList Cookie network and cosmetic rules immediately. A bounded scroll fix releases recognized OneTrust and Cookiebot locks when their banners are hidden.
- **Off** leaves cookie banners and consent choices to the website.

Reject runs the bundled runtime in an isolated world in the main document and on recognized consent-service frame hosts. Oriv only asks Autoconsent to opt out and exposes a fixed set of reviewed page-world snippets for detection and rejection. Some consent actions are unsupported, including recipes that require other page-world code. Reject leaves cookie-list network rules inactive so CMP scripts can load and handle the user's opt-out. All three modes also apply in private tabs.

## Previews

Long-pressing a link on iPhone shows its title, domain and full cleaned URL in a native card. It creates no destination WebView or load. **Load Preview** explicitly creates a media-suspended tab using the source tab's existing data store and protections, with no history or continuity callbacks. This applies to regular and private tabs. Opening the link remains a separate action.

## HTTPS and GPC

Eligible public HTTP GET navigations use WebKit's `preferredHTTPSNavigationPolicy = .errorOnFailure`. If the secure connection fails, WebKit returns an error and never falls back to HTTP by itself. Oriv then shows its native **This site doesn't support a secure connection** page with **Continue to HTTP / Go Back**. Continuing records an exact-host HTTPS exception in this profile (memory-only in private). It never grants a server-trust challenge or bypasses a certificate failure.

Localhost, single-label intranet names, `.local`, loopback, link-local, RFC1918/ULA addresses, carrier-grade NAT and known captive-connectivity endpoints are exempt. Other captive portals can use the explicit per-site HTTPS switch. HTTPS upgrades do not promise encrypted subresources or anonymity.

Native GPC is enabled by default on macOS/iOS 27+, using `WKWebpagePreferences.globalPrivacyControlEnabled`. The OS supplies `Sec-GPC: 1` and `navigator.globalPrivacyControl`. On OS 26 the UI reports unavailable and no header/property shim is installed. It is a preference signal, not a guarantee that a website honors it.

## Location on Mac

A site gets your location only after you allow it. Oriv's question names the site that asked, and Oriv looks up nothing before you answer. **Remember for this site** keeps the answer; site information has **Ask**, **Allow** and **Block** for each site. Answers in private tabs are forgotten with the private session. The first time you allow a site, macOS asks separately whether Oriv may use your location.

A site embedded in a page is named together with that page, is asked about every time, and never uses the page's own answer. Blocking the page blocks the sites embedded in it. Positions come from macOS and go to the page that was allowed. Oriv doesn't store them, and stops looking when no page is waiting for one.

On iPhone, WebKit asks for each site itself.

## Hidden parts of pages

When you hide part of a page, Oriv saves the site's name and how to find that part again, such as the label the site's code gives it. If the part is hidden on one page only, it saves that page's address too. It doesn't save the part's text or a picture of it. This stays on your device and isn't synced. In a private tab it's kept in memory only and forgotten when private browsing ends. Showing the parts again, forgetting the site, or clearing site permissions removes it. The site isn't told that you're choosing something, but like any browser change, a site's own scripts can notice that a part isn't shown.

## Translation

Oriv translates pages with Apple's translator on your device. The page's text isn't sent to Oriv or to anyone else. To offer a translation, Oriv works out on your device which language the page in front of you is in, and doesn't save the answer. If a language isn't on your device yet, your device downloads it from Apple after asking you. Oriv keeps only the language you last chose to translate into.

## Summaries

When you choose Summarize Page, Oriv reads the text of the page that is open and Apple Intelligence writes the points on your device. The text isn't sent to Oriv or to anyone else. Oriv never summarizes a page until you ask. The summary isn't saved, and it goes when you close it or leave the page. This works the same way in private tabs.

## Ask about this page on Mac

The [assistant](assistant-panel.md) is off until you turn it on in Settings → Assistant. Opening it doesn’t read or send a page. When you send a question, click a suggestion or try again, Oriv uses the pages listed above the question. You can remove any of them. Private tabs and tabs in other profiles are never included.

**Apple Intelligence** answers on this Mac. Your conversation and page text stay on the Mac. **Claude** sends your question, earlier questions and answers, and each attached page’s title, address and readable text directly to Anthropic. **GPT** sends the same information directly to OpenAI. There’s no Oriv server in between. Oriv skips form fields, but page text and addresses can still contain private information. Answers can quote a page even after you remove it. Start a new conversation before switching services if you want to keep earlier questions and answers private.

Oriv keeps your API keys in this Mac’s Keychain without syncing them. Anthropic and OpenAI bill you and keep data under their own terms. [Anthropic generally requires 30 days of retention for Claude Opus 5.6](https://platform.claude.com/docs/en/manage-claude/api-and-data-retention#model-specific-data-retention-requirements), with exceptions for organizations eligible for zero data retention. Oriv asks OpenAI not to store responses. That doesn’t guarantee zero retention.

Oriv never saves conversations to disk. Starting a new conversation, closing the tab or quitting Oriv clears the conversation from memory. It doesn’t delete data a service has already received.

## Extensions on Mac

Oriv offers a short list of extensions in Settings → Extensions. They're made by others, and none runs until you add it. An extension can read and change the pages it works on, including what you type there and passwords filled there, and it can contact its own maker or other services. Oriv shows which pages each one works on, and the services its tested version contacts, before you add it. What an extension does with that is covered by its maker's privacy policy, not this one.

- **Per profile.** An extension runs only in the profile you add it to. It never runs in private tabs or private windows, and it isn't told about them.
- **The tested file only.** When you add one, Oriv downloads it from its maker's releases on GitHub, with no cookies and nothing about you or your profile. Oriv uses it only if its size and SHA-256 match the file that was tested, and checks that again each time it starts. GitHub sees your IP address, as with any download.
- **Nothing extra later.** An extension gets what its tested version asks for. Requests for more are refused, and so are messages to other apps on your Mac. If Oriv lists a new version that can see more, it stays off until you agree.
- **No interruptions.** An extension can open pages, or ask to open another app, only while you're using it.
- **What it saves.** An extension's settings stay in that profile on your Mac. Removing the extension, or deleting the profile, deletes them. macOS keeps a small note of the extension's name and version. Forgetting a site doesn't change an extension's settings. Clearing website data can remove files its own pages saved.

## AI agents on Mac

An AI agent you run on this Mac, such as Claude Code or Codex, can connect to Oriv and read web pages. It's off until you turn on **Settings → AI Agents → Let AI agents read pages you approve**. Oriv has no AI service or account of its own for this.

- **Where page text goes.** Text and pictures of the pages an agent reads go to that agent, and from there to the AI service it uses. With the command line, results go to the program that asked or to the terminal window and whatever runs in it. Oriv can't control what happens to them after that. Pages open with your sign-ins, so an agent reading a site sees what you'd see there.
- **You approve each site.** Oriv asks for every new site, names the agent and lets you choose 15 minutes, 1 hour or 4 hours. Oriv checks the bundled [command-line helper](command-line.md) and shows who signed the calling program when it can. Older connections, unsigned programs and script interpreters are marked unverified. Another program running as you can launch an agent or type into a terminal. Allow only requests you just made. If you say no or choose **Stop**, no agent can ask again for a minute, and longer after each further no.
- **One site means one site.** `github.com` covers `www.github.com`, but not `gist.github.com`, another port, or plain HTTP when you approved HTTPS. If a page sends the agent's tab to another site, Oriv stops before asking that site for anything.
- **Its own tab.** An agent opens pages in tabs of its own, marked with an eye. It can also ask to read the tab you're on. That covers only that tab, until you leave the site.
- **Reading only.** An agent can't click, type, run scripts, download, or change Oriv's settings. Opening an address can still have an effect on some sites, such as marking a message as read.
- **What it never gets.** Private tabs, cookies, saved passwords, and what's typed in a page's form fields. Menus and checkboxes are read with what's chosen. In pictures, Oriv covers text fields with something typed in them, password, card and code fields it recognizes, and parts of a page from other sites. A document you edit in a page, as in an online editor, is read like other text. A code or number written in the page's own text, as in an email, is text like any other.
- **Hidden text is skipped** where Oriv can tell, since pages can hide instructions meant for an agent. What a page says is marked as the page's words. An agent can still be misled by a page, and can carry what it read on one site to another you approved, so be careful which sites you approve.
- **Stopping.** Choose **Stop** on the tab or in Settings, or press **⌥⌘.** for every agent. Permission also ends when its time is up, when you turn agents off and when Oriv quits. MCP access ends when the agent disconnects. Commands share access within one calling process or terminal session. Shell scripts in that session can share access. Oriv checks for exit about every 15 seconds and ends access when the process is gone. Its tabs that you never looked at close then; others stay as ordinary tabs.
- **What's kept.** Pages an agent opened are in History like any other. The list of what agents did is kept only until Oriv quits.

Letting an agent sign in for you is a separate switch and a separate permission. See [Oriv Passwords](oriv-passwords.md#agent-access-stage-4). How reading works is in [AI agents](ai-agents.md).

## Scanning QR codes

When you scan a QR code to add a verification code, the camera is used only while the scanner is open, and nothing is recorded. Pictures you choose are read on your device, and Oriv doesn't keep a copy. The code is saved only after you review it, encrypted with your other passwords.

## Sharing a login

A login you share with someone nearby is shown as a QR code on your screen and read by their camera. It isn't sent over a network or stored in a file, and Oriv hides it after a minute.

## Printing and capturing pages

Pictures and PDFs of a page are made on your device, and nothing is saved until you choose where. Oriv captures only the page, never your screen or other apps. To get all of a page, Oriv scrolls through it behind a still picture, so the site can load what it normally loads as you scroll, and then puts the page back. A site’s own print layout passes through a temporary file that Oriv deletes straight away. On iPhone, Oriv keeps a temporary copy for the share sheet and deletes it when you finish.

## Earlier tabs

The first time a profile's tabs are saved on a new day, Oriv keeps the regular tabs the day before ended with: their titles, addresses and pinned state. It keeps the newest seven days that had tabs, one owner-only file for each, in the profile's own folder on the device. They aren't synced, and private tabs are never included.

Clearing history, for any period, deletes all of them. Forgetting a site removes that site's pages from every day, and removing one visit from History removes that address. A page that stops loading halfway loses only its unfinished visit.

## Damaged history

If a profile's history file is damaged, Oriv moves it aside in the same folder (`history-damaged-`, the date and time, `.sqlite`), starts an empty one and says so once. Tabs and bookmarks are kept. The newest two such copies stay on the device and are never synced. Clearing history, for any period, or forgetting a site deletes them.

Which visits had been erased can't be known after that. So with sync on, visits from before the damage don't come back to that profile on that device, and ones not sent yet aren't sent. Other devices keep their history.

A file that only can't be opened for now, because it's in use, the disk is full or there's no permission, is left as it is. Oriv goes on saving tabs and bookmarks, but not visits, and that profile doesn't sync until the file opens again.

## Maintained rules and licences

See [ad-blocking.md](ad-blocking.md) and the bundled `Resources/Privacy/manifest.json` for exact rule counts, bytes, upstream commits and source digests. Updates arrive only with Oriv releases; the app never subscribes or phones home. Settings → Privacy → Acknowledgements includes attribution and full licences for EasyList (CC BY-SA 3.0) and Autoconsent (MPL-2.0).

The original MIT converter `scripts/convert-privacy-lists.py` fetches immutable EasyList/EasyPrivacy generated commits and the EasyList Cookie template/source commit. Cookie includes are bounded to repository paths and resolved at that commit. Input SHA-256 digests authenticate offline caches as well as downloads. `--source-dir` permits an offline rebuild. Output order and raw-deflate encoding are deterministic. `scripts/test-privacy-converter.py` validates counts, headers, hashes, splitting and exception ordering.

The supported subset covers network URL patterns, resource types, first/third party, domain restrictions and ordinary CSS hiding. Unsupported options, procedural cosmetics, scriptlets, remote executable replacements and regex filters are dropped with counted categories in the manifest. ABP separator/end-of-URL matching is expanded because WebKit has no regex disjunction. Network exceptions follow blocking rules in every chunk; cross-list EasyList/EasyPrivacy exceptions share the merged network component. Scoped cosmetic exceptions affect their matching selectors. The converter uses domain or top-URL exclusions and omits the affected selector when WebKit cannot express the scope difference. Unsupported mixed domain scopes are dropped, with counts.

Committed `.orivrules` resources contain an attribution/licence header and base64 raw-deflate JSON. This keeps the repository and application much smaller than the expanded JSON, while avoiding a networked build or requiring Python at app runtime. Runtime decoding verifies the byte count and SHA-256 before using the existing SHA-named WebKit compilation cache. Each chunk stays below 140,000 rules including repeated exceptions, under WebKit's approximately 150,000 limit. No profile/private hostname is encoded into the immutable cache.

Ad and tracker blocking is off by default on the streaming and music services listed in `site-compatibility.json`, because some lock accounts or stop playback when they detect blocking; see [ad-blocking.md](ad-blocking.md#streaming-services). Balanced uses EasyPrivacy and EasyList plus light generic class/ID cosmetics. Strict adds broader site/generic cosmetics, the original first-party analytics supplement, and the AdGuard list of disguised (CNAME-cloaked) trackers. The CNAME rules match requests to known tracker hosts even when WebKit treats them as first-party, and leave direct navigation available. The per-site ad-blocking exception also disables the CNAME rules. Strict prepares these rules in the background and uses about 139 MiB of extra compiled storage per device. Oriv removes that cache on the next launch when no saved profile uses Strict. Oriv refreshes the MIT-licensed host list with app updates using `CNAME_PIN` and `CNAME_SHA256` in the converter. Cookie-banner controls operate independently of the ad blocker.

## Oriv Pulse (Mac)

macOS names every website process "Oriv Web Content", so a performance monitor can't say which site is using CPU or memory. While [Oriv Pulse](https://github.com/orivdev/pulse) is running on the same Mac, Oriv keeps one small file in its own sandbox container, `Library/Caches/Oriv Pulse/web-processes.json`. It lists each web content process ID and the host names of the regular tabs it shows, for example `github.com`. Pulse shows those names beside the process and keeps them in memory only.

- Private tabs are never listed. Neither are paths, queries, page titles or history.
- The file is written at most once a second, only while Pulse runs. It's deleted when Pulse quits, when Oriv quits, and at the next launch if Oriv stopped unexpectedly.
- macOS lets apps from the same developer read the file without asking. Other apps need your permission (or Full Disk Access), as for any app's container. Nothing is sent over the network.
- Each tab's process comes from WebKit's `_webProcessIdentifier`. If a WebKit update removes it, Oriv lists nothing and browsing is unaffected.

## Developer tools

**Allow Web Inspector** (Mac: Settings → General → Developer; iPhone: Settings → Developer) lets Safari's Develop menu inspect pages open in Oriv: on the same Mac, or on a Mac the iPhone is connected to. It's off in release builds.

- An attached inspector can see everything in a page: its content and scripts, network requests and responses, cookies (including HttpOnly ones) and stored website data. It can also run scripts in the page.
- Private tabs are never inspectable, whatever the setting.
- The setting applies to every profile on the device, is stored only on that device and is never synced. Turning it off applies to open pages at once.
- On iPhone, Safari can attach only with Web Inspector turned on in iOS Settings → Apps → Safari → Advanced and the iPhone unlocked and connected to a Mac it trusts. On Mac, Safari attaches as the signed-in user.
- Oriv adds no scripts to pages for this and sends nothing anywhere; the inspector is Safari's own.

While the setting is on, the Mac shows a **Develop** menu. Its tools act on the selected tab only, last until the tab closes, and are never saved or synced:

- **Show Web Inspector**, **Show JavaScript Console**, **Start Element Selection** and the page's **Inspect Element** item open WebKit's Web Inspector inside Oriv, in its own window. It can see and change the same things as Safari's, and stays on this Mac. It's never available for private tabs, closes when you turn the setting off or close the tab, and isn't in the iPhone app. It uses WebKit interfaces Apple doesn't publish, so a macOS update can remove it; Oriv then hides these items, and Safari's Develop menu still works.

- **Show Page Source** reads the page's current markup in Oriv's own isolated script world, so the page can't detect it. The source stays in memory while the viewer is open. On iPhone it's **View Page Source** in the page menu.
- **Empty Caches** removes the profile's cached website files and keeps cookies and other website data.
- **Disable JavaScript** stops the page's own scripts. Oriv's protections keep running in their isolated worlds.
- **User Agent** makes the tab identify itself as another browser, to sites and to the page's scripts. That also changes how Oriv appears to trackers, so it's per tab and resets when the tab closes.

**Request Desktop Website** on iPhone is always in the page menu. It asks sites for their desktop layout for that tab until you turn it off or close the tab.

## Forget This Site

Use Browser Actions or a Library history row on Mac, or the page menu on iPhone. The confirmation names the registrable domain using the bundled Mozilla Public Suffix List. Oriv removes WebKit website data and cookies, history, history-derived suggestions and frequent tiles, and site icon and tab snapshot caches in the current profile. Open tabs keep their identity and restart with a fresh browsing context. Bookmarks are preserved. The command is unavailable in private page menus.

Continuity shares a site history deletion marker through its existing encrypted records. It removes matching visits through the time of the request on updated devices, including visits that arrive from an offline device later. Website data is cleared on the device where you use the command.

Privacy protections do not provide complete ad removal, extension/scriptlet compatibility, IP masking or a block count. Lists can break sign-in, media and layouts; the site panel provides the recovery path without reloading a form automatically. New privacy preferences/exceptions remain local per profile; they are deliberately not added to the continuity preference schema in this batch.

### Site icons and address suggestions

Address queries stay on this device. The editor uses the current profile's local
bookmarks, visit frequency and visit time, plus open tabs. No remote suggestion
service or opt-in setting has been added. The Search row uses the profile's search
engine only after submission. Private queries see only private open tabs: neither
regular history/bookmarks nor any private visit history is exposed. Private
browsing never records visits or visit counts.

Site icons come from icon/apple-touch-icon links in an already loaded page, with
that site's `/favicon.ico` as a fallback. Icon requests bypass WebKit's content blockers, so
Oriv fetches icons directly only from the page's own site (registrable domain). Many sites keep
theirs on another domain, such as a CDN. For those, WebKit first loads the icon as an image in the
page, without a referrer and with the content blockers applied; only if that works does Oriv fetch it. The address must
be public HTTPS: local-network names, IP addresses and `localhost` are skipped. Redirects stay
within those sites. Private tabs use only icons from the page's own site. Looking up a saved-page icon never loads
that page or wakes a sleeping tab. There is no third-party favicon service. Icon
requests use the page’s WebKit User-Agent and an ephemeral URLSession with
cookies, credential storage and HTTP caching disabled. Icon URLs with embedded
credentials are rejected, authentication challenges are cancelled (with default
TLS certificate validation), and requests omit the page referrer. Requests and response
sizes are bounded. ImageIO decoding/downsampling happens off the main actor;
WebKit rasterizes SVG when ImageIO cannot decode it and the document permits it.

Each regular profile has a separate `Favicons` cache: SHA-256 origin filenames,
64 px PNGs, at most 256 files / 4 MiB. A section of a site with an icon of its own, such as
Google Sheets, has its own file, named by a hash of the origin and the first part of the path.
Each file carries a hash of the page's icon links. A saved icon is checked against those links when
the site is next opened, fetched again if they changed or after seven days, and dropped after 90 days without use. The session's memory
cache holds at most 128 decoded icons, with duplicate requests coalesced and at
most 16 loads in flight. Private icons use a separate memory namespace, never
read or write the disk cache, and are dropped when the last private tab closes or
the session shuts down. The Clear Browsing Data cache/site-data choices also clear the icon cache.
