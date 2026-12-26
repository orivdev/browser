# Oriv browser design system

Oriv is a privacy-first native browser for Mac and iPhone. The active interface covers browsing, tabs, bookmarks, history, downloads, profiles and browser settings. Workspace, tasks, trackers, AI and source monitoring are outside the current product scope.

## Appearance and typography

The shared palette and tokens live in `Apps/Shared/Theme.swift` and are compiled into both apps. **System** is the default and uses the Graphite palette. Light and Dark set Graphite explicitly. Black keeps its dark canvas. The choice belongs to the current profile. When the user turns on Sync on their devices, appearance syncs for that same profile across Mac and iPhone. The continuity allowlist includes `appearance`, keyed as `preference.<profile UUID>.appearance`; different profiles retain independent choices. With Sync off, the choice stays local. Website logins, cookies and passwords remain on the device inside the profile and are never synced. See [Appearance](appearance.md) for the exact palette and website-color behavior.

Use semantic theme roles for colors. Main text belongs in address fields and secondary text is used for hints and supporting text. Increase Contrast strengthens secondary text and boundaries. Native controls inherit the platform accent. Shared list selection includes a checkmark or a 3 pt leading marker whose system-accent hue is preserved when lightness needs adjustment for contrast (Mac v3 sidebar rows and address suggestions use full-row tinted pills instead; see [the Mac design v3 spec](design/spec-mac-v3.md)). Purple glasses and explicit labels identify private browsing independently of the connection-security icon.

Use system text styles for iPhone controls and content so Dynamic Type can reflow. Toolbar glyphs retain compact, labeled targets while text grows. At accessibility text sizes the appearance picker becomes one column and hides decorative previews. Mac controls use native text fields, menu commands and familiar keyboard shortcuts. Use system sans-serif throughout. The Mac profile switcher uses 13 pt semibold and sheet titles use 15 pt semibold. Sidebar section headings use 11 pt semibold secondary ink, and counts use 11 pt regular. The active sidebar row uses 13 pt semibold.

## Shared metrics and content

Use the shared tokens in `Theme.swift` for new UI. Document local platform geometry with `// oriv:raw-metric <reason>`.

| Family | Values and mapping |
| --- | --- |
| `OrivSpacing` | `xxs` 2, `xs` 4, `small` 8, `medium` 12, `large` 16, `larger` 20, `xl` 24, `xxl` 32 pt |
| `OrivRadius` | `badge` 6, `control` 8, `tile` 10, `panel` 12, `card` 14, `thumbnail` 18 pt, and `capsule` |
| `OrivType` on Mac | `windowTitle` 17 semibold, `title` 15 semibold, `headline` 13 semibold, `body` 13, `bodyEmphasized` 13 medium, `detail` 12, `caption` 11, `sectionLabel` 11 semibold, `badge` 10 medium |
| `OrivType` on iPhone | System Dynamic Type styles from title 3 through caption 2 |
| Layout and targets | `OrivLayout` supplies row, control and content dimensions. Give a Mac control at least 28 × 28 pt to press (`OrivTarget.macMinimum`) and an iPhone control 44 × 44 pt (`touch`). `macCompact` is the 24 pt of room a small Mac control takes in a row or bar. `.orivButton(.quiet)` makes the button itself 28 pt and lays it out by what it draws, so the row doesn’t grow. A larger `contentShape` alone does nothing on a Mac: SwiftUI only presses a button inside its own frame |
| Icons and motion | `OrivIcon` sizes SF Symbols. `OrivMotion` (from OrivKit, shared with Oriv Pulse) supplies quick and standard fades, and a navigation spring. With Reduce Motion, movement becomes one 0.12 s cross-fade, `OrivMotion.fade` in `Theme.swift` |
| Elevation | `OrivElevation` supplies flat, overlay and drawer recipes |

Use `textTertiary` on `canvas`, `surface`, or `surfaceRaised`. Use `danger` for
errors, recording and destructive buttons, `success` for confirmations, and
`private` on `privateWash` for private status. `onAccent(for:)` calculates ink
for an app-owned accent fill.

