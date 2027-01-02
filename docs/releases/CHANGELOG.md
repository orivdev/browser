# Oriv changelog

Oriv's public beta ran from 0.30.0 to 0.30.48, and 1.0 followed it. Every version up to 0.29.0 was a private development build, made while Oriv was being built and tested by its developer, and none of them was distributed publicly. They are recorded here so the history is complete. For 0.5.0 onward, each date is the date of the commit that set that version. Versions 0.2.0 to 0.4.0 predate this repository's git history (0.5.0 is its first commit), so their dates come from their release notes.

## 1.7.9 (2027-01-02)

Oriv asks before it opens a link that might work only once, and several ways to lose data or a call are fixed.

**Links**

- **Links from other apps.** A link that may sign you in or work only once, such as a password reset or an invitation, asks where to open: a private tab or one of your profiles. Nothing loads until you choose. Plain links still open at once as a private tab. Oriv decides this on your device, from the address alone. On Mac, a link rule settles it for an app or a site.
- **Links to other apps** work. A page can ask to open another app, such as your mail app or the app you're signing in to. Oriv names the site and asks you first.
- **Links with a name in front of the site** (`name@example.com`) open instead of being ignored. The name is left out.

**Tabs, history and bookmarks**

- **A damaged history file** no longer stops Oriv from saving your tabs and bookmarks. The damaged file is set aside, history starts again, and Oriv tells you.
- **A dropped connection** no longer removes the page from Earlier Tabs.
- **Importing bookmarks** on Mac says they were imported only once they're saved, names the profile they went to, and can be undone. Larger files work too.

**iPhone**

- **Calls and videos on websites** keep going when you open Control Centre or Notification Centre.
- **Private tabs** are hidden in the app switcher.
- **YouTube ads** are no longer hidden on iPhone, from build 119. Blocking on other sites stays the same, and so does Oriv for Mac.

**Reading**

- **Read Page Text** keeps paragraphs that it used to leave out on some pages, and says so when a page has no clear main article.
- **Summaries and translation** tell you when a part of the page couldn't be read or translated.

## 1.7.8 (2027-01-01)

Links from other apps now open in the window you're already using.

- **Links from other apps** open as a private tab in your current profile, on Mac and iPhone. The separate private window on Mac, which could disappear until you reopened Oriv, is gone, and so is the separate tab group on iPhone. You still start signed out, and each link gets its own temporary cookies.
- **Opened privately.** The bar at the top belongs to that one tab. **Keep Private** hides it. **Move to…** opens the page as a normal tab in the profile you pick.
- **Move any private tab to a profile.** On Mac, right-click a private tab in the sidebar and choose **Move to Profile**. On iPhone, use the same item in the tab's menu, where you can also move it to another profile and keep it private. Oriv opens the address again with that profile's sign-ins, and asks first if you'd lose text you typed or a private download.
- **On Mac,** a link from another app no longer closes and reopens Oriv's window, or takes it out of full screen. Clicking Oriv in the Dock always brings back a window.
- **On Mac,** a page handed off from your iPhone opens even when Oriv isn't running or its window is closed.
- **On Mac,** Control-Return opens the menu of the selected tab in the sidebar.

## 1.7.7 (2026-12-27)

No new features. Oriv is much more careful with what you've typed, downloaded, imported and saved.

**Text and tabs**

- **Unsent text.** iPhone now asks before it closes or moves a tab with text you haven't sent. If a site fails to send your form, Oriv still knows the text is there, even if the site hid the form for a moment.
- **After an update,** all your tabs and split views come back in every profile you had open. From the next update on, it no longer matters how you started the update or how long it took.
- **Auto-archive** no longer closes tabs it can't keep or reopen, including results of a form you sent.
- **Close Other Tabs** on iPhone closes nothing if the tab you wanted to keep has already gone.
- **Closing many tabs** at once no longer loads the sleeping ones first.

**Private windows and downloads**

- **Closing a private window** on Mac asks first if you'd lose text you typed, or a download that's running, paused or not saved yet.
- **A page that closes itself** no longer takes your private download with it. You can still continue one you paused, or that lost its connection, as long as private browsing is open.
- **Closing your last private tab** asks first if a private download hasn't finished. Then it stops, and its unfinished file is deleted.

**Oriv Passwords**

- **Recovery key.** Your recovery key works once you've saved it and chosen Done, and a key that's in use is never replaced. If Oriv closes before that, you get a new one next time. If iCloud can't be reached, you can try again or choose Not Now. If another of your devices set up its key first, Oriv tells you. The key is also hidden in the iPhone app switcher.
- **After an iCloud reset,** a device with other passwords, or none, no longer puts its own key in iCloud, which could stop your recovery key from working.
- **Importing** no longer freezes Oriv, overwrites a login that changed after you reviewed the import, clears a password when only its verification code is imported, or adds logins twice. It says what was left out and why, and how much was saved if it stops halfway. Oriv only offers to delete the export once everything in it is saved. Locking Passwords stops an import, and quitting during one asks first.
- **Editing on iPhone.** A page opened from another app or device waits until you've finished editing a password. It opens only in the profile it was meant for; if that profile is gone, Oriv tells you instead.
- **Scanning a page for a verification code** only reads the page you started on.
- **Deleting for good** no longer says it worked when nothing was removed.

**Long pages**

- **iPhone** tells you when a page is too long to save or print in full, and offers a PDF when that keeps all of it.
- **Mac** tells you when a copied picture holds only part of the page.

**Fixes**

- History you cleared is no longer sent to iCloud when one of your profiles is damaged, even after you archive it.
- The question about opening another app goes away when its page closes.
- A damaged bookmark file no longer freezes Oriv while importing, and bookmarks are no longer reported as imported into a profile you've left.
- An extension you remove stays removed, and one you add again stays.
- Translation no longer uses more and more memory on pages that update all the time, and keeps going when a page moves its text. Show Original also restores text that comes back later.

## 1.7.6 (2026-12-27)

No new features. Oriv has less to wait for after an install and when it opens, and iPhone screens close with the page they belong to without losing what you're writing.

**Speed**

- **The first page after an install or a block list update** waits for fewer lists with Balanced or Strict blocking. The others follow in the background.
- **Oriv Passwords opens in the background.** With a thousand saved items, that used to stop Oriv for about a fifth of a second at each launch.
- **The daily backup of your passwords** is made in the background too. With a thousand items, it used to stop Oriv for over a third of a second.

**iPhone**

- **Site Privacy, Share, link previews and the password list** now close when their page closes itself. A password, note, message or longer text you're writing stays until you're done, except after the last page of a private window from another app closes.
- **Scanning a verification code** from a login field's editor reads only that page.

**Fixes**

- **Oriv Passwords and iCloud.** Turning Oriv Passwords off, on and off again in the middle of a sync now always stops that sync.
- **Typing in the address bar.** On Mac, typing the same single letter that was already there, right after opening the address bar, is no longer lost to the next letter.
- **Block list errors.** An old error in Settings goes away once everything your settings need is ready.

## 1.7.5 (2026-12-27)

No new features. Oriv's Mac and iPhone screens now look and work the same way everywhere, and it's harder to lose something by accident.

**One design**

- **The same buttons, rows, notices and wording** in the Library, Settings, Site Privacy, Oriv Passwords and AutoFill, on Mac and iPhone.
- **Easier to click and read.** Small Mac buttons answer over a larger area without looking bigger. On iPhone, search fields show their hint at the largest text sizes.
- **Library is in the iPhone page menu,** and Library, Settings and Oriv Passwords on iPhone have Done on the lists and pages inside them, not only on the first screen.
- **Copy Link and Share** are in the menu of start page tiles on iPhone.

**Safer to change things**

- **Undo where you are.** Removing a bookmark or a password offers Undo on that screen, and it only takes back that removal.
- **Clear Finished and Delete All** remove only what you were asked about, even if something new arrives while the question is open.
- **Unsaved password edits.** On Mac, Oriv asks before closing the window or starting an import loses them.
- **Site settings.** Oriv says exactly what clearing them removes. After you change a site's protection, Site Privacy offers to reload until the page has loaded with the change.

**Fixes**

- **Clearing history.** If saving fails at that moment, the next save that works also removes the old backup of your tabs.
- **Downloads on iPhone** keep going when their tab closes and only the start page is left. On a busy iPhone they could slow to a crawl or stop.
- **Typing right after opening the address bar.** On Mac, a very quick first letter could be replaced by the next one, and the suggested ending didn't appear.
- **Locking Oriv Passwords** stops a check for leaked passwords from starting more requests.
- **The iPhone toolbar** no longer goes through everything sync has saved each time it updates.

