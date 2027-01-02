# Built-in ad blocking

Oriv uses public WebKit content rules in both normal and private tabs. The shield beside the address field opens the controls; Settings also exposes the global mode and saved regular-site exceptions.

| Mode | Behavior |
| --- | --- |
| Off | Removes Oriv's content rules. |
| Balanced (default) | Uses the supported network subset of EasyList and EasyPrivacy. Adds light generic class/ID cosmetics. |
| Strict | Adds broader EasyList cosmetics, the original first-party analytics supplement, and the AdGuard list of disguised (CNAME-cloaked) trackers. The compiled CNAME lists use about 139 MiB of extra storage per device. |

The mode applies per profile, including that profile's private tabs. “Block on this site” applies to the exact hostname, across schemes and ports; it does not implicitly exempt sibling domains or subdomains. Regular exceptions are saved locally. Private exceptions are separate, stay in memory and are erased when the last private tab closes. No private hostname is written into a compiled rule list or saved preferences.

Changing a setting updates existing WebKit controllers and subsequent loads. Use **Reload page** to remove already loaded ads or restore hidden elements. Tabs are not automatically reloaded, preserving unsaved form contents. The interface does not invent a blocked-request count: the public rule-list API does not supply one.

## Streaming services

Some streaming and music services act against accounts that block their ads. JioHotstar's web player reports blocked ads and missing playback pings (`bifrost-api.hotstar.com`, which EasyPrivacy blocks), and it can lock the account for about 24 hours as "unusual activity". Others stop playback or forbid blocking in their terms. Blocking also removes little tracking there, because you're signed in.

Oriv therefore leaves ad and tracker blocking off on the sites in the bundled `Resources/Privacy/site-compatibility.json`, such as JioHotstar, Netflix, Prime Video, Disney+, SonyLIV, ZEE5 and Spotify. Each entry covers the domain and its subdomains. Site Privacy says why blocking is off there.

- Turning on **Block ads and trackers on this site** saves an override for that exact host. **Reset Site Protections** returns it to the default.
- Settings → **Allow ads on streaming services** turns the whole list off for the profile.
- Overrides in private tabs stay in memory and end with the private session.
- The other protections (link cleaning, HTTPS, cookie banners, GPC) stay on. YouTube keeps its own controls and isn't on the list.
- The list is original Oriv data (MIT) and changes only with app updates.

If a service has already locked the account, allowing its ads doesn't lift the lock. It usually ends on its own after the stated period. Contact the service through its own app or website rather than a link in a text message.

## Implementation

`AdBlocker` is in the shared BrowserEngine package and compiles for macOS and iOS. `BrowserTab` waits for core rules before allowing a main-frame navigation. A core compilation failure stops that load and shows a recoverable error. The user can explicitly choose Off. Compiled rules are cached under a digest of their contents, so an update compiles only the lists it changes.

With Balanced or Strict, a page waits only for the lists that mode and the cookie setting use, and those are prepared together. Balanced also waits for Strict's small supplement, without using it, so that everything Strict blocks from loading, apart from the disguised trackers, is ready when the mode changes. With Off, a page that needs the cookie rules waits for all of them. Each list reaches open pages as soon as it's ready. The lists of the other mode, and the cookie-banner hiding rules when banners are answered instead, follow one at a time in the background. If the mode changes before its lists are ready, the next page waits for them. Open pages, and windows they open, keep the earlier mode's lists until then. So right after an install or a list update, windows opened in the seconds after changing Balanced to Strict can still show ad spaces that only Strict's larger list hides, until that list is ready. Choosing Off, or adding or removing a site's exception, changes open pages at once.

When a profile or a private window uses Strict, Oriv prepares the CNAME rules in the background after the core rules. They attach to open Strict tabs when ready and apply to subsequent requests. Changing to Balanced or Off detaches them immediately. Oriv removes the compiled CNAME cache on the next launch when no saved profile uses Strict. Balanced and Off never look up or compile these lists. A CNAME compilation failure appears only in Strict, with core protection still active.

Each tab owns its user-content controller, including WebKit-created popups. The original popup request, website data store, opener semantics and supplied user scripts are preserved. Filters update on redirects before the destination's subresources load. Private tabs retain the ephemeral website data store and remain excluded from history/session persistence.

The maintained EasyList/EasyPrivacy/Cookie adaptations, version and conversion counts are bundled under `Packages/BrowserKit/Sources/BrowserEngine/Resources/Privacy/`, separately licensed CC BY-SA 3.0. The original first-party Strict supplement remains in `AdBlockingRules`. An original reproducible converter and compact, digest-checked resources keep unsupported syntax observable without a runtime updater. [Privacy controls](privacy.md) describes the conversion subset, licence route, cookie layer, navigation cleaning, HTTPS and GPC. Updates ship only with app releases.

The maintained network subset excludes top-level document blocking. The MIT-licensed CNAME rules match HTTP(S) subresources by destination host, including first-party requests. Media, style and font filters follow supported upstream resource options. The original Strict supplement excludes media, styles and fonts. They can still block a script that a player needs; use the per-site switch when a page breaks.

## YouTube

On Mac, **Block YouTube Ads** is on by default and can be switched off for the profile or current YouTube hostname. The ad blocker's **Off** mode and the site's general ad-block exception also disable it. Reload after switching it off if YouTube shows an ad-block warning or playback fails. **Skip ads that still start** is a separate, default-off option that clicks YouTube's skip button when it is available.

Oriv's original MIT script runs at document start on the desktop, mobile, Music and privacy-enhanced YouTube hosts, including eligible frames in those tabs. Ordinary websites receive no YouTube script, including pages that embed a YouTube player. The script removes known ad fields from inline data and from JSON/text reads of selected first-party player and feed responses. It also hides known masthead, search, feed and Shorts ad elements. It leaves outbound requests, response streams and media transport intact. New player formats, integrity checks and ad-block enforcement can still cause ads or playback issues. Ads stitched server-side into the video stream cannot be removed. Updates ship with Oriv.

Oriv for iPhone doesn't change YouTube's ads. It installs no YouTube script and shows no YouTube switches.

## Verification

`AdBlockingTests` uses local resources with deterministic compiled rules to verify actual request blocking in normal/private tabs, first-load behavior, all three modes, reloads, exceptions, redirect scoping, popup isolation, private-session cleanup and failure recovery. A separate test compiles the shipping rules and checks Strict cosmetic filtering. Network test domains are not added to the shipping list.

Apple references: [WKContentRuleList](https://developer.apple.com/documentation/webkit/wkcontentrulelist), [WKContentRuleListStore](https://developer.apple.com/documentation/webkit/wkcontentruleliststore), and [content-blocker rule syntax](https://developer.apple.com/documentation/safariservices/creating-a-content-blocker).

On Mac, the shield in the content header opens Site Privacy alongside the page sharing controls. The same panel is available from the browser actions menu. The address capsule retains a 230-point minimum at the 760-point window minimum; active downloads remain available in browser actions when the expanded sidebar leaves insufficient header space.