`PageRowContent` shares the site favicon (with local monogram fallback), title, disambiguated address and optional “Already open” badge or selection checkmark. Mac keeps compact inline rows (title only in its tab sidebar); iPhone stacks the address and moves the accessory underneath at accessibility text sizes. Titles may use two lines at accessibility sizes; addresses always use one line with middle truncation so host, port and path tokens never split across lines. Pass each visible list’s `URLDisplay.Context`. Full URLs remain available as accessibility custom content named “Address”; Mac callers keep hover help. Buttons, List/Form selection, close targets, swipe actions and context menus belong to the platform container. Keep the existing 24 pt Mac and 44 pt iPhone minimum control targets.

An empty list or pane shows one of these, never a blank space or a bare spinner:

- **Empty:** `BrowserEmptyState` with one sentence that ends in a period, and an optional action. No decorative icon, heading or second paragraph.
- **No results:** `BrowserEmptyState(noResultsFor:)`, which always says **No results for “atlas”.**
- **Loading:** `BrowserEmptyState(loading:)`, a spinner with what is loading.
- **Couldn’t load:** `PageErrorState`, with the attempted host, a diagnostic and **Try Again**.
- **First run:** `BrowserOnboardingState`, only for a brand-new empty Passwords vault, where the person has two ways to begin.

An error inside a form or sheet is an `OrivErrorLabel`: at the top of a scrolling iPhone form, and right above the actions of a Mac sheet. `OrivSheet` places it for you.

The four `OrivMaterial` roles are `navigation` for the Mac sidebar, `control` for
interactive system glass, `overlay` for a solid floating surface with a border and
shadow, and `sheet` for native presentation. Page content and libraries use solid
or native grouped surfaces.

Liquid Glass belongs to the navigation layer, the Mac sidebar, iPhone bars and floating controls. Use system foreground styles where controls sit on glass. On iPhone, keep start pages and libraries on solid or native grouped surfaces; on Mac, design v3 extends the tinted window backdrop and Liquid Glass controls onto the start page (with solid fallbacks for Black, Reduce Transparency and Increase Contrast) while keeping libraries and Settings on solid or native grouped surfaces — see [the Mac design v3 spec](design/spec-mac-v3.md). The appearance modifier disables SwiftUI transaction animations under Reduce Motion. Glass controls use solid accessibility backings under Reduce Transparency or Increase Contrast. Native sheets and menus inherit the system material preferences. Site monograms use BrowserCore’s small `SiteMonogram` suffix hint, never for security, storage or sync decisions.

## Navigation

Mac: a floating Liquid Glass sidebar, an inset rounded page card, and a floating glass toolbar with grouped capsules and one shared `AddressField` instance whose overlay moves between the start-page search slot and the toolbar address capsule (see [the Mac design v3 spec](design/spec-mac-v3.md)). Suggestions are available from any page. The sidebar footer opens Bookmarks, History, Downloads, Other devices and Settings.

**Notices over the page** (`Apps/macOS/Views/PageNotices.swift`). The hovered link's address is a solid capsule 8 pt from the bottom leading corner of its pane, at most two thirds of the pane or 560 pt wide; the host uses primary ink, the rest secondary, and only the end is cut. It appears after 120 ms, changes at once between links, leaves after 180 ms and swaps corners when the pointer is in its own. The full-screen notice is always the solid black-mode capsule, because it sits on video and games. An address that can't open is explained in a popover-glass row under the address field, never in an alert. The first two ignore clicks and are hidden from VoiceOver, which reads links itself and hears the full-screen notice as an announcement. Capture all three with `ORIV_GLASS_SCENE=page-notices`.

The Mac header’s **Browser Actions** ellipsis opens a native SwiftUI pull-down `Menu`. In Mac v3 it sits inside the trailing glass pill group at 28 × 28 pt (see [the Mac design v3 spec](design/spec-mac-v3.md)); the menu inherits system material, selection, dismissal, keyboard navigation and accessibility. Group Bookmark (with its current state), Copy Link / Copy Original Link and Find first, followed by a zoom section (Zoom In, Zoom Out, Actual Size with the current percentage; a palette hid the reset label in practice), tab actions (including active downloads), and Sync / reading / privacy / Password AutoFill Help. Keep page-dependent and private-tab disabled states. Password help opens a popover from its menu action. Do not reintroduce a full-window tap-catcher or a custom menu panel. The native menu inherits the platform’s accessibility material preferences. Off-screen captures verify toolbar layout only; a menu tracking window must not be opened under the background-only policy.