## 1.7.4 (2026-12-26)

No new features. Oriv does less work in the background, and a crash at a bad moment can no longer undo a change you made.

**iCloud sync and history**

- **A crash can't undo your changes.** If Oriv stopped at exactly the wrong moment during a sync, a bookmark you had just deleted could come back, a newer change could be replaced by an older one, or history you had cleared could return. We tested this by stopping Oriv around every save it makes while syncing.
- **Changes made while sync is paused** are saved for later, even if Oriv then closes unexpectedly.
- **Less repeated work.** Sync goes through cleared history once instead of over and over, and pages that keep changing their title no longer cause a save each time.

**Less work while you browse**

- **On Mac,** typing an address no longer redraws the whole window, and a new title on one tab no longer redraws the whole sidebar.
- **Restored tabs** are set up only when you open them.
- **Download progress, page colours, cookie banners and password warnings** need much less work on Mac and iPhone.

**Fixes**

- **Frequently Visited** stays in place while it updates, instead of disappearing for a moment.
- **Unsaved profile changes on Mac.** Oriv asks before discarding them.
- **Mac window buttons** return to their place after you change screens or a page doesn't quite enter full screen.
- **New tabs on a light iPhone** no longer show a black strip at the top.
- **Password imports.** Two that arrive close together are both kept, and an import that arrives while Oriv Passwords is locked waits up to 10 minutes for you to unlock it.
- **Location** is never answered with a position meant for an earlier request.

## 1.7.3 (2026-12-25)

No new features. We went through every part of Oriv on Mac and iPhone looking for anything that could crash it, freeze it or lose your work, and fixed what we found.

**Tabs and windows**

- **Tabs come back even if the saved list is damaged.** Oriv keeps the unreadable file instead of replacing it, and a problem with history no longer stops your tabs from opening.
- **Closing or switching at an awkward moment is safe.** Dragging a tab while another closes, changing profile in the middle of a swipe, or answering a question for a tab that has gone could crash Oriv or act on the wrong tab.
- **Website questions and sign-ins always get an answer,** on Mac and iPhone. A site’s message could stay open after its tab closed, which could crash Oriv or leave the page stuck.

**Pages and downloads**

- **Downloads.** Tapping Cancel just as a download finished could delete the file on iPhone. A download refused at the wrong moment could interrupt other pages that were loading. A damaged downloads list no longer blocks new downloads.
- **Printing and pictures of a page** no longer stay turned off if you close the tab part way, and very long pages use less memory.
- **Summaries, translation, the assistant and page source** ignore answers that arrive after you’ve moved on. The assistant keeps your question if it can’t answer.

**Oriv Passwords**

- **A password is never dropped quietly.** If a password can’t be saved, including a strong one Oriv suggested, you now see that and can try again.
- **Imports can be tried again** after a problem without adding anything twice. Codes with unusual or missing settings are checked before they’re saved.

**iPhone and AI agents**

- **Your list of profiles is protected.** If it can’t be read, Oriv keeps it and tells you, instead of starting a new one.
- **AI agents on Mac** can connect again if Oriv didn’t close normally last time, even when several ask at once.

## 1.7.2 (2026-12-25)

A check of Oriv Passwords found no way for a website, app or AI agent to read a saved password. It did find these problems, all fixed here. Update every device you use Oriv Passwords on.

- **Deleting for good now always reaches iCloud.** If you chose Delete Now and quit before Oriv synced, the deleted password stayed in iCloud, still encrypted.
- **Changing your Apple Account.** Oriv could put its encryption key into the new account's iCloud, though never your passwords. It now checks the account first and pauses syncing.
- **One item can't stop syncing.** A very large note, or an item Oriv couldn't read, stopped everything else from syncing. Oriv now syncs the rest and tells you if an item is too large.
- **Your latest change wins,** even if the clock on another device was wrong. Before, an older password could come back.
- **Imports show everything they add.** On Mac and iPhone, an import with only passkeys or verification codes couldn't be finished. Importing a passkey also no longer replaces one you already have.
- **Recently Deleted and daily backups** now keep to their schedule when you're offline, without iCloud, or leave Oriv open for days.
- **Copied passwords are cleared when you quit, on Mac.** They used to stay on the clipboard if you quit within 90 seconds. An unanswered question about saving a password is also forgotten after 10 minutes.
- **See where a login is from.** When Oriv suggests a login saved on another part of the same website, it shows that address.
- **Know who is asking, on Mac.** When a program wants to sign in for you, the Touch ID question also names who signed it.

## 1.7.1 (2026-12-25)

- **Report a crash on Mac.** If Oriv didn’t close normally, you can choose the report your Mac saved and see exactly what would go to GitHub. Nothing is sent automatically. Turn the notice off in Settings → Privacy, or use Help → Report a Crash… at any time.

## 1.7 (2026-12-24)

- **Ask about this page, on Mac.** Press ⌃⌘A or choose Ask about This Page in the page menu. The assistant opens beside the page. It’s off until you turn it on in Settings → Assistant.
- **Choose who answers.** Apple Intelligence answers on your Mac. For Claude or GPT, add your own API key. Oriv shows where your question and page text will go before you send. Anthropic or OpenAI bills you directly.
- **Know its limits.** Apple Intelligence reads only parts of a long page and says so under the answer. It can miss exceptions or repeat a false claim from a page, so check important details.
- **Compare pages.** Add up to five tabs from the same profile, or remove the current page to ask without it. Private tabs stay private.
- **Pick up where you left off.** Each tab keeps its conversation until you clear it, close the tab or quit Oriv. Oriv never saves it to disk.
- **Fixed: removing an extension, on Mac,** could in rare cases stop another one you had just added from saving its first settings.

## 1.6 (2026-12-24)

- **Oriv in your terminal, on Mac.** The new `oriv` command opens and reads web pages from Terminal, a script or any AI agent. Try `oriv open example.com`, `oriv find "text"` or `oriv picture`. Settings → AI Agents has the line that sets it up.
- **You still approve each website.** The command asks in Oriv before it reads a site, and you choose for how long. Commands in one terminal window share that permission, and other windows and programs ask for their own.
- **See who is asking.** Oriv now checks which program wants to read a page and who signed it, such as Claude Code, signed by Anthropic. If it can't confirm the name, it says so.
- **Reading only.** The command can't click, type, download or see private tabs and passwords.
- **Agents connect in a new way.** Copy the new line from Settings → AI Agents to have Oriv recognize your agent. The old way still works, but is shown as not confirmed.
- **Fixed: saving in Oriv Passwords could crash Oriv, on Mac.** Saving, canceling or locking while you were still in a field could close Oriv. What you typed last is now saved with the rest.
- **Fixed: reloading a page before it first appeared.** Pressing Reload while a slow page was still opening could leave it loading forever.
- **Fixed: deleting a profile you just used** could show an error when its last page was still closing. Oriv now waits a moment and tries again.

## 1.5 (2026-12-24)

- **Print and Save as PDF now have the whole page.** Sections that fade in as you scroll printed blank, pictures further down were missing, apps such as web mail stopped after the first screen, colors were left out, and soft fades could turn solid black. Oriv now goes through the page first, so all of it is there.
- **See it before you print it, on Mac.** ⌘P opens a preview of the exact sheets that come out. Choose As on screen for the page as you see it, or For paper for the site's own print layout. Pick the paper size, orientation and margins, then print it, save it as a PDF or picture, or copy it.
- **Capture any part of a page, on Mac.** Press ⇧⌘S and drag over an area, or choose What's Showing or Whole Page in the File menu. Animations are captured as they look at that moment, after sections that fade in have appeared.
- **PDFs you can search.** In a PDF of the whole page you can select and search the text, and links work.
- **On iPhone too.** Save or Print Page in the page menu makes a picture or a PDF of the whole page, or prints it.

## 1.4 (2026-12-24)

- **Let your AI agent read pages, on Mac.** Connect an agent you already use, such as Claude Code or Codex, and it can open and read web pages in Oriv for you. It's off until you turn it on in Settings → AI Agents, which has the command to connect each one.
- **You approve each website.** Oriv asks before an agent reads a site, and you choose for how long. It can also ask to read the tab you're on.
- **Always in sight.** An agent works in its own tab in the background, marked with an eye. Open it to see a colored edge, what the agent did and a Stop button. Press ⌥⌘. to stop every agent.
- **Reading only.** Agents can't click, type or download. They never see private tabs, passwords or what you typed in a form's text fields, and pictures cover those fields. Text in an online editor is read like the rest of its page.
- **Know where the text goes.** What an agent reads goes to that agent and the AI service it uses, including pages you're signed in to. Approve only what you'd share with it.
- **Agent sign-in moved.** Letting agents sign in for you is now in Settings → AI Agents, still with its own switch.

