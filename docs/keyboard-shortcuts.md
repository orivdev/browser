# Browser keyboard shortcuts

| Action | Mac shortcut |
| --- | --- |
| Command bar: open a tab, run a command or search | ⌘T |
| New Private Tab in the current window | ⌘⇧N |
| New Private Window | ⌥⇧⌘N |
| Reopen Closed Tab | ⌘⇧T |
| Undo / Redo closing, pinning, moving or splitting tabs | ⌘Z / ⇧⌘Z |
| Switch tabs, most recently used first (see below) | Ctrl+Tab / Ctrl+Shift+Tab |
| Next / previous tab (existing alternatives) | ⌘⇧] / ⌘⇧[ |
| Split View with New Tab, or separate the split on screen | ⌥⌘\ |
| Preview a link over the page | Shift-click it |
| Keep the preview as a tab | ⌘O |
| Close the preview | Escape or ⌘W |
| Reload | ⌘R |
| Stop every AI agent | ⌥⌘. |
| Print or save as PDF | ⌘P |
| Capture an area of the page | ⇧⌘S |
| Reload Without Cache | ⌘⇧R or ⌥⌘R |
| Open Location | ⌘L |
| AutoFill from Passwords (focused login field) | ⌥⇧⌘P |
| Find in Page | ⌘F |
| Search Settings, Library, Website data or Passwords (in that window) | ⌘F |
| Find Next / Find Previous | ⌘G / ⇧⌘G, or Return / Shift-Return in the find field |
| Use Selection for Find | ⌘E |
| Close the find bar, then the translation controls or the summary, or finish hiding parts | Escape |
| Select profile 1–9 in Profiles menu order | ⌃1…9 |
| Previous / next profile, wrapping | ⌥⌘← / ⌥⌘→ |
| Show Web Inspector (Develop menu) | ⌥⌘I |
| Show JavaScript Console (Develop menu) | ⌥⌘C |
| Start Element Selection (Develop menu) | ⇧⌘C |
| Show Page Source (Develop menu) | ⌥⌘U |
| Empty Caches (Develop menu) | ⌥⌘E |

The **Develop** menu appears only while **Allow Web Inspector** is on in
Settings → General → Developer, as Safari's does. Its shortcuts match Safari's.

## Small windows (Mac)

With **Open links from other apps in a small window** on in Settings → General → External links, a
link from another app opens in a compact window with only the page. **⌘O** opens it in a full window,
and **Esc** or **⌘W** closes it. Back, Reload, Find, Zoom, Print and AutoFill act on the small window
while it's in front. See [links from other apps](browser-continuity.md#links-from-other-apps).

## Link previews (Mac)

Shift-click a link, or right-click it and choose **Preview Link**, to see where it goes without
leaving the page.

- **It's the real page**, in a card over the one you're on. You can scroll it, sign in and follow
  its links; links that would open a new tab stay in the card. Back, Reload, Find, Zoom and Print
  act on the preview while it's open.
- **⌘O keeps it** as a tab beside the page it came from. The page moves as it is, so anything you
  typed stays. **Open in Split View** in the card shows both pages side by side.
- **Escape, ⌘W or a click outside** closes it. Oriv asks first if you typed something there.
- **It isn't a tab yet.** A preview isn't in the sidebar, isn't saved or synced, and isn't added to
  History unless you keep it. A preview from a private tab is private.
- **Going to another tab** leaves it waiting with its page. Opening an address in the address bar
  closes it.

**Preview links with Shift-click** in Settings → General → Tabs turns the click off. The menu
item stays.

## Command bar (Mac)

⌘T, and **New Tab** at the bottom of the sidebar, open the command bar over the window.
No tab is made until you open something, so Escape, or clicking outside the bar, closes
it without leaving an empty tab.

- **Type** an address, search terms, a tab's title, or a command such as "private",
  "history", "dark" or a profile's name. Results come from open tabs, bookmarks, history
  and Oriv's commands, all searched on your Mac. Nothing you type is sent anywhere until
  you open a result.
- **Return** opens the selected result in a new tab, switches to an open tab or runs a
  command. **⌘Return** opens a page or search in a background tab. **↑ / ↓** choose a
  result.
- **The first result** is an address you typed, a command that matches what you typed, or
  a site whose address starts with it. Otherwise it's a search for what you typed, so
  Return never opens an unrelated page.
- **A site you already have open** still opens in a fresh tab: typing "chat" offers
  **Open chatgpt.com** first, and the tabs already showing it follow under **Open tabs**.
- **The page keeps the keyboard out** while the bar is open, so a page that focuses its own
  field as it loads, such as a chat prompt, can't take your typing.
- **Tab searches a site.** Type a site's name or keyword, such as "youtube", "yt", "gh"
  or "wiki", and press Tab, then type what to search for on that site. Backspace in the
  empty field goes back to a normal search. Built-in sites: YouTube, Wikipedia, GitHub,
  Google, DuckDuckGo, Bing, Brave Search, Google Maps, Amazon, Reddit, Stack Overflow,
  MDN, Apple Developer, Hacker News, npm and IMDb.
- **With nothing typed** the bar lists your most recent tabs, newest first, and a few
  common commands.
- **In a private tab** the bar is private: it opens private tabs and doesn't search
  history or bookmarks.

**Open Start Page** in the command bar opens a new tab with the start page, as ⌘T did
before 0.30.16.

⌘Z takes back the last change in the window, whether that was typing or a change to the
tab list. ⌘⇧T reopens closed tabs whatever you've done since. Private and empty tabs can't be brought back. Switching profile, clearing history and
forgetting a site clear the list.

Each **New Private Window** opens a separate window with its own sidebar and private
tabs. Use ⌘T there to open another private tab. Closing the window discards its
tabs and their browsing data. Links from other apps open privately by default in
a new tab in your current profile. With a sidebar row focused, press Control-Return
to open its menu. Choose **Move to Profile** on a private tab to open its address
in a regular tab, including in the current profile.

Find in Page works as in Safari and Chrome. Matches are highlighted as you type, and the
bar shows which one is current ("3 of 12"). Reopening it shows the last search again with
its text selected, so typing replaces it. Escape closes the bar and removes the highlights,
both from the find field and after clicking into the page, unless the page uses Escape
itself (closing its own dialog, for example). Keys then go back to the page.

## Ctrl+Tab (Mac)

Ctrl+Tab goes through the window's tabs in the order you last used them, as ⌘Tab does with apps:

- **A quick Ctrl+Tab** goes straight back to the previous tab, so pressing it again returns.
  Nothing appears on screen.
- **Hold Ctrl** and press Tab again, or keep holding for a moment, and a list of your tabs
  appears, most recent first. Each Tab moves down and Shift+Tab moves up, as do the arrow keys.
  Let go of Ctrl to switch to the highlighted tab, or click a tab in the list.
- **Escape** cancels and stays on the current tab. Switching to another window cancels too.
- Ctrl+Shift+Tab starts at the tab you used longest ago.
- Tabs you haven't opened since Oriv started come after the others, in sidebar order.

To step through tabs in sidebar order instead, choose **Sidebar order** in Settings → General →
Tabs → Control-Tab order. ⌘⇧] and ⌘⇧[ always follow sidebar order.

Ctrl+Tab works in web content and the address field. Other windows, Settings,
and sheets retain their own keyboard handling. Oriv leaves ⇧⌘\ unassigned.
Reader / Read Page Text remains available in the menus without a shortcut.
No Reader menu owns ⌘⇧R.

In either address editor, Up/Down selects a suggestion, Return opens it, and
Escape dismisses editing. Tab or Right Arrow accepts the selected inline host
suffix; Return also submits the completed host. Backspace and forward Delete
remove text without immediately reapplying completion. Marked IME text is never
replaced with a completion. iPhone supports these address-editor commands with a
hardware keyboard; this change adds no general iOS tab-switch commands.

| Mac sidebar action | Shortcut / key |
| --- | --- |
| Search tabs (title-bearing panel from the rail) | ⇧⌘A |
| Expand sidebar / collapse to favicon rail | ⌥⌘S |
| Dismiss rail search and restore prior focus; clear expanded search | Escape |
| Highlight pinned tiles and tab rows | Arrows, Home, End, Page Up, Page Down |
| Activate a focused tab | Return or Space |
| Enter the selected tab from the sidebar toggle | Down Arrow |
| Close the selected tab, including a pin | ⌘W |
| Mute or unmute the selected tab | ⌃⌘M |
| Select tabs in pinned-first visual order | ⌘1…8; ⌘9 selects the last tab |

Tab search matches titles and hosts in the active profile. It begins in the
selected tab’s privacy scope. Choose **Tabs** or **Private** in a mixed session
to change scope. Escape clears the expanded search or closes the rail panel
and restores prior focus. ⌘F finds text on the page.
Hover reveal is off by default in Settings → Appearance → Sidebar. Narrow
windows use the rail and can explicitly expand it over the page. Use the tab
context menu for Pin, Unpin, Move Up and Move Down. Tab and Shift-Tab reach
the profile picker, search, tab list, New Tab and footer. VoiceOver offers
row actions for close and mute.

Profile shortcuts apply in the regular browser window. macOS Mission Control
shortcuts assigned to Control plus a digit take precedence.
