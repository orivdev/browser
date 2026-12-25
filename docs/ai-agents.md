# AI agents on Mac

Oriv has a small MCP server (`Apps/macOS/Agents`) that AI agents on the same Mac can connect to. It offers two separate things, each with its own switch in **Settings → AI Agents** and its own permission:

- **Reading pages** (`AgentPages`), described here.
- **Signing in** with Oriv Passwords, described in [Oriv Passwords](oriv-passwords.md#agent-access-stage-4).

What people are told is in [Privacy controls](privacy.md#ai-agents-on-mac).

## Connecting

Settings has a command for Claude Code, one for Codex, and settings for other agents. Each runs `oriv mcp` using the full path to `Contents/Helpers/oriv` in the app. The same helper offers [reading commands](command-line.md) for people, scripts and agents. The socket is in Oriv's container, only this macOS user can open it, and it exists only while one of the switches is on. Existing `nc` configurations still work and appear as unverified.

## Who is asking

Oriv checks the socket's `LOCAL_PEERTOKEN` with Security. A signed build requires an Apple-issued signature with the same team and the helper's identifier. An ad-hoc build requires the bundled helper's code hash. Only that helper may send a caller statement, in the first frame. The MCP bridge sends it before reading standard input. A second statement closes the connection.

The helper looks up the parent process, skipping system shells and wrappers. For a terminal window, Oriv uses the outermost system shell below the login process. Shell scripts share that permission. An agent can start a new shell and pseudo-terminal per command, so the helper follows the shell’s parent to distinguish an agent from a terminal app or server. Oriv uses the process ID, start time and code identity together. The name of an unsigned program or an interpreter running a script is unverified. In this case an MCP client’s claimed name appears with a warning. A confirmed program’s name takes precedence over the MCP name. A program running as the same user can launch another program or type into a terminal. Identifying a program doesn’t establish the user’s intent.

MCP access belongs to one connection and ends with it. Commands from one caller run in order and share access until Oriv detects the caller has exited or the permission expires. Oriv checks about every 15 seconds. A denied process lookup alone doesn’t establish that the caller has gone. Signing in is available only through MCP and stays tied to its connection.

## Tools for reading

| Tool | What it does |
|---|---|
| `open_page` | Opens an address in the agent's own background tab and returns the text. Asks the person first for a new site |
| `follow_link` | Opens a numbered link in the same tab, or in a new tab of the agent's when the page is in the person's |
| `read_page` | Reads the page again, in parts of about 24,000 characters |
| `find_on_page` | Returns the lines around some text |
| `take_picture` | A picture of what shows in the tab, after scrolling to a control if asked |
| `wait_for_page` | Waits for loading, or for some text, up to 30 seconds |
| `list_pages`, `close_page` | The agent's tabs, five at most |
| `ask_to_read_front_tab` | Asks to read the tab the person is on |

There are no tools to click, type, run a script, read cookies, download or change settings. Keep commands limited to these reading tools.

## Rules

- **Check the document, not the tab.** Every reply with text, a title, an address or a picture from a page is checked against the origin of the document that was read, after reading it, and never against what the tab says about itself. Titles and addresses are the page's own words, so they stay between the marks with its text. If the page changes, permission expires or you press Stop during a read, the agent gets an error. A list can instead omit a tab or show a placeholder.
- **A permission covers one holder, site, profile and time.** Each MCP connection or command caller gets a distinct holder number. `AgentSite` treats `www.` as the same site and lets an approved `http` cover `https`; anything else is another site. Permission for a tab of the person's covers only that tab and ends when it leaves the site.
- **An agent's load can't leave.** `BrowserTab` checks every step of a load the agent started, redirects included, and cancels one that leads to a site it may not read before a request goes out. In a tab an agent opened, downloads, pop-ups and other apps are refused until the person uses the page. Only a real click, key press or command counts as that, never a script's click. Stopping an agent also stops a page it asked for that hasn't arrived.
- **The person comes first.** Once the person has clicked, typed or gone somewhere in an agent's tab, the agent can't load another page in it. It can still read it while the page is on an approved site.
- **One question at a time**, shared with signing in (`AgentAsking`), with a growing pause after a no or a Stop, and a short one when an agent leaves before the answer. No key answers yes, and Allow works only after a moment. An MCP call waits 45 seconds for the answer, then tells the agent to call again. A command stays on the same question for up to three minutes. Closing the command withdraws an unanswered question.
- **Private tabs look like no tab.** The reply is the same as for an empty one.

## How a page is read

`AgentPage.script` runs in its own content world, so page scripts can't see or change it, and it adds nothing to the page. It returns visible text a line at a time and writes controls as `⟦12 link "Orders" → /orders⟧`. Those brackets are removed from the page's own words, so a page can't write a control.

- A number stays with one element. A tab never uses a number twice, so an old one fails instead of pointing somewhere else.
- Text fields say only whether they're filled in. Menus say what's chosen, and checkboxes whether they're on. An editor's text (`contenteditable`) is read like the rest of the page. Password, card, code and similar fields are called secret.
- Hidden text is left out: not displayed, transparent, clipped away, tiny, or placed off the page. Text in the background's own color isn't detected.
- Parts from other sites are named, not read. Open shadow roots and frames of the same site are read.
- Pictures are drawn over where secret fields, text fields with something in them and other sites' frames are, and over a whole frame that's drawn at another size, both before and after the picture is taken. Fields inside a closed shadow root can't be seen by the script; the browser itself still draws password fields as dots.

Background tabs keep running while an agent has them, and aren't put to sleep or archived. A page that isn't in a window still loads and can be pictured, but WebKit doesn't run its animation frames.