## 1.3 (2026-12-24)

- **Extensions, on Mac.** Settings → Extensions has a short list that Oriv has tested: Dark Reader gives bright websites a dark look, SponsorBlock skips sponsor messages inside YouTube videos, and Obsidian Web Clipper saves pages to your notes. None is on until you add it.
- **Know what each one can see.** An extension comes from another maker, and it can read the pages it works on. Oriv says which pages those are, and what the extension contacts, before you add it.
- **Kept to one profile.** An extension runs only in the profile you add it to, and never in private tabs. Removing it also deletes what it saved there. Reload a page that's already open to see the change.
- **Only the version Oriv tested.** Oriv downloads an extension from its maker's releases and uses it only if it's exactly the file that was tested. Newer versions come with Oriv's own updates, and one that can see more asks you first.
- **One button in the toolbar.** Open an extension from there. With more than one, it's a menu.
- **Fixed:** a Settings search result could stay hidden below the window, and deleting a profile right after using it could show an error.

## 1.2 (2026-12-24)

- **Summarize a page.** Choose Summarize Page from the page menu, or press ⌘T and type "summarize" on Mac. Oriv gives you a few short points that cover the page from start to finish, and they appear as they're ready.
- **See where each point came from.** Choose a point and the page scrolls to the passage behind it.
- **It happens on your device.** Summaries are made by Apple Intelligence on your Mac or iPhone, in private tabs too. The page's text isn't sent anywhere, nothing is saved, and Oriv never summarizes a page until you ask.
- **Checked before you see it.** Oriv leaves out a point if it has a number that isn't in that part of the page. A summary can still be wrong, so check anything important.
- **What it needs.** Apple Intelligence has to be turned on, on a Mac with Apple silicon or an iPhone 15 Pro or later. Other devices don't show the command. Apple's model doesn't read every language, and Oriv says so when it can't.

## 1.1 (2026-12-24)

- **Scan QR codes for verification codes.** When a website asks you to set up an authenticator app, scan its QR code with your iPhone's camera, choose a screenshot, or let Oriv read it from the open page. On Mac, choose or drop a picture, or scan the page.
- **Setup links open in Oriv.** If a website offers a link instead of a QR code, click it and Oriv offers to save the code to your login for that site.
- **Move from Google Authenticator.** Scan the QR codes it shows under Transfer accounts, or choose screenshots of them. Oriv tells you how many are left, then matches each code to the login it belongs to. You check the list before anything is saved, and a login's current code is never replaced unless you choose it.
- **Help with Microsoft Authenticator.** It has no way to export codes, so Oriv helps you set each account up again: it lists your logins without a code and opens their websites.
- **Setup links stay private.** Pointing at one no longer shows its secret key.
- **Passwords in the menu bar, on Mac.** Find a login from any app and copy its user name, password or code. Logins for the page open in Oriv come first. Turn it on in Settings → Passwords → Show in the menu bar.
- **Share a login with someone nearby.** Oriv shows it as a QR code, and the other person scans it with Oriv on their iPhone. Nothing is sent over a network, and the code hides after a minute. Verification codes are included only if you choose to.
- **Sort your passwords** by title, website, recently changed or recently added.
- **Clear a login's password history.** Open Password History and choose Clear History. The old passwords are removed from all your devices.

## 1.0 (2026-12-24)

Oriv leaves its public beta. Everything from the beta is here, and your tabs, bookmarks, history and passwords stay as they are.

- **Translate a page.** When a page is in a language you don't read, a translate button appears in the address bar. Click it to read the page in your own language, with its links, layout and pictures where they were. You can also choose Translate Page from the page menu, or press ⌘T and type "translate" on Mac.
- **It happens on your device.** The page's text never leaves your Mac or iPhone, in private tabs too. If a language isn't on your device yet, Oriv offers to download it from Apple first. The languages are the ones Apple's translator has.
- **What you're looking at comes first.** The part on screen is translated before the rest, and more follows as you scroll. Other pages you open on the same site are translated too, until you choose Show Original, which brings the page back without reloading it. Pages are never translated until you ask.
- **Oriv Passwords is no longer marked as a beta.** It's still optional, and off until you turn it on.

## 0.30.48 — public beta (2026-12-23)

- **Hide part of a page.** Take away a banner, a sign-up panel or a sidebar you never want to see. On Mac, press ⌃⌘H or right-click the part and choose Hide This Part. On iPhone, open the page menu and choose Hide Part of Page. Make the choice larger or smaller before you hide it, and undo it if it was the wrong one.
- **It stays hidden.** Oriv tells you whether a part will be hidden on the whole site or only on that page. If a panel had stopped the page from scrolling, it scrolls again. Bring everything back from Site Privacy. What you hide stays on your device, and private tabs forget it.
- **Save a whole page as a picture.** Get one image from the top of the page to the bottom, including what is scrolled out of view. On Mac, use File → Save Page as Picture. On iPhone, use the page menu, then save it to Photos or Files, or share it.

## 0.30.47 — public beta (2026-12-23)

- **Close duplicate tabs.** One command closes the extra tabs when a page is open more than once, and keeps the one you used last. Pinned tabs, tabs in a split, and tabs that are playing something or hold text you typed stay open. On Mac, right-click a tab, or press ⌘T and type "duplicate". On iPhone, use the tab view's menu. ⌘Z brings them back on Mac.
- **Sort your tabs.** Put them in order by site, by title or by last used. Pinned tabs stay where they are, and split tabs stay together.
- **Earlier tabs.** Oriv now keeps the tabs you had open at the end of each day, for the last seven days you used it. Open one page or a whole day again from the Library. They stay on your device, private tabs are never included, and clearing your history removes them.

## 0.30.46 — public beta (2026-12-23)

- **Dark start pages stay dark on iPhone.** If your iPhone is in light mode and Oriv is set to Dark or Black, the start page, private page and error page now use dark colors throughout. Before, their text and cards were drawn for a light page.

## 0.30.45 — public beta (2026-12-23)

- **Send links to the right profile, on Mac.** Link rules choose where links from other apps open. Pick an app, a site, or both, and a profile or a private window. For example, everything from Slack can open in Work. A rule can cover part of a site, such as github.com/acme.
- **See what a rule does before you rely on it.** Paste a link in the box under your rules to see where it would open and which rule decides. The first rule that matches is used, and you can change their order. Find them in Settings → General → Link rules. Without rules, links open as before.
- **Sites can ask for your location on Mac.** Maps, delivery and weather sites that ask now get a question from Oriv, naming the site. Allow or refuse once, or have Oriv remember. Change your answer later from the site information button by the address. The first time, macOS also asks whether Oriv may use your location. A site embedded in a page is named separately and asked about every time.
- **Save as PDF from the print window works again on Mac.** The preview looked right, but the saved file had only blank pages. A page's own Print button now works too.

## 0.30.44 — public beta (2026-12-23)

- **Open links from other apps in a small window, on Mac.** A link you click in Mail or Slack can open in a compact window with only the page, on the display you're using. Press Esc to close it, or ⌘O to open it in a full window with everything you typed still there. Turn it on in Settings → General → External links. It's off to begin with.
- **It keeps to your privacy choice.** If links from other apps open privately, the small window is private too, with its own session that ends when you close it. You can also open the page in any of your profiles from its header.

## 0.30.43 — public beta (2026-12-23)

- **Look at a link without leaving the page, on Mac.** Shift-click a link and its page opens in a card over the one you're on. Press Esc or click outside to close it, or ⌘O to keep it as a tab. You can also open both side by side. The right-click menu has Preview Link too.
- **Previews leave nothing behind.** A preview isn't in your tab list or your History unless you keep it, and a preview from a private tab stays private. If you typed something in it, Oriv asks before closing it. You can turn off Shift-click in Settings → General → Tabs.

## 0.30.42 — public beta (2026-12-23)

- **Pages load with less work on Mac.** The turning ring on a loading tab and the progress line in the address bar now run apart from the rest of Oriv. In our tests, that cut Oriv's own work during a page load by about 70%. They look the same as before.
- **Faster switching between tabs on Mac.** The window now updates once per switch instead of twice. In our tests a page appeared in 41 thousandths of a second instead of 48.
- **Steadier tab dragging on Mac.** A short tab list no longer jumps for a moment when you start dragging a tab.

## 0.30.41 — public beta (2026-12-23)