On iPhone, the bottom browser controls contain Back, Forward when available,
the address capsule, and Show All Tabs. The capsule keeps Page Menu and Reload
alongside the address in regular and private browsing. Page Menu groups link
actions, page tools, site actions, Library and Settings. Library is also in Tab
actions in the grid. It links to Bookmarks, History, Other devices, Earlier tabs,
Downloads and Passwords, and both menus say when files are coming in. The capsule
marks only a page that isn't secure and a page using the camera or microphone.

The iPhone tab grid uses a native **Tabs / Private** segmented control and a
separate profile chip. The chip shows the active profile name and icon in
its profile tint. At accessibility text sizes it moves into the top toolbar. Its
menu switches profiles and ends with **Manage Profiles…**.
New Tab follows the selected segment. Done returns to a tab in that mode or
opens a blank tab when the mode is empty. The grid retains swipe-to-close and
the browser address capsule retains swipe-up to open the grid. Each title has the
site's cached icon, with the monogram as fallback. A selected private tab has the
private border. Close buttons are solid, since glass over a light page hid the glyph in Dark.

The resting address shows the host, or **Search** on a blank tab. The editor
exposes the full URL with native selection and a clear button. Until something is
typed, the start page's sites stay under it, except over a private page. Its keyboard
layout guide anchors the editor and sets the available height for suggestions.
Suggestions grow upward from the field as a solid panel. The highest-ranked
result is closest to the field. VoiceOver traversal follows rank within each
group, and Up Arrow selects from nearest to farthest. Results scroll when they
reach the top safe area. Private tabs keep a glasses cue and a private-wash
top band.

Site Privacy shows the exact origin, connection state, protections and
permissions. A change offers Reload Page. Reset This Site restores default
protections and permissions after confirmation. Forget This Site separately
removes browsing data. Appearance uses a border and checkmark to indicate the
selected choice, with one column at accessibility text sizes.

## Shared behavior

- Local address suggestions use the active profile only. Regular tabs can suggest regular tabs, bookmarks and history; private tabs suggest only open private tabs. Results deduplicate by URL and prefer an already open tab. Nothing is sent to a search provider until submission.
- A saved link reuses an empty regular tab. Otherwise it opens a new regular tab, preserving a loaded page or private tab. An explicit Open in new tab always adds a tab.
- Both apps confirm closing a page after trusted form input. This is an edited-field signal, not a promise that the website's data is unsaved or saved.
- Removing a bookmark offers one-level Undo, restoring its metadata and position without creating duplicates. Offer Undo only where the item can really be put back. Otherwise the removal is immediate and says so, or asks first when making the item again takes work.
- On iPhone, a long swipe removes something at once only when Undo follows, as for a bookmark. Otherwise the swipe shows a button, and the button asks first unless the item is only one page of History.
- Anything on iPhone that deletes more than one row asks in a `confirmationDialog` with a visible title, a message that names what goes, and a button that names the action. Alerts are for failures and for typing a name.
- A row on iPhone that opens or switches something keeps its other buttons `.borderless`. List runs a plain button from a tap anywhere in its row.
- Every iPhone sheet has **Done** at the top right of every screen in it (`MobileSheetDone`), which closes the whole sheet. An editor has Cancel and **Save** instead.
- A Mac Library row is removed with a quiet `xmark` and a tooltip that names the action. Keep the trash symbol for menus, swipes and anything that deletes a file, password or profile.
- On iPhone, `MobileListSearch` puts search above a list. At accessibility text sizes the field stays open, because iOS empties a field that can hide.
- An Undo offer acts only on the removal it was made for, and shows on the screen where the person is.
- A question about a list, such as Clear Finished, acts only on what was in the list when it opened.
- An Undo banner stays for 6 seconds. A short confirmation stays for 2, or for 4 with an action. The time stops while the pointer or VoiceOver is on it, a new one replaces the old one, and closing it or leaving the screen ends it.
- On Mac, Esc from the page closes what floats over it one at a time: Hide Part, Find, Translate, then Summary. A small window closes only when nothing is left. ⌘F goes to the search field of any window or sheet that has one.
- **Done** on a Mac sheet (`OrivSheetDone`) answers to Esc and Return. Return is left alone while a field, a list or selected text has the keyboard. It is primary only when the sheet ends a task, such as an import.
- Changing a protection in Site Privacy shows one quiet row with **Reload Page**, never an alert. The tab remembers what its page was loaded with, so the row is there again when Site Privacy reopens, and goes when the change is undone or another page loads. On iPhone it is docked at the bottom, because the list is longer than the screen.
- A profile's look applies as it's chosen on Mac, like Settings → Appearance. Its name and icon wait for **Save Changes**, and leaving with an unsaved one asks first.
- Download feedback reports actual activity, bytes, completion or failure. Mobile downloads are temporary until saved or shared; their list is not restored across launches.
- Success messages do not use error titles.