- **Your last page comes back sooner when you open Oriv on Mac.** In our tests on a rested Mac, a small page appeared in 0.68 seconds instead of 0.73, and starting up took 13% less work.
- **No wait for the blocking lists on a busy Mac.** Oriv now finds its ad and tracker lists while the window is still opening. Before, the first page could wait up to a third of a second for them. Pages still never load without protection.

## 0.30.40 — public beta (2026-12-22)

- **Undo changes to your tabs on Mac.** ⌘Z brings back the tab you just closed, in its old place, and ⇧⌘Z closes it again. It also takes back Close Other Tabs, pinning, moving, and opening or separating a split. The Edit menu names what it will undo. Undo leaves alone anything you've done since, and never brings back private tabs. Clearing history or forgetting a site also clears what undo remembers.
- **Site icons in the tab grid on iPhone.** Each tab shows its site's icon instead of a letter. The close button stays readable over any page, and the private tab you're on has a purple border.
- **Your sites stay in reach on iPhone.** Tapping the address bar keeps your bookmarks and frequently visited sites on screen until you type. Before, the page went blank.
- **Tidier iPhone screens.** Ad blocking comes first under Privacy, Acknowledgments moved to About, and Sync, Appearance, Bookmarks and History now match the other screens. Start page tiles no longer leave a gap under short names.
- **Less memory after switching profiles on iPhone.** If a page was busy as you switched, Oriv now tries a few more times to put that page to sleep. Before, it could stay in memory.
- **Small fixes on Mac and iPhone.** A site's settings show its address without ":443", and the System appearance has its own preview, half light and half dark.

## 0.30.39 — public beta (2026-12-22)

- **Search Settings on Mac.** A search field sits at the top of every Settings pane, and ⌘F goes to it. Use the setting's name or everyday words, such as "incognito" or "dark mode". Opening a result goes to its section and outlines it for a moment.
- **A card for each tab on Mac.** Rest the pointer on a tab to see its full title and address, whether it's muted or playing, and when you last used it. The card has buttons to mute, reload, copy the link, pin or close the tab. The same actions stay in the tab's right-click menu.

## 0.30.38 — public beta (2026-12-22)

- **See where a link goes on Mac.** Point at a link and its address appears at the bottom of the page, with the site's name standing out. It moves aside when the pointer is in its corner.
- **Zoom is remembered for each site.** Zoom in on a site once and it opens at that size next time, in every tab, on Mac and iPhone. Private tabs forget it. A new default zoom now applies to open pages straight away. The zoom choices are kept on this device and cleared with site permissions or Forget Site.
- **A notice when a page fills the screen on Mac.** It names the site and shows that esc exits, then fades.
- **Clearer help with addresses on Mac.** An address Oriv can't open now gets a short message under the address field instead of an alert. What you typed stays there to correct, or you can search for it.
- **Zoom percentages are exact.** 115% no longer shows as 114%.

## 0.30.37 — public beta (2026-12-22)

- **Links open sooner when Oriv isn't running.** Oriv on Mac prepares more in the background as it starts, and the link uses the empty tab instead of leaving a blank one behind.
- **Less work on every page.** The large script that answers cookie banners now loads only on pages that seem to have one.
- **A blocking list almost half the size.** Rules that could never match are gone, so the list is ready sooner after an update. The same ads and trackers are blocked. On Mac and iPhone, Oriv also deletes older copies of the list.
- **Quieter background tabs on Mac.** Tabs with paused video or audio are no longer woken every minute.
- **Icons keep loading.** Leaving a page while Oriv was fetching its icon from another address could hold on to that tab in memory and, after many such pages, stop new icons from loading.

## 0.30.36 — public beta (2026-12-22)

- **Open tabs save promptly on a busy Mac or iPhone.** Saving could lag by a couple of seconds when the device was hot or under load, so a crash in that moment could lose your latest tab changes. Saves no longer wait for a quiet moment.

## 0.30.35 — public beta (2026-12-22)

- **The right icon on every tab.** Oriv now finds icons that websites keep on another address, picks the sharpest one, and shows it as soon as the page starts to appear. Many sites that showed only a letter now show their logo, and Google Docs and Sheets keep their own icons. Oriv fetches these icons without cookies, and never from other addresses in private tabs.
- **Unread counts as a badge.** Sites that put a count in the page title, such as "(3) Inbox", now show it as a small badge on the tab, and the title reads cleanly.
- **Clearer tabs while pages load and play.** A tab keeps its icon inside the loading ring. The speaker appears only when a page really makes sound, and no longer flickers between sounds.
- **History by day.** History on Mac and iPhone is grouped into Today, Yesterday and earlier dates, with the time of each visit.
- **Tidier Library, Reader and profile settings on Mac**, with lined-up rows and icons. **Clear Finished** shows only when there's something to clear.
- **VoiceOver** can now always reach the Close, Mute and Resume buttons of tabs in the Mac sidebar.
- **Safer agent sign-in.** Permission you give an AI agent now ends when that agent disconnects, and another program can't reuse it by giving the same name.
- **The Mac Passwords window locks on time.** It now locks after 5 minutes in the background even if you don't come back to Oriv.

## 0.30.34 — public beta (2026-12-22)

- **All your verification codes in one place.** **Codes**, at the top of Oriv Passwords on Mac and iPhone, shows every login's current code with the time it has left. Copy one with a click or a tap. Codes are worked out on your device, with no server, and sync through your iCloud with the rest of your passwords.
- **Two-page sign-ins.** After you fill your username, the same login is ready on the password page. Before, Oriv offered nothing there for a minute.
- **A new strong password is never lost.** When you use one to change a password, Oriv keeps it safely next to the current one until you confirm the change. If you miss the prompt, the login asks **Did this password change?**
- **Oriv asks to save after you're signed in.** If the page asks for the password again, Oriv takes it as mistyped and doesn't offer to save it.
- **Verification codes fill on more websites**, including ones that split the code into boxes or label the field in their own way. A code about to run out is never filled: Oriv waits a moment for the next one.
- **Copied passwords stay on your Mac.** Passwords, codes and recovery keys you copy no longer reach your other devices through Universal Clipboard.

## 0.30.33 — public beta (2026-12-18)

- Fixed: on Mac, choosing Oriv in Apple Passwords' **Export Data to Another App** did nothing. Oriv now opens its Passwords window straight away, asks for Touch ID, and shows what arrived for you to review, even if no browser window is open or Oriv wasn't running. If the transfer fails, Oriv now says so instead of doing nothing.

## 0.30.32 — public beta (2026-12-17)

- **Tighter AI agent sign-in.** Allowing an agent on a website now covers exactly that website, not its other subdomains or ports, and agents are offered only logins saved for that exact site. After you decline, agents can't ask again for a minute (longer if you keep declining), and a request approved just as you turn agent access off is dropped.
- Fixed: a malformed request from an agent could quit Oriv. Long replies to agents are no longer cut short.

## 0.30.31 — public beta (2026-12-17)

- On iPhone, a login that has only a passkey shows its passkey above the verification code when you edit it.
- In the Mac Passwords window, the Copy buttons no longer shift the buttons beside them when they change to Copied.
- Verification codes are easier to read, and their countdown ring grows with your text size.

## 0.30.30 — public beta (2026-12-17)

- **Passkeys in Oriv Passwords, for Safari and other apps.** When a website or app offers to create a passkey, choose Oriv Passwords: it's saved after Touch ID or Face ID and syncs to your other devices through iCloud. Sign in later by picking it in the website's sign-in sheet. Each passkey shows in its login's details, with **Remove Passkey** in Edit. Passkeys also move in and out with **Export Data to Another App**. Websites inside Oriv's own tabs can't use them yet; that needs a permission from Apple that Oriv is still waiting for.
- **Let AI agents sign in for you (Mac, beta).** Turn on **Let AI agents sign in for you** in **Settings → Passwords → AI agents** and add the shown MCP settings to an agent such as Claude. The agent can ask to sign in on the website in Oriv's front tab; you allow it with Touch ID for up to 8 hours, and Oriv fills the login or verification code itself. Agents never see a password or code. Settings lists what's allowed, with **Revoke**, and what agents did.
- Logins that hold only a verification code or a passkey are no longer offered in password fields inside Oriv.
- **Scan a verification code's QR code** from the setup page open in Oriv with **Scan QR Code on Current Page**, and remove a code with the clear button. The setup key stays hidden until you show it.
- Passkey-only logins read as passkeys (**Edit Passkey**, **Delete Passkey…**), AutoFill sheets for codes and passkeys say what they fill, and VoiceOver reads verification codes once.

## 0.30.29 — public beta (2026-12-17)

- **Security recommendations in Oriv Passwords.** Open **Security** at the top of the Passwords window (Mac) or screen (iPhone) to see logins whose password is weak or used on more than one login. Each one explains the risk, with **Change Password on Website** to go straight to the site's password page, and **Hide Warning** if you've decided it's fine.
- **Detect compromised passwords (optional).** Turn on **Detect Compromised Passwords** in Security, and Oriv checks your passwords against known data leaks from Have I Been Pwned. Your passwords and websites never leave your device: Oriv sends only the first 5 characters of each password's one-way hash, which thousands of passwords share, and looks for matches itself.
- **Verification codes in Oriv Passwords.** Edit a login and paste the site's setup key or `otpauth://` link into **Verification Code**. Oriv shows the current code with a countdown, fills it on the site's code field after Touch ID or Face ID (even when the code is split into one box per digit), and offers it in Safari and other apps through AutoFill. Imports from Apple Passwords, Bitwarden and Credential Exchange bring codes along.
- **Recently Deleted.** Deleted logins and notes now have their own place for 30 days, with **Recover**, **Delete Now** and **Delete All**. Deleting now also removes the item from iCloud and your other devices.

## 0.30.28 — public beta (2026-12-17)

- **Oriv Passwords in Safari and other apps on Mac.** Choose **Turn On…** next to **Use in Safari and other apps** in **Settings → Passwords**, or choose Oriv in **System Settings → General → AutoFill & Passwords**. Your Oriv logins appear in login fields' passwords menu; each fill asks for Touch ID or your Mac password. Pick **Oriv Passwords…** to search all your logins, and use the arrow keys and Return to fill.
- **Import without a file.** In Apple Passwords, choose **Export Data to Another App**, then **Oriv**. Other password managers that support Credential Exchange work the same way. You review what arrives before anything is saved, and nothing is written to disk.
- **Export to another app.** **Export to Another App…** in the Passwords window (Mac) or **⋯** on the Passwords screen (iPhone) sends your logins and secure notes to the password manager you pick, after Touch ID or Face ID.
- **Fix:** development builds of Oriv without a signing team can find their Oriv Passwords key again after a restart.

## 0.30.27 — public beta (2026-12-17)

- **Oriv Passwords in Safari and other apps on iPhone.** Oriv can now fill your passwords outside Oriv, like Apple Passwords does. In Oriv, open **Settings → Passwords** and tap **Turn On** next to **Use in Other Apps**, or choose Oriv in the iPhone's **Settings → General → AutoFill & Passwords**.
  - Tap a login field in Safari or an app, and your Oriv logins for that website appear above the keyboard. Every fill asks for Face ID, Touch ID or your passcode.
  - Tap the key above the keyboard and choose Oriv to see all your logins. A login saved for a different website asks before it fills.
  - iOS sees only websites and user names. Passwords stay in Oriv's encrypted vault until you pick one, and nothing fills while Oriv Passwords is off.

## 0.30.26 — public beta (2026-12-16)

- **Oriv Passwords moves to storage its AutoFill extension can share.** Nothing to do: at launch, Oriv moves your passwords and this Mac's key into a place only Oriv and its upcoming AutoFill extension can open. The key moves first, and the passwords follow once it's safely in place. This prepares Oriv to fill passwords in Safari and other apps.
- **Clearer iCloud sync messages.** When Oriv Passwords can't sync, the message now ends with iCloud's error number. Settings says **Synced with iCloud** only while sync is working.

## 0.30.25 — public beta (2026-12-16)