## Native behavior and acceptance

Preserve existing WebKit instances during address editing and sheet navigation. Native scrolling, focus, sheets, menus, system permission prompts and selection behavior take precedence over decoration. Keep large content readable, avoid nested global navigation, and use explicit scope language for profile data and privacy controls.

Release acceptance still includes real-device reachability, VoiceOver and Full Keyboard Access, Increase Contrast and Reduce Transparency, landscape/narrow layouts, localization and media/camera permission flows. Local build and simulator evidence does not establish complete accessibility, HIG or web-standards conformance. Current evidence is recorded in [the UX implementation report](ux-implementation.md).

## Site identities and address results

`SiteIdentity` uses the profile/session icon environment. Keep the monogram as a
fallback and the separate glasses/text cue for private browsing. The Mac sidebar draws site artwork at 19 pt in rows, 20 pt in pinned tiles and 22 pt in the rail.
Uncached regular sites use a local monogram. Private tabs use a glasses glyph
when a favicon is unavailable. The rail places one glasses badge inside a
private tab’s cached favicon. The decode actor measures alpha coverage,
edge opacity, average and peak luminance, and chroma from a 32 × 32 sRGB sample.
Full-bleed artwork gets a hairline only when its edge blends into the backing.
Transparent monochrome marks use the row's primary ink. Coloured glyphs remain
bare when they meet 3:1 against the panel or active pill and otherwise get a
light or dark hue-matched cushion. The decoded icon stores its analysis and a
bounded cache of treatments keyed by resolved backing. Rows, pins, the rail and
search all use the same policy. Other lists and iPhone retain their existing
icon presentation.

Address results use shared `AddressSuggestionRow` content and native field
editors. Group up to seven local matches under Switch to Tab, Bookmarks and
History, followed by one explicit Search row. Highlight query text in title and
address. iPhone places suggestions on solid overlays with the leading selection
marker; Mac design v3 places suggestions in a floating Liquid Glass popover
(falling back to a solid surface under Reduce Transparency, Increase Contrast or
Black) with a tinted full-row selection pill — see
[the Mac design v3 spec](design/spec-mac-v3.md).
The group heading says “Switch to Tab” and the row badge says “Already open.”
The ⌘T command bar instead names the group “Open tabs” and puts what Return does on
the right rail as a quiet pill: “+ New tab” on an address to open, “→ Switch” on an
open tab, beside shortcuts and the search engine. The footer verb repeats it (“Open in
new tab”, “Switch to tab”). One-line rows are 34 pt and two-line rows 40 pt; titles mark
the query semibold and addresses mark only the first match, medium.
Inline completion selects only the host suffix; accepting it is distinct from
choosing a result. Local ranking uses prefix strength, bookmarks, visit frequency
and recency; an actor maintains normalized prefix and trigram indexes off-main.

## Mac sidebar and rail

> For Mac v3 tokens, floating window-frame geometry, glass toolbar capsules, and
> start-page layout details, see [the Mac design v3 spec](design/spec-mac-v3.md).
> Mac v3 tokens live beside the shared tokens below so iPhone remains unchanged.

The Mac sidebar is a single floating Liquid Glass panel set 8 pt in from the window
edges with 14 pt continuous corners, paired with an inset rounded page card (12 pt
corners, hairline rim, soft shadow) across an 8 pt gap on a tinted window backdrop.
The expanded panel defaults to 256 pt.
Drag its trailing edge between 220 and 360 pt or double-click the edge to
return to 256 pt. Each open browser window keeps its width across profile
switches. New windows use the last saved width on this Mac. The 72 pt icon rail
retains an independent width. ⌥⌘S toggles the rail. At narrow window sizes
explicit expansion overlays the page.

The sidebar and rail share one floating `MacSidebarGlass` surface (with solid
fallbacks for Black, Reduce Transparency and Increase Contrast). The toolbar
floats inside the top of the page card over `.scrollEdgeEffectStyle(.soft, for: .top)`
using grouped `GlassEffectContainer` capsules and a centered glass address capsule
(solid fallbacks under Black, Reduce Transparency or Increase Contrast). Each profile's
**Look** sets Glass or Flat, one of 15 colors (Graphite, Profile color, twelve presets
or a custom color), an optional second color for the window, and see-through. Black
keeps its near-black backing while retaining the saved look. Standalone private
windows use full-window Amethyst Dusk chrome. The look's glass level
applies a contrast guard below the selected backing. White
or black tonal fills above the backing let its tint show through hover and
search. Reduce Transparency and Increase Contrast use an opaque
backing and solid control fills. Increase Contrast strengthens outlines.
[Sidebar backing tokens](appearance.md#mac-profile-look)

The profile picker shows the current profile’s icon and color in both
layouts. Expanded mode also shows the profile name (without a redundant tab count)
and a row of profile tiles above the footer for direct switching. Emoji
(13.5 pt) show in their own colors and symbols (12 pt) in the profile's color.
The current profile sits on a 24 pt rounded square with a light fill and hairline
rim; the others rest at 68% opacity and brighten on hover. Each tile has a 26 × 28 pt
target. The gap between tiles is `floor((W − N·26) / (N + 1))`, kept between 4 and
20 pt, so a few profiles form a spaced, centred group and more share the width;
when they don't fit at 4 pt the row scrolls with the current profile centred. The icon picker offers 30 emoji first, then Oriv's symbols, and a new
profile starts with the first emoji no other profile uses. Keyboard focus
receives a visible outline. Expanded rows are 34 pt high at standard text sizes
in v3 (see [the Mac design v3 spec](design/spec-mac-v3.md)) and show audio or
close accessories only when needed so quiet rows use the full title width. The
close glyph appears on hover and selection.
Clicking a speaker toggles mute. The context menu retains the separate media
pause action. VoiceOver announces the title, host, and applicable selected,
pinned, private, loading and audio states. Its row actions include Close and
Mute or Unmute. Keyboard users can use ⌘W and ⌃⌘M.

Pinned tabs use compact favicon tiles in a 4-column glass grid. The rail uses
42 × 36 pt icon targets and context menus. New Tab sits directly below the last
tab row. The footer has a hairline and five icon buttons. Downloads shows a dot
while a download is active.

| Mac sidebar v3 token (see [spec](design/spec-mac-v3.md#33-sidebar-rail-and-traffic-lights-orivmacv3sidebarlayout)) | Points |
| --- | ---: |
| Floating toolbar overlay and sidebar titlebar height | 60 and 40 |
| Outer window inset, sidebar-card gap and inner horizontal inset | 8 |
| Expanded toggle and profile picker height | 28 and 34 |
| Profile avatar badge frame and corner radius | 22 and 7 |
| Search height, corner radius and horizontal padding | 30, 9 and 9 |
| Section height | 22 |
| Standard row height, corner radius and between-row gap | 34, 10 and 2 |
| Close and audio visual / hit target (inside a 34 pt row) | 20 / 24 × 24 |
| Pin tile height, gap and corner radius (4 equal columns) | 40, 6 and 10 |
| Pin favicon size | 18 |
| Expanded footer height and button size | 40 and 32 × 32 |
| Rail footer button target | 42 × 36 |

Search uses one active-profile finder for both widths and ⇧⌘A. It begins in the
selected tab’s privacy scope. Mixed sessions show a **Tabs / Private** control.
The finder matches normalized titles and hosts in memory and revalidates the
tab ID, profile, privacy scope and query when opening a result. The expanded
sidebar shows matching rows, and the rail opens a title-bearing panel. Escape
clears search and returns focus. Arrows, Home, End, Page Up and Page Down
highlight tabs. Return, Space or a click opens a tab. Down Arrow from the
sidebar toggle enters the tab list.

The expanded sidebar lays out four to six icon-only pinned tiles per row,
starting at the same inset as tab rows. The last row keeps the same tile size
and gap. Each tile uses the cached site favicon with a local monogram fallback.
Private pins show purple glasses, including a corner badge when a favicon is
available. Hover reveals a Close action in the trailing top corner and a
full-title tooltip. VoiceOver reads the title, pinned state and position.
Search results present pins as titled rows.

The active tab uses the Chromatic Glass pill in rows, pinned tiles, the rail
and tab search. It layers a light hue wash, soft rim and small pin glow over
the sidebar or search backing. Light uses deep matching ink, Dark uses bright
ink and Black uses a restrained slate pill. Hover uses a neutral fill. Solid,
Reduce Transparency and Increase Contrast use an opaque active pill. Increase
Contrast gives the pill a 2 pt boundary.

The active tab keeps its pill when arrow navigation moves the keyboard highlight.
The collection draws a separate, opaque 2 pt ring inset from the highlighted
row or tile edge. Rail search uses the same focus ink. The contrast gate checks
active text at 4.5:1 and the focus ring and favicon cushion at 3:1 across the
glass levels and accessibility fallbacks. Tile order, insertion markers, the
Close corner and the subtle leading tint follow the layout direction.

Pin/unpin commands use the existing `TabRecord.isPinned` model and version-3
session snapshot. Mac private pins live in memory for the lifetime of their
tabs. Dragging onto Pinned pins a tab, and dropping onto its Tabs or Private
section unpins it. Rows and tiles reflow around an outlined insertion gap
before the model changes. The native drag image settles into the committed
slot or returns to its source on Escape. Edge scrolling continues while the
pointer is held near the top or bottom, and a drag can spring-open the rail.
Drags are scoped to the controller and privacy group. Move Up, Move Down,
Unpin Tab and Close Tab are available from the context menu. Bulk close
preserves pins and the other privacy group. Pins keep their existing
idle-discard exclusion.

Optional continuity already allows `TabRecord.isPinned` in regular-tab metadata,
with profile/device ownership and pinned-first ordering. Pins therefore use that
existing path; no new payload, preference or allowlist is added. Receiving remote
tabs does not replace local tabs. Private tabs never enter session persistence
or continuity. The search query and rail focus remain local transient state.

Rows reuse `SiteIdentity`/`SiteIconStore`'s bounded shared cache. The native collection view virtualizes normal, pinned and private rows keyed
by stable tab IDs. Audio
indication is event-driven for HTML audio/video, including child frames; there
are no per-row timers or playback polling loops. Web Audio-only pages require a
separate future public-API strategy; pause/block still applies through WebKit.

At narrow expanded widths, Share remains available in Browser Actions and New Tab
remains in the sidebar. The address capsule keeps a 230 pt minimum and centers
on the page viewport. Active downloads also have a sidebar badge.

In Mac v3, the centered glass address capsule is 520 × 34 pt at rest (expanding
to 576 × 36 pt with an accent focus halo while editing, 230 pt minimum) with
24 pt inline targets, semantic `ConnectionCue` colors for `"Not secure"` and
recording, and an integrated 2 pt bottom loading progress bar inside the capsule
(see [the Mac design v3 spec](design/spec-mac-v3.md)). Site information, the
Private badge, zoom and Reload share the editor’s vertical center. Toolbar
controls sit in 34 pt grouped glass capsules with 28 × 28 pt targets. The
compact field displays the host with middle truncation. Focusing any open area
of the capsule selects the full address in the native field editor. Suggestions
match the focused capsule’s width in a floating glass popover 7 pt below it.
Restored pages receive initial native web-content focus, and empty tabs focus
the address editor.

The Mac start page (see [the Mac design v3 spec](design/spec-mac-v3.md)) renders
over the transparent rim-only page card on the tinted window backdrop with a
724 pt column: profile chip + date, "Where to?" title, the shared `AddressField`
in its 724 × 52 pt in-page slot (hiding the toolbar capsule), one row of up to
eight 52 pt app-icon bookmark tiles, a two-column Frequently visited card, and
shortcut hints. The private start page shows "Private Browsing", the private
search field, and a two-column privacy summary card.
iPhone uses three flexible columns, with tiles in a row as tall as the tallest, at standard text sizes and one column at
accessibility text sizes. iPhone uses
solid tiles and secondary section labels. Library counts appear beside their
section names on the surface, with list content on the canvas. Find in Page
uses the shared search field and toolbar controls. Each profile's look sets its
glass level.


## Mac Settings

Settings keeps the native preference toolbar with ten panes: General, Profiles, Sync, Appearance, Privacy, Passwords, Extensions, Assistant, AI Agents and About. In System, Light and
Dark, AppKit renders its full-opacity under-window material in the gutters.
Each scrolling pane uses a soft scroll edge under the toolbar. Each group contains its heading, controls, scope and
supporting text on opaque `surfaceRaised`, with a half-point inset hairline.
The backdrop follows window activity and is independent of website colors
and sidebar tints. System follows the Mac appearance, while explicit appearance
comes from the active profile.

Reduce Transparency, Increase Contrast and Black use the opaque canvas.
Increase Contrast also strengthens secondary ink, group boundaries and the
titlebar separator. Preferred window heights follow the selected pane and
fit the available display. Scroll views keep all controls reachable as content
grows. The Settings scene keeps its selected pane when the active profile
changes. A search field sits above every pane (⌘F). Results replace the pane's
content while text is present and give each setting's title and place. Opening one
scrolls to its group, outlines it in the accent for two seconds and moves VoiceOver
to its heading. Add new settings to `SettingsSearch.entries`; the tests open every
entry, so a renamed group must be renamed there too. An open browsing-data sheet retains the session it was opened for.

Use **This profile** with the profile name for profile-scoped controls and
**All profiles on this Mac** for Mac-wide browser defaults. Show **Synced**
on profile preference groups in the continuity allowlist while sync is enabled.
Copy for local data and for deletion explains their scope separately. Scope
labels use 11 pt secondary ink and align to the trailing edge. Section headings
use 13 pt semibold.

| Mac Settings token | Points |
| --- | ---: |
| Form horizontal and vertical inset | 24 and 16 |
| Gap between groups | 20 |
| Group horizontal and vertical padding | 16 and 12 |
| Gap between heading, controls and detail | 8 |
| Gap between controls | 4 |

## Copy and verification

Use US English and sentence case for labels, headings and settings. Use title case
for commands. Keep shared labels in `OrivStrings.swift`, including **Sync**,
**Other devices**, **Search or enter address**, **Site Privacy**, and **Try Again**.

- A command that asks something first ends in “…”. A message ends with a period.
- A search field says what it searches: `OrivStrings.search("bookmarks")`.
- An alert about a failure starts with **Couldn’t**: `OrivStrings.couldNot("save the report")`.
- Counts use `OrivStrings.count(_:_:_:)`, so one item is never “1 items”.
- Shortcuts use symbols (**⌘O**, **⌃Tab**) and **Esc**. A place in Settings uses arrows: **Settings → General → Tabs**.
- **Open Apple Passwords…** opens Apple’s app and **Open Passwords…** opens Oriv’s.

Protection list versions appear in About.

`scripts/check-browser.sh` checks the per-file SwiftUI and AppKit raw-token and focus-state baseline and contrast.
Lower the baseline when a migration removes literals. The contrast gate includes
status and private roles, solid controls, every sidebar tint and glass level,
and the Settings card composite over synthetic extreme inputs. Settings requires
7:1 primary ink, 4.5:1 secondary ink, and 3:1 Increase Contrast boundaries.

For Mac gallery snapshots, set `ORIV_BACKGROUND_UI=1` and
`ORIV_GLASS_SCENE=design-system` and run `scripts/capture-mac-visuals.sh --glass`.
For the iPhone gallery and browser inventory, select an isolated simulator and
derived data folder with `ORIV_IOS_SIMULATOR_ID` and `ORIV_IOS_DERIVED_DATA`,
then run `scripts/capture-iphone-design.sh <output-directory>`. Both use synthetic
fixtures. Live glass compositing and VoiceOver require a foreground or device check.

## Component catalogue

Shared SwiftUI components live in `Apps/Shared/Components`. Platform controls live in `Apps/macOS/Views/Components` and `Apps/iOS/Components`.

| Component | Use |
| --- | --- |
| `orivButton` | Primary, secondary, quiet, destructive and link roles. Native bordered styles supply keyboard and accessibility behavior. Quiet actions use hover and press fills with an 8 pt radius. Busy actions expose an in-progress value and are disabled. The external-private handoff uses the contrast-resolved accent fill on iPhone. |
| `ToolbarButton` | Page-adaptive ink and a shared Mac toolbar hit area. Inline address controls use the same style at the smaller target. Hover, press and active states use 7%, 12% and 16% capsule fills. The system tracks the Browser Actions menu and ShareLink. |
| `BarButton` | iPhone control glass and 48 pt bar targets, with a 44 pt variant for Forward. Glyphs grow with Dynamic Type up to the icon cap. Native history and tab menus own their primary actions and long-press behavior. |
| `PageRowContent` | Inline, stacked and title-only site rows with highlighted suggestion text, private and loading icons, and optional selected and already-open accessories. |
| `ListSelection` | List fill and leading marker, card border, and a stronger Increase Contrast outline. Appearance choices add a checkmark. Platform containers set the selected accessibility trait and own keyboard navigation and focus. |
| `SettingRow` | Native toggle, picker or action followed by optional inline helper text. This keeps each control and its explanation in one form row. Native controls retain disabled and focus behavior. |
| `SectionHeader` | Sidebar title and count, content title with optional Show All, and suggestion group label. Forms use native section headings. |
| `OrivPopover` | Native Mac popover content with a title, optional symbol and scrollable overflow at the height cap. BrowserPopover still routes Escape, Tab and responder restoration. |
| `OrivSheet` | Native presentations with a shared title, optional subtitle, content and trailing actions. Mac widths are 420, 560 and 760 pt. An error sits right above the actions and a spinner beside them. Cancel is the default for destructive confirmations. Library uses the same title style in its split layout. |
| `OrivSearchField` | Mac content fields (32 pt) and sidebar tab search (30 pt) with a magnifier, a clear button and an optional shortcut hint, which leaves while the field is focused or has text. Pass `focus` and clearing puts the cursor back. A focused field has a 1.5 pt accent ring; with Increase Contrast every field has a border, 2 pt when focused. Callers own key commands. The sidebar fill becomes opaque with focus or accessibility settings. iPhone content searches use native searchable navigation. |
| `OrivBanner` | One notice in five tones: info, success, warning (needs a look or a decision), danger (something failed) and private. Docked across an edge, or floating as a pill of at most 360 pt. Minimum height is 32 pt on Mac and 44 pt on iPhone, with a stronger border under Increase Contrast. `timing: .undo(id)` takes it away after 6 seconds. At accessibility sizes the message stands above full-width actions. |
| `orivNotice(_:)` | Shows an `OrivNotice` for something with no button of its own to change, such as Copy Link in a menu: a floating pill on Mac, a docked banner on iPhone. It announces itself to VoiceOver and leaves by itself. A notice about a page carries its tab: it goes when the tab closes, and a private page's file names are said only over that page (`over:`), never over another page, a list or the tab grid. |
| `OrivCopyButton` | Copies and says **Copied** in place for 2 seconds, only after the copy worked. It never changes width, announces what was copied, and gives a light haptic on iPhone. Its closure returns whether the copy worked; secrets go through `SecretPasteboard`, which keeps them on this device and clears them. |
| `PageToolBar` (Mac), `PageOverlayCard` (iPhone) | The one container for controls over a page: Find, Translate, Hide Part and Summary. The Mac has rows up to 520 pt and cards up to 380 pt, on glass that turns solid in Black, Reduce Transparency and Increase Contrast. Both close with a trailing ×, except Hide Part, which ends with **Done**. `PageCardHeader` is the shared title line. |
| `PasswordsRow`, `PasswordsRowLayout` | A login in Oriv’s lists. AutoFill draws the same layout with its own icon and system inks, because it can’t include the browser’s theme. |
| `mobileUndo(_:)`, `MobileFloatingNotices` | The one Undo on iPhone: docked at the bottom of a list, or floating above the browser bar and the tab grid's controls. |
| `MobileSiteList` | Every list of websites in iPhone Settings: a screen of its own with one borderless button per site. |
| `AutoFillPalette`, `AutoFillMessage` | The AutoFill sheets' copy of the graphite colors and their empty, loading and error states. The extension can't compile `Theme` or read a profile's look, so it follows the system. `scripts/check-contrast.py` compares the two. |
| `DestructiveRow` | A destructive action in an iPhone grouped list: red words across the row. Use `.orivButton(.destructive)` outside lists. |
| `Badge` | Neutral Already open, private and count labels. Counts may use an unfilled variant. |
| `BrowserEmptyState`, `BrowserOnboardingState`, `PageErrorState`, `OrivErrorLabel` | Shared empty, loading, first-run and error presentation, described above. Retain the caller’s container, full attempted host and optional recovery action. |
| `Tile` | Start-page and pinned surfaces, appearance choices and sidebar swatches. Tiles share their radius and card selection treatment while the platform retains input handling. |

The debug design-system scene captures foundations, controls, rows, notices, states, Passwords rows, page bars and presentations in Light, Dark and Black with standard, reduced-transparency and increased-contrast settings. The iPhone inventory includes accessibility-sized text. Offscreen captures show the fallback material on Mac. Check live menu tracking, glass compositing, keyboard traversal and VoiceOver on an authorized foreground or physical-device pass.