- **Oriv Passwords on iPhone (beta).** Turn it on in **Settings → Passwords → Save and fill passwords with Oriv**. It's off by default, and it uses the same encrypted passwords as your Mac through iCloud where sync is available.
  - **Fill:** tap a username or password field and your saved logins for that site appear above the keyboard. Tap one, then confirm with Face ID or your passcode.
  - **Save:** after you sign in, a card asks to save the password, or to update it if you changed it. Swipe it down for Not Now, or choose **Never for This Website**.
  - **Strong passwords:** sign-up forms offer **Use Strong Password**, and Oriv saves the login right away. Private tabs can fill but never save.
  - **Passwords screen:** open it from **Library → Passwords**. It asks for Face ID, hides itself in the app switcher and locks when Oriv goes to the background. Search, see and copy passwords, edit, add logins and secure notes, delete with Undo, or import from another password manager. Copied passwords stay on the iPhone and are cleared after 90 seconds.
  - **Apple Passwords** AutoFill still works through the key above the keyboard.

  See [Oriv Passwords](../oriv-passwords.md#using-it-on-iphone).
- **Mac:** the save card's button now reads **Never for This Website**, as on iPhone.

## 0.30.24 — public beta (2026-12-16)

- **A Passwords window for Oriv Passwords (beta, Mac).** Open it from **Library → Passwords…** or **Settings → Passwords → Open Passwords…**. It unlocks with Touch ID or your Mac password, and locks again when you close it, lock the screen, put the Mac to sleep, or leave Oriv in the background for 5 minutes.
  - **Find and see logins:** search by title, user name or website. Showing or copying a password needs a fresh Touch ID check after a minute, and copied passwords are cleared from the clipboard after 90 seconds.
  - **Edit and add:** change a login's title, user name, password, websites and notes, or add logins and secure notes. Replaced passwords move to the login's **Password History**.
  - **Delete with Undo:** deleted items wait 30 days in Recently Deleted.
- **Import your passwords** from Apple Passwords, Chrome, Edge, Brave, Firefox or Bitwarden (CSV, or Bitwarden JSON without encryption). Oriv shows what it found before saving anything, lets you choose which password wins when a login differs, and offers to move the unencrypted export file to the Trash afterwards.

  See [Oriv Passwords](../oriv-passwords.md#the-passwords-window).

## 0.30.23 — public beta (2026-12-16)

- **Oriv Passwords, Oriv's own password manager (beta, Mac).** Turn it on in Settings → Passwords → **Save and fill passwords with Oriv**. It's off by default.
  - **Save:** after you sign in, Oriv offers to save the password, or to update it if you changed it. Sign-ins where the username and password are on separate pages are saved as one login.
  - **Fill:** click a username or password field and your saved logins for that site appear under it. Pick one, then confirm with Touch ID or your Mac password.
  - **Strong passwords:** sign-up forms offer **Use Strong Password**, and Oriv saves the login right away.
  - **Encryption and iCloud:** passwords are encrypted on your Mac. Where iCloud sync is available, they're kept in your iCloud, and a one-time recovery key protects them if you lose all your devices. Until then they stay on your Mac.
  - **Private tabs** can fill but never save.
  - **Apple Passwords:** the toolbar key and ⌥⇧⌘P still hand over to Apple Passwords on sites where Oriv has nothing saved.

  See [Oriv Passwords](../oriv-passwords.md).

## 0.30.22 — public beta (2026-12-15)

- **Ad blocking stays off on streaming services that act against it.** JioHotstar can lock an account for "unusual activity" when its player sees blocked ads or missing playback reports. Oriv blocked one of those reports even in Balanced mode. Oriv now leaves ad and tracker blocking off on a built-in list of streaming and music services: JioHotstar, Netflix, Prime Video, Disney+, Hulu, Max, Peacock, Paramount+, Crunchyroll, SonyLIV, ZEE5, JioCinema, Sun NXT, aha and Spotify. Your other protections stay on. Site Privacy says why blocking is off and lets you turn it back on for that site; **Reset Site Protections** restores the default. Settings → Privacy → **Allow ads on streaming services** turns the whole list off. See [ad blocking](../ad-blocking.md#streaming-services).

## 0.30.21 — public beta (2026-12-08)

- **Tabs no longer reload when you come back to them on Mac.** Oriv used to unload any background tab left unused for ten minutes, so returning to it reloaded the page. Now each profile keeps pages loaded up to a limit set by your Mac's memory: one page per GB, from 8 to 32, and half that for a profile you're not using. Within it, a page stays as you left it however long you're away, keeping its scroll position, video position and what you'd typed. Beyond it, only pages unused for ten minutes are unloaded, oldest first, never your three most recent tabs. When macOS runs low on memory, unused pages are still released as before.
- **The ⌘T command bar keeps your typing.** A page that puts the cursor in its own box as it loads, such as a chat page, could take the keyboard from the bar. Pages can no longer take focus while the bar is open.
- **Open a fresh tab of a site you already have open.** Typing part of a site you've visited, such as "chat", now offers **Open chatgpt.com** first, which opens a new tab, with the tabs already showing it listed under **Open tabs**. A partly typed address such as "chatgpt.c" opens the site you know rather than taking the text literally.
- **Clearer command bar results.** Each result shows what Return does: "+ New tab" or "→ Switch", repeated in the footer as "Open in new tab" or "Switch to tab". Rows are a little more compact, matched text is marked more lightly, and what you type lines up with the results. See [keyboard shortcuts](../keyboard-shortcuts.md#command-bar-mac).

## 0.30.20 — public beta (2026-12-07)

- **Drag a tab onto the page to open Split View on Mac.** Drag a tab from the sidebar over the page and the half it would open in lights up; drop it to show it on that side of the current tab. With a split on screen, dropping on a side replaces that pane, and dragging one pane's tab to the other side swaps them. Private and regular tabs can't share a split, and a window too narrow for two panes says so. See [tab switching](../tab-switching.md#split-view-mac).
- **Smaller profile tiles that fit the sidebar.** The profiles at the bottom of the sidebar are smaller, the current one sits on a light square, and the others are slightly dimmed until you point at them. A few profiles sit spaced apart; with more, the gaps shrink to fit the sidebar's width, and when they don't fit the row scrolls, with its edge fading while more profiles are out of view.

## 0.30.19 — public beta (2026-12-07)

- **Split view shows two tabs side by side on Mac.** Press ⌥⌘\\ (View → Split View with New Tab) to open a new tab beside the one you're on, choose Open in Split View on a tab in the sidebar, or Open Link in Split View on a link. Click a pane to work in it: the address bar, Back and Forward, Find in Page and the page menu follow the focused pane, marked by a short bar along its top edge. Drag the divider to resize, or double-click it for equal widths. Selecting either tab shows both, and the sidebar marks which side each is on. The toolbar's Split View menu swaps panes, equalizes them, closes either side or separates them, as does ⌥⌘\\ again. In a narrow window only the focused pane shows. Pairs of regular tabs are saved with your session on this Mac. See [tab switching](../tab-switching.md#split-view-mac).

## 0.30.18 — public beta (2026-12-07)

- **Oriv can archive tabs you haven't used for a while on Mac.** It's off until you choose a time in Settings → General → Tabs → Archive unused tabs: 12 hours, 1 day, 1 week or 30 days. Tabs left unused that long close on their own. Pinned and private tabs, the tab you're on, and tabs playing audio, using the camera, microphone or screen, downloading, or holding text you haven't sent stay open. Find archived tabs in ⌘T, where Return reopens one, or in Library → Archived Tabs, where you can also remove them or clear the archive. Archived tabs stay on this Mac, aren't synced, and are cleared with your history. See [tab switching](../tab-switching.md#auto-archive-mac).
- **Control-Tab order is now in Settings → General → Tabs.** 0.30.17's notes pointed to General, but the setting was under Appearance; it now lives where they said, next to Archive unused tabs.

## 0.30.17 — public beta (2026-12-07)

- **⌃Tab switches tabs in the order you last used them on Mac.** A quick Control-Tab goes back to the previous tab, and pressing it again returns. Hold Control and press Tab again, or keep holding for a moment, to see your tabs most recent first: Tab, Shift-Tab and the arrow keys move, letting go of Control switches, and Escape cancels. Tabs you haven't opened since Oriv started follow in sidebar order. To keep the old behaviour, choose Sidebar order in Settings → General → Sidebar and gestures → Control-Tab order. ⌘⇧] and ⌘⇧[ still follow sidebar order. See [keyboard shortcuts](../keyboard-shortcuts.md#ctrltab-mac).

## 0.30.16 — public beta (2026-12-07)

- **⌘T opens a command bar on Mac.** ⌘T, and the sidebar's new-tab button, now open a floating bar instead of a blank tab, and Esc closes it without leaving a tab behind. It lists your recent tabs straight away. Type to find open tabs, bookmarks, history and Oriv's own commands, such as Reopen Closed Tab, Read Page Text, Copy Link, Downloads, Clear Browsing Data or switching profile, to go to an address, or to search. Press Tab after a site keyword, such as yt, wiki, gh or maps, to search that site. Return opens the selected item, and ⌘Return opens it in a background tab. In a private window the bar stays private and shows no history or bookmarks. Open Start Page is a command in the bar. See [keyboard shortcuts](../keyboard-shortcuts.md#command-bar-mac).

## 0.30.15 — public beta (2026-12-06)

- **Each Mac profile has its own look.** Settings → Appearance → Look, and the Profiles editor, now set each profile's window style (Glass or Flat), its color (13 colors, the profile's own color, or any color you pick), an optional second color the window blends into, and how see-through it is. Low see-through settings lighten the sidebar glass; higher ones let your blurred desktop show through the window. A live preview shows the result. Custom colors keep text as readable as the built-in ones. Your old Glass opacity setting carries over, and Black, Reduce Transparency and Increase Contrast still use an opaque window. See [appearance](../appearance.md#mac-profile-look).

## 0.30.14 — public beta (2026-12-06)

- **Profiles show as emoji tiles on Mac.** The row of profiles at the bottom of the sidebar now shows each profile's emoji in full colour, in a larger tile, with the current profile on a rounded square. Click one to switch. The profile icon picker opens on a grid of emoji, with Oriv's symbols below, and a new profile starts with an emoji no other profile uses. See [profiles](../profiles.md).

## 0.30.13 — public beta (2026-12-06)

- **Find in Page on Mac works like Safari and Chrome.** Every match is highlighted as you type, the current one stands out, and the find bar shows where you are, as in "3 of 12". Typing more of a word stays on the match you're at. Return and Shift-Return, or ⌘G and ⇧⌘G, go to the next and previous match, and ⌘E finds the text you've selected. Escape closes the find bar and removes the highlights, from the find field or from the page (unless the page uses Escape itself), and ⌘F brings back your last search with its text selected. See [keyboard shortcuts](../keyboard-shortcuts.md).

## 0.30.12 — public beta (2026-12-06)

- **Web Inspector inside Oriv on Mac.** While **Allow Web Inspector** is on (Settings → General → Developer), the Develop menu adds Show Web Inspector (⌥⌘I), Show JavaScript Console (⌥⌘C) and Start Element Selection (⇧⌘C), and right-clicking a page offers Inspect Element. The inspector opens in its own window for the selected tab and closes with it. Private tabs are never inspectable. It uses WebKit interfaces Apple doesn't publish, so if a macOS update removes them, Oriv hides these items and Safari's Develop menu still works. See [privacy](../privacy.md#developer-tools).

## 0.30.11 — public beta (2026-12-05)

- **Closing a tab goes back to the page it came from.** If you open a link in a new tab, or switch straight to a tab a page opened in the background, closing it returns you to that page, and on up through a chain of links. If you visited another tab first, Oriv selects the neighbouring tab as before.
- **Close Other Tabs and Close Tabs to the Right ask less on Mac.** They close straight away unless something couldn't be reopened: a page with text you typed and haven't sent, more than one private tab, or more tabs than Recently Closed keeps (20). The items are dimmed when there's nothing to close.
- **Closing a private tab on iPhone no longer asks,** unless it holds text you typed and haven't sent. Closing several private tabs at once, and Close All, still ask.

## 0.30.10 — public beta (2026-12-04)

- **Links open next to their page.** A tab you open from a page, with Open in New Tab, Open in Background, ⌘-click, a link that opens a new window, or Duplicate, now goes right after that page instead of at the end. Links opened one after another stay in the order you opened them. New Tab still adds a tab at the end.
- **Fewer close confirmations on Mac.** Oriv now asks before closing a tab only while the page holds text you typed and haven't sent, such as a comment, an email or a filled-in form. Search boxes, filters, passwords, checkboxes and menus no longer trigger it, and once the text is sent, deleted or cleared by the site, the tab closes without asking. Quitting Oriv follows the same rule.

## 0.30.9 — public beta (2026-12-04)

- **Inspect Oriv's pages with Safari's Web Inspector.** Turn on **Allow Web Inspector** in Settings → General → Developer on Mac, or Settings → Developer on iPhone, and Safari's Develop menu can inspect pages open in Oriv: on the same Mac, or on a Mac your iPhone is connected to. It's off by default, applies to every profile on the device and is never synced. Private tabs are never inspectable. See [privacy](../privacy.md#developer-tools).
- **A Develop menu on Mac.** While Allow Web Inspector is on, the Develop menu offers Show Page Source (⌥⌘U), Empty Caches (⌥⌘E), Disable JavaScript and User Agent. Each applies to the selected tab until you close it.
- **On iPhone,** the page menu adds Request Desktop Website, and View Page Source while Allow Web Inspector is on.

## 0.30.8 — public beta (2026-12-03)

- **Handoff works between your devices.** Pages you open on your Mac or iPhone now appear on your other devices in released builds, and a page handed off while Oriv is still confirming your iCloud account opens as soon as it's confirmed.
- **Downloads saved to another disk.** Oriv can now save a download to a folder on a different disk, such as an external drive. If it still can't save there, it keeps the file and asks where to save it, and the file keeps its downloaded-from-the-internet warning.
- **Site icons come only from the site you're on.** Oriv no longer loads a page's icon from another site, so icons can't be used to reach trackers your blocking settings would stop. See [privacy](../privacy.md).
- **Fixes:**
  - Addresses on your local network, such as 192.168.1.1 or nas.local, open over http, as routers and other local devices expect, instead of failing over https.
  - Pages that take a while to load are now recorded in History.
  - Clearing website data while Oriv is still clearing earlier data now waits and clears it, instead of doing nothing.
  - If Strict blocking can't prepare its list of disguised trackers, it tries again later instead of staying without it until you restart Oriv.
  - On iPhone, files left from private downloads are removed when Oriv next opens.

## 0.30.7 — public beta (2026-12-03)

- **Failed downloads can be resumed or retried.** A download that stops partway shows Resume in Downloads, even after you close the tab it came from. If the server can't continue it, Retry starts it again and saves it to the same place.
- **Downloads continue after a network drop.** When the connection fails during a download, Oriv resumes it on its own a few seconds later, and if you're offline, it waits until you're back online. A download you pause yourself stays paused.
- **Downloads continue after you quit.** Quitting Oriv pauses downloads in progress, and they continue when you next open it. If Oriv can no longer save to the folder you chose, the finished download asks where to save it. Private downloads stop when you quit and leave nothing behind.
- **On iPhone,** Downloads also shows Resume and Retry for downloads that stopped, and downloads interrupted while Oriv was in the background continue when you return to it.

## 0.30.6 — public beta (2026-12-02)

- **The downloads icon shows progress.** While files download, a ring around the icon in the sidebar and toolbar fills as they progress, and a checkmark shows briefly when the last one is saved. With Reduce Motion, the icon changes without moving.
- **More profile icons, including emoji.** Choose from 45 symbols, or type or pick any emoji, in Profiles. The sidebar shows each profile's icon in its color instead of a dot. Older versions of Oriv, and devices not yet updated, keep showing the profile's previous symbol.
- **Fixes:**
  - Oriv no longer quits when a link downloads a file such as a PDF, or when you change a site's privacy settings. Changing cookie-consent or YouTube protection for a page also no longer switches off Oriv's other page features in that tab, such as password field detection.
  - Returning to a tab, with a shortcut, by clicking it or after closing another tab, gives its page keyboard focus again, so you can keep typing in the field you were using.
  - The tab list's scroll bar is thinner and sits in the sidebar's margin, so it no longer covers tab titles or close buttons.

## 0.30.5 — public beta (2026-12-02)

- **Oriv Pulse shows which site each Oriv process is running.** While Oriv Pulse is open on the same Mac, its "Oriv Web Content" processes are labelled with their sites, such as github.com, so you can see which tab is using CPU or memory. Private tabs are never included, and nothing leaves your Mac. See [privacy](../privacy.md#oriv-pulse-mac).
- **Release notes in the update window.** When an update is available, Oriv shows what's new in it instead of loading its GitHub page.

## 0.30.4 — public beta (2026-11-30)

- **A cleaner Settings window.** Rows in every section are separated by thin dividers, as in System Settings.
- **Sync** shows its status with an icon and Sync Now on one row, the switches read "Sync this Mac" and "Allow Handoff", and the device name has an inline Save button.
- **Privacy** groups Block YouTube ads and Skip ads that still start with ad blocking, which they need, and explains when they're unavailable.
- **Profiles** labels the name field and keeps Save Changes disabled until you change something.
- **Fixes:**
  - Glass opacity is now disabled in Black, where the sidebar is always solid, instead of appearing to change it.
  - The description of Skip ads that still start now says what it does: it presses YouTube's Skip Ad button.

## 0.30.3 — public beta (2026-11-30)

- **Relaunch to Update has its own row.** When an update is ready, a full-width "Relaunch to Update" row appears just above the sidebar's bottom bar, showing the new version, instead of a squeezed button inside it. In the collapsed sidebar it stays an icon.

## 0.30.2 — public beta (2026-11-30)

- **Updates install themselves, like other browsers.** Oriv checks oriv.dev about once a day, downloads a new version in the background and installs it the next time you quit. You can turn either part off in Settings → About → Updates.
- **Relaunch to Update.** When an update is ready, an Update button appears at the bottom of the sidebar (and in the Oriv menu). It relaunches Oriv on the new version and reopens all your tabs, even if Oriv is set not to restore tabs at launch.
- Oriv 0.30.0 asks once, at its second launch, whether to check for updates automatically. Choose to check, and it offers this update; from 0.30.2 on, updates arrive on their own.

## 0.30.1 — public beta (2026-11-30)

- **Pinned tabs stay put.** Pinned tiles no longer have a close button, and their menu has no Close Tab, so a stray click can't remove one. ⌘W on a pinned tab takes you back to your last tab and keeps the pin. To remove a pin, unpin it (from its menu, or by dragging it into Tabs), then close it like any tab.
- **Find in page floats over the page.** The find bar no longer pushes the page down when it opens or closes.
- **Fixes:**
  - Closing find, clearing its query or switching tabs no longer leaves the last match highlighted.
  - The toolbar takes on the colour of a site's pinned header before you scroll, including web apps such as Zoho Workplace whose header sits above a scrolling pane.

## 0.30.0 — first public beta (2026-11-27)

- **A new Mac design.** A floating window frame, a Liquid Glass toolbar and a refined sidebar. The address bar opens grouped glass suggestions, and there's a new "Where to?" start page.
- **Private windows** have their own Amethyst Dusk appearance, and links opened privately from other apps get a bar for moving the page to a profile.
- **Motion:** the address bar moves between the start page and the toolbar in one frame, pages show a loading ring, and Reduce Motion is respected throughout.
- **Automatic updates** for the Mac public beta through Sparkle. Oriv asks before it first checks.
- **Fixes:**
  - The Settings window no longer freezes on heavy panes.
  - Switching tabs or profiles no longer jumps.
  - The selected tab keeps the right colour after a profile swipe.
  - Address suggestions no longer flicker while you type.
  - Two-tone site icons show as drawn.
  - Closing a tab stops its audio and video.
  - YouTube's seek keys no longer trigger the alert sound.

## 0.29.0 (2026-11-24)

- Drag and drop in the Mac sidebar is smooth across tab rows, pinned tabs and the collapsed rail, and dropped tabs animate into place.
- The Mac sidebar gains Chromatic Glass styling with adaptive favicons.
- Positional pinning is back in the Mac sidebar, and the keyboard highlight stays put while search results update.
- Address bar polish on Mac: clicking the capsule's padding focuses the field, and the placeholder stays readable in every appearance.
- Fixes: the Browser Actions menu keeps its full click area, rail search results follow the selected glass level, and pressed sidebar controls stay readable over bright glass.

## 0.28.0 (2026-11-24)

- The Mac sidebar is now a resizable, floating glass panel with its own window backdrop.
- Pinned Mac tabs appear as compact favicon tiles, and the active-tab marker is back.
- Selected sidebar tabs use a clear glass selection pill.
- The Mac Settings window uses a Liquid Glass material with more open grouping and spacing.
- Mac tab search is unified and scoped, glass controls are refined, and keyboard handling is fixed.

## 0.27.0 (2026-11-23)

- Design system v2 now covers Mac browsing and Settings screens and the iPhone browser. Buttons, popovers, sheets, notices, badges, search fields and tiles share one look.
- The Mac Tab Overview is gone. Sidebar tab search remains.
- iPhone: native search in the tab grid, a tab search button in the toolbar, address suggestions anchored to the keyboard bar, and separate controls for tab modes.
- Site Privacy fits its content and keeps keyboard focus, and loading button labels no longer overlap the spinner.
- Fixed tab grid cards showing the wrong content after switching between normal and private browsing.

## 0.26.0 (2026-11-23)

- Foundations for design system v2, plus clearer sidebar glass.
- Interface text is now in US English, and status messages and wording are clearer.
- When a navigation is refused, Oriv keeps its address so you can retry it.

## 0.25.0 (2026-11-23)

- Mac suspends idle background tabs and reclaims their memory.
- Closing or unloading a tab releases its memory, including web views and password-field handlers.
- One-click Apple Passwords on Mac: focused login fields open the Apple Passwords menu through WebKit's field menu.

## 0.24.0 (2026-11-23)

- Clearer sidebar glass, with text that keeps its contrast.
- Each profile can have its own Mac sidebar colour.
- Browser popovers keep keyboard focus within themselves.
- Accessibility fixes in the browser and Settings.

## 0.23.0 (2026-11-22)

- Switching profiles is smooth because the window is no longer rebuilt. Oriv now swaps the browser contents in place and saves the switch in the background.

## 0.22.0 (2026-11-21)

- Forget This Site removes a site's website data, cookies, history, suggestions and cached icons and snapshots from the current profile. Bookmarks are kept. See [privacy](../privacy.md#forget-this-site).
- Strict mode blocks trackers that hide behind CNAME records.

## 0.21.3 (2026-11-21)

- Switching profiles no longer moves focus into the address bar.

## 0.21.2 (2026-11-21)

- Profile swiping works with real Mac trackpads.

## 0.21.1 (2026-11-20)

- Profile swipes are more reliable and follow natural gestures.
- Fixed a crash during window setup.
- The native Settings toolbar is restored, and the selection in Library is easier to read.

## 0.21.0 (2026-11-20)

- Profile dots in the sidebar, and keyboard shortcuts for switching profiles on Mac.
- Swipe with two fingers to switch profiles, with an animated transition.

## 0.20.0 (2026-11-20)

- New Graphite theme for browser chrome, start pages, Settings and iPhone controls. It follows the system accent colour.
- YouTube ad blocking, using a bundled filter that runs only on YouTube.
- Oriv rejects known cookie banners automatically, and link cleaning unwraps known tracking redirects and strips more parameters.
- Additional profiles can be permanently deleted, and inactive iPhone profiles no longer trigger downloads or app prompts.
- The expanded Mac sidebar is narrower, and the Mac shortcuts for a private tab and a private window have swapped.

## 0.19.0 (2026-11-20)

- Dedicated private windows on Mac.
- Each newly opened private tab gets its own isolated website data.
- Muting a Mac tab now also silences Web Audio.
- A setting for the Mac sidebar's glass opacity.
- The iPhone page menu is grouped by how often each action is used.

## 0.18.0 (2026-11-20)

- Start pages on Mac and iPhone show bookmarks and frequently visited sites, with one tile per site.
- Tab list polish: duplicate titles show the site's host, and the native tab menu gains page and audio actions.
- The Mac sidebar and native controls mirror correctly in right-to-left languages.
- Smoother iPhone tab grid transitions.
- The redundant New Tab toolbar button is gone, the window buttons sit inside the collapsed rail, and GitHub favicons load more reliably.

## 0.17.1 (2026-11-19)

- `data:` addresses typed into the address bar or opened from bookmarks load on Mac and iPhone. Pages can no longer open them as blank pop-up tabs.

## 0.17.0 (2026-11-19)

- The Mac sidebar's tab list is rebuilt on a native AppKit collection.
- Sidebar rows keep their layout when the window resizes, and keyboard focus and section reveals work again.
- Fixed the iPhone tab grid when tabs are deleted on iOS 27.

## 0.16.0 (2026-11-19)

- Browsing history is stored per profile and can be searched.
- Site icons are fetched with WebKit's identity over an anonymous connection.
- Files served as attachments now download on Mac and iPhone instead of opening.
- Empty tabs match the window's current appearance. Mac history paging buttons work independently.

## 0.15.5 (2026-11-19)

- No user-facing changes. The Mac and iPhone apps now share their app resources.

## 0.15.4 (2026-11-19)

- Focus rings on Mac appear only during keyboard navigation.

## 0.15.3 (2026-11-19)

- Fixes for the Mac sidebar and the tab snapshot shown when switching tabs.
- The selected tab keeps keyboard focus when the sidebar rail updates, and focus is no longer clipped with legacy scroll bars.

## 0.15.2 (2026-11-18)

- The glass sidebar sits flush with the window edges, and the window buttons sit in the rail header.
- Only one focus cue appears, and only during keyboard navigation.

## 0.15.1 (2026-11-18)

- The Mac sidebar and toolbar match the approved design: sidebar material, favicons, profile header, tab rows and rail.

## 0.15.0 (2026-11-18)

- A Safari-like Liquid Glass sidebar on Mac, with a grid of pinned tabs, a favicon rail and separate Tabs and Private sections.
- Search Tabs (Shift-Command-A).
- Private tabs can't be pinned.

## 0.14.0 (2026-11-18)

- Switching tabs is smoother.
- Keyboard shortcuts to cycle through tabs, plus a hard reload.
- Site favicons, and address completion from local history and bookmarks.

## 0.13.1 (2026-11-17)

- The Browser Actions menu on Mac is a native pull-down that responds reliably to clicks.

## 0.13.0 (2026-11-17)

- Continuity between devices updates faster and more reliably.
- Better tab recovery, and Mac reclaims memory from eligible background tabs.
- Private windows opened from other apps appear reliably.

## 0.12.5 (2026-11-16)

- On iPhone, the All Tabs button uses the same transition as swiping up on the address bar.

## 0.12.4 (2026-11-15)

- Swipe-to-close in iPhone All Tabs is smooth and visible, and the remaining cards animate into place.

## 0.12.3 (2026-11-15)

- The top bar's colour changes smoothly when you swipe between tabs and when pages change.

## 0.12.2 (2026-11-15)

- Tab-swipe fixes on iPhone.
- The prompt for upgrading a site to HTTPS appears once per exact host.
- Tab snapshots use less memory.

## 0.12.1 (2026-11-13)

- iPhone gestures are polished, and live pages stay stable during tab overview transitions.

## 0.12.0 (2026-11-11)

- The Mac sidebar is now a full-height window column.
- Privacy features: link cleaning, EasyList and EasyPrivacy filtering, a per-site shield, HTTPS upgrades, cookie-banner hiding and Global Privacy Control.

## 0.11.0 (2026-11-11)

- In full screen, the toolbar matches the window.
- Safari-style tab transitions on iPhone.
- Closing a normal tab no longer asks for confirmation.
- Page colour applies instantly.

## 0.10.1 (2026-11-10)

- Scrolling on Mac no longer starts editing the address.
- The top bar's colour stays steady while you scroll.

## 0.10.0 (2026-11-10)

- An iOS 27-style address bar on iPhone, with tab gestures, refresh and contextual actions.
- Native Find in page.

## 0.9.0 (2026-11-10)

- Like Safari 26, the toolbar takes its colour from the page's pinned header or background.
- On iPhone, the glass bar adapts to the page, and content scrolls beneath the glass.

## 0.8.0 (2026-11-10)

- Liquid Glass toolbar and bottom bar that blend with the page.

## 0.7.0 (2026-11-09)

- Links from other apps can be opened privately.
- Open on iPhone and Open on Mac.
- Fewer session saves, history titles that update when a page's title arrives late, ranked address suggestions, and recovery after a web content crash.
- Shared design tokens, consistent rows and empty states, and support for Reduce Motion and Reduce Transparency.

## 0.6.0 (2026-11-09)

- The first iPhone app, alongside visual polish for the Mac browser.
- Profiles, and opt-in continuity between devices.
- Oriv is now browser-only: the contextual workspace from 0.4.0 has been removed.

## 0.5.0 (2026-10-25)

- A new design system, shared across the browser, start page, Workspace, Library and Settings.
- The new-tab page continues from saved items and next actions, and private new tabs show no normal suggestions.
- Guidance for Apple Passwords AutoFill, without Oriv handling credentials itself.

Full notes: [0.5.0](0.5.0.md).

## 0.4.0 (2026-10-25)

- A contextual workspace: save a page with a purpose note, then add notes, actions, due dates and reminders.
- A Workspace window with search, Today, Upcoming and Waiting lists, Archive and recoverable Trash.
- Existing bookmarks were migrated, and Apple Passwords can be opened from Library and Settings.

Full notes: [0.4.0](0.4.0.md).

## 0.3.0 (2026-10-25)

- Ad blocking with Off, Balanced and Strict modes, plus per-site exceptions.
- Full screen from a normal window, including YouTube, was verified to work without code changes.

Full notes: [0.3.0](0.3.0.md).

## 0.2.0 (2026-10-25)

- YouTube live chat works.
- Video and chat fill the screen correctly in full screen.
- The app is named Oriv, with its kolam-inspired icon.

Full notes: [0.2.0](0.2.0.md).
