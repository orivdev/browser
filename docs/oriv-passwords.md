# Oriv Passwords

Oriv's own password manager. It fills, saves and suggests strong passwords inside Oriv, syncs through your iCloud when available, and is designed so AI agents can sign in for you without ever seeing a password. Apple Passwords AutoFill ([passwords.md](passwords.md)) keeps working alongside it.

Status: **stages 1–4, shipped on Mac and iPhone** (agent access on Mac, as a beta). Turn it on in **Settings → Passwords → Save and fill passwords with Oriv** on each device. It's off by default.

## Using it on Mac

1. Open **Settings → Passwords** and turn on **Save and fill passwords with Oriv**. On a Mac signed in to iCloud, Oriv shows a **recovery key** until you say that you've saved it. Keep it somewhere safe; your other Apple devices unlock the passwords on their own, and the key is only for when you've lost all of them.
2. **Sign in to a website as usual.** After you send the form, a card at the top right of the page asks **Save this password?** Choose **Save**, **Not Now**, or **Never for This Website**. If the account is already saved with a different password, it asks **Update saved password?** instead. Oriv asks once the page stops asking for a password, so a mistyped one isn't offered. Two-step sign-ins, where the username and password are on separate pages, are saved as one login.
3. **Next time, click the username or password field.** A list of your saved logins for that site appears under the field. Pick one with the mouse, or with the arrow keys and Return, then confirm with Touch ID or your Mac password. One check covers 55 seconds of fills. When the password is on a second page, the login you picked is selected there; press Return to fill it.
4. **Creating an account?** Click the new-password field and choose **Use Strong Password**. Oriv fills it (and the confirm field) and saves the login right away, so it isn't lost if the page fails. It picks up the username when you send the form. **Changing a password** works the same way, but the saved password stays in use until you choose **Update**. If you miss that prompt, the login shows **Did this password change?** with the new password kept safe.
5. The toolbar key, the key inside the field and **⌥⇧⌘P** open the same list. When Oriv has nothing saved for the site, they hand over to Apple Passwords as before.

### The Passwords window

Open it from **Library → Passwords…**, **Settings → Passwords → Open Passwords…**, or **Open Passwords…** at the bottom of the suggestion list. It shows nothing until you unlock it with Touch ID or your Mac password, and locks again when you close it, click the lock, the screen locks, the Mac sleeps, or Oriv has been in the background for 5 minutes.

- **Find a login** with the search field (⌘F); it matches titles, user names and websites. Site icons come only from Oriv's local cache, so opening the window never contacts the sites.
- **See a password** by clicking the dots or the eye. It hides after 55 seconds or when the window loses focus. Showing or copying a password asks for Touch ID again if the last check was more than 55 seconds ago. Copied passwords and codes stay on this Mac (no Universal Clipboard), are marked so clipboard managers that honor it skip them, and are cleared after 90 seconds or when Oriv quits, unless you’ve copied something else.
- **Edit** a login's title, user name, password, websites and notes, or a secure note. **Suggest Strong Password** fills a new one; the replaced password moves to the login's **Password history**, which shows each old password after Touch ID. **Clear History…** there removes the old ones from every device.
- **Sort** by title, website, recently changed or recently added, with the arrows beside the search field.
- **Share** a login with someone nearby, with the QR code button beside **Edit** (see below).
- **Add** a password or secure note with **+** or ⌘N.
- **Verification codes:** edit a login, then scan the site's QR code from the open page or a picture, or paste its setup key or `otpauth://` link into **Verification Code**. The login then shows its current code with the seconds left, and a copy button. On the site, click the code field and pick **Verification Code** in the list under it; Oriv fills it after Touch ID, including sites that split the code into one box per digit. A login can hold only a verification code, with no password.
- **Codes** (above the list) shows every login that has a verification code, with the current code, the time it has left and a copy button.
- **Delete** moves an item to Recently Deleted for 30 days, with **Undo** for a few seconds.
- **Security** (above the list) shows logins whose password is weak, used on more than one login, or, once you turn on **Detect compromised passwords**, found in a known data leak. Each login's details explain the warning, with **Change Password on Website** (the site's `/.well-known/change-password` page, opened in Oriv) and **Hide Warning**. The shield button in the Security header goes back to the overview and the leak check switch.
- **Recently Deleted** (above the list, while it has items) shows each item and how many days it has left, with **Recover**, **Delete Now…** and **Delete All…**. Delete Now removes the item here. If another device recovers an item and deletes it again while a question is open, that newer deletion stays. The next sync removes it from iCloud, even if you quit first. ⌘[ goes back to all passwords.

**In the menu bar:** turn on **Settings → Passwords → Show in the menu bar** to find a login from any app while Oriv is running, and copy its user name, password or code. Logins for the page in front in Oriv come first. It asks for Touch ID. When the Passwords window is closed, the menu locks a minute after you close it.

The bottom of the list shows the iCloud sync state. If an item is too large for iCloud, Oriv tells you how many stayed on this device. Other items still sync. Settings → Passwords keeps the on/off switch, the sync state and the **Never** list, with buttons to open the window or import.

### Sharing a login with someone nearby

Choose **Share with Someone Nearby…** on a login and confirm with Touch ID or Face ID if asked. Oriv shows a QR code. On their iPhone, the other person opens Oriv Passwords, chooses **+ → Login from Someone Nearby…**, scans it, and saves it after checking what it holds. The code goes from one screen to the other's camera, so nothing is sent over a network and no file is left behind.

The code holds the title, websites, user name and password. Verification codes are included only if you turn that on; notes and passkeys never are. It hides after a minute. Anyone who photographs it has the password, so show it only to the person it's for. Their copy is separate: later changes aren't shared.

### Adding codes and moving from another authenticator app

Choose **+ → Verification Codes…** in the Passwords window, or **+** in **Codes** on iPhone.

- **Scan a QR code.** On iPhone, use the camera or choose pictures. On Mac, scan the page open in Oriv, or choose or drop pictures.
- **Click a setup link.** When WebKit reports a setup link activation, Oriv opens the review. Unlock Passwords if asked. Oriv also accepts these links from other apps; choose it in **AutoFill & Passwords → Set Up Codes In** in the system's settings.
- **Google Authenticator:** open its menu, choose **Transfer accounts → Export accounts**, and scan each QR code it shows. If it's on the same iPhone, take screenshots and choose them. Oriv says how many QR codes are left.
- **Microsoft Authenticator** has no way to export codes, so no app can import them. On iPhone, choose a login without a code from the list and open its website to set up a new code. On Mac, open each website yourself and choose **Scan Current Page** when the new QR code appears. Passwords once kept in Microsoft Authenticator are in Microsoft Edge, which exports them as CSV.

Nothing is saved until you review it. Check the suggested login for each code. Oriv skips saved codes and looks for a single match by website and user name. It can also suggest the only login on a site if the page sent the code or a user name is missing. If there’s no clear match, it suggests a new login. Change any of them, or choose **Don't add**. Oriv never replaces a login's current code unless you pick that login yourself. Codes Oriv can't make (counter-based ones, for example) are counted and left out. Delete screenshots of the QR codes afterwards, because anyone who has one can make your codes.

### Importing

Choose **+ → Import…** (⇧⌘I) or **Settings → Passwords → Import…**, then a file exported from:

| From | Export |
| --- | --- |
| Apple Passwords | File → Export All Passwords to File (CSV) |
| Chrome, Edge, Brave | Password Manager → Settings → Export passwords (CSV) |
| Firefox | Passwords → ⋯ → Export Passwords (CSV) |
| Bitwarden | Tools → Export vault, as CSV or JSON. Encrypted exports aren't supported. |

**No file needed:** in Apple Passwords, choose **File → Export Data to Another App**, pick your passwords, then choose **Oriv**. Other password managers that support Credential Exchange (Bitwarden, 1Password, Dashlane) have the same option. Oriv opens the Passwords window. Unlock it if asked. The review is the same as for a file import. Passkeys and verification codes come along with their logins. Cards and other kinds Oriv Passwords can't hold yet are counted and left behind.

**Moving to another password manager:** the **Export to Another App…** button in the Passwords window's toolbar sends all your logins, secure notes, verification codes and passkeys to the app you pick, after Touch ID. Items in Recently Deleted stay behind, and no file is created.

Other CSV files with a password column also work. Oriv reads the file on the Mac and shows what it found before saving anything: new logins and notes, items already saved, codes to add, new passkeys and passwords that differ. For different passwords, choose **Keep saved passwords** (the default) or **Use imported passwords**, which moves the saved ones into each login's history. A row without a password never replaces a saved one. A verification code that differs from the saved one is left out, and the review says so. A saved login that changes after the review stays as it is. Locking Passwords stops the import, and quitting asks first. When something wasn't imported, Oriv says so and doesn't offer to delete the export. If Oriv can't save everything, it says how many changes it saved, and importing again adds only the rest. Verification codes come in with their login (Apple Passwords' `OTPAuth` column and Bitwarden's `totp`), and fill in saved logins that don't have one yet. Cards and identities, logins only for apps, and codes Oriv can't read aren't imported; the summary counts them. Afterwards, **Move Export File to Trash** removes the unencrypted export.

### Safari and other apps

Oriv can also fill your passwords outside Oriv, like Apple Passwords does.

1. In Oriv, open **Settings → Passwords** and choose **Turn On…** next to **Use in Safari and other apps**. macOS asks to allow Oriv; you can also turn it on in **System Settings → General → AutoFill & Passwords**.
2. **Click a login field in Safari or an app.** Your Oriv logins for that website appear in its passwords menu. Pick one and confirm with Touch ID or your Mac password. Every fill asks.
3. **Choose Oriv Passwords…** in that menu to see all your logins, with the website's at the top. A login saved for a different website asks before it fills.
4. **Verification code fields** offer your Oriv codes for the website the same way, labeled with the login's name.
5. **Passkeys:** when a website in Safari or an app offers to create a passkey, choose Oriv Passwords to keep it. Oriv asks for Touch ID, saves it and syncs it to your other devices. Next time, pick it in the website's sign-in sheet. A passkey shows in its login's details in the Passwords window, where **Edit → Remove Passkey** deletes it everywhere.

Oriv sends macOS an opaque record ID for each suggestion. For logins it sends the website and user name, for codes the website and label, and for passkeys the relying party, user name, credential ID and user handle. Suggestions contain no passwords, code secrets or private keys. The AutoFill extension reads the vault but never changes it, and fills nothing while Oriv Passwords is off in Oriv. Development builds signed without a team can't offer the extension.

### What the form script sees

Oriv Passwords runs a script in its own isolated world on each page, separate from the page's scripts, which can't call it or read what it sends. Only while Oriv Passwords is on, it reports which login field has focus and where it is, and, when a form is sent from a regular tab, the username and password typed into it, so Oriv can offer to save them. For up to 2 minutes, Oriv checks whether the page still asks for a password. If a new page asks again, the sign-in failed and Oriv forgets it. A new account counts as done once the sign-up form is gone, even if the site then asks you to sign in. Oriv drops a pending save prompt when you answer it or after 10 minutes. It remembers a first-page user name for up to 5 minutes. Closing the tab clears both. Private tabs get a copy that never reports what was typed: they can fill, but never save. The script has no network, storage or clipboard access, and it fills only a frame whose origin matches the login, checked by WebKit and again by the script just before it writes. `scripts/check-password-fields.py` scans source for specific API names, message handlers and private-tab capture guards. It doesn’t run WebKit or check frame origins.

### Known limits in this stage

- If Oriv can’t measure a field, for example in a frame from another site, the Mac list won’t open automatically. Use the toolbar key to open it at the top of the page.
- Inside Oriv's own tabs, websites can't use Oriv's passkeys yet: WebKit lets a browser handle passkeys only with an entitlement Apple hasn't granted Oriv. Safari and other apps can use them now.
- The **Never** list stays on each device; it doesn't sync.
- If iCloud refuses Oriv Passwords' records, for example in a build without iCloud, Oriv keeps passwords on the device and says sync isn't available yet. It uploads them once sync works.
- If two Macs each start a vault while neither can reach iCloud, the second one to sync keeps its passwords but doesn't sync, and says so. Merging them comes later.
- In Safari and other apps, macOS and iOS match Oriv's suggestions by website name only, so it may offer a login saved over HTTPS on the same site's plain HTTP page. Inside Oriv, such logins are never offered on HTTP.

## Using it on iPhone

1. Open **Settings → Passwords** and turn on **Save and fill passwords with Oriv**. If this is the first Apple device with Oriv Passwords, Oriv shows the **recovery key** until you say that you've saved it; otherwise the iPhone picks up the passwords from iCloud on its own.
2. **Sign in as usual.** After you send the form, a card above the keyboard or at the bottom of the screen asks **Save this password?** Choose **Save**, **Not Now** (or swipe the card down), or **Never for This Website**.
3. **Next time, tap the username or password field.** Your saved logins for the site appear in a strip above the keyboard, in place of Oriv's toolbar. Tap one and confirm with Face ID or your passcode. One check covers 55 seconds of fills. Typing in the field or tapping **✕** hides the strip.
4. **Creating an account?** Tap the new-password field and choose **Use Strong Password** in the strip. Oriv fills it and saves the login right away. Private tabs don't offer it, because they never save.
5. **Passwords…** in the strip opens your passwords with the site's logins at the top; tap one to fill the field you were in. Apple Passwords AutoFill still works through the key in iOS's own keyboard bar.

### The Passwords screen

Open it from **Library → Passwords**, **Settings → Passwords**, or **Passwords…** above the keyboard. It asks for Face ID as it opens, hides its contents while you switch apps, and locks when Oriv goes to the background or you tap the lock.

- **Search** matches titles, user names and websites. Lists of 30 items or more get letter sections.
- **Tap a login** to see its details. Tap the dots to show the password; it hides again after 55 seconds. Copied passwords stay on this iPhone (no Universal Clipboard) and are cleared from the clipboard after 90 seconds.
- **Swipe** a login to copy its password or delete it; touch and hold for Copy User Name, Edit and the rest. Deleting moves it to Recently Deleted with **Undo**.
- **Edit**, **+** (new password or secure note) and **Import…** work as on the Mac. Import reads a CSV or JSON file from Files.
- **Verification codes** work as on the Mac: choose **Scan QR Code** while editing a login and use the camera, a picture or the open page, or paste the setup key or link. Then tap the code to copy it, and pick **Verification Code** above the keyboard on the site's code field.
- **Sort** from **⋯**. **Share with Someone Nearby…** is in a login's details and its touch-and-hold menu; **+ → Login from Someone Nearby…** takes one in.
- **Codes**, at the top of the list, shows every verification code. Tap one to copy it, or **ⓘ** for the login.
- **Security** and **Recently Deleted** sit at the top of the list and work as on the Mac. In Recently Deleted, swipe right to recover, swipe left to delete now, or tap an item for both.

The bottom of the list shows the iCloud sync state, including any items too large to sync. The **Never** list is in **Settings → Passwords → Never saved**, and stays on this iPhone.

To import without a file, choose **Export Data to Another App** in Apple Passwords (or another password manager that supports it) and pick **Oriv**. Unlock Passwords if asked, then review the import. To move your passwords out, tap **⋯ → Export to Another App…** on the Passwords screen.

### Safari and other apps

Oriv can also fill your passwords outside Oriv, like Apple Passwords does.

1. In Oriv, open **Settings → Passwords** and tap **Turn On** next to **Use in Other Apps**. iOS asks to allow Oriv; you can also turn it on in the iPhone's **Settings → General → AutoFill & Passwords**.
2. **In Safari or an app, tap a login field.** Your Oriv logins for that website appear above the keyboard. Tap one and confirm with Face ID, Touch ID or your passcode. Every fill asks.
3. **Tap the key** above the keyboard and choose **Oriv** to see all your logins, with the website's at the top. A login saved for a different website asks before it fills.
4. **Verification code fields** offer your Oriv codes for the website above the keyboard too.
5. **Passkeys** work as on the Mac: choose Oriv Passwords when a website or app offers to create one, and pick it in the sign-in sheet later. Each one asks for Face ID.

Oriv sends iOS an opaque record ID for each suggestion. For logins it sends the website and user name, for codes the website and label, and for passkeys the relying party, user name, credential ID and user handle. Suggestions contain no passwords, code secrets or private keys. The AutoFill extension reads the vault but never changes it, and fills nothing while Oriv Passwords is off in Oriv.

## Rules

1. **You control who can use a password.** Lists and menus show titles, user names and sites. A check within the last minute lets you view or copy passwords, including old and unconfirmed ones, share a login or fill a matching site. Export asks again. The AutoFill extension gives the chosen login to the system after you confirm. Agents can ask Oriv to fill a site you approved. They never receive the password.
2. **Your data stays in your iCloud.** There's no Oriv server. Items are encrypted on the device before they're stored or synced.
3. **Losing data is worse than a missing feature.** Files that can't be read are kept, never deleted. Replaced passwords go into a history. Deleted items wait 30 days in Recently Deleted.

## How the vault works

| Part | Design |
| --- | --- |
| Items | `VaultItem`: login or secure note, sites, username, password, notes, password history (last 20), a timestamp per field, and the deletion time. Descriptions, debug output and `dump` show `<redacted>` instead of secrets. |
| Encryption | One random 256-bit vault key. Each item is JSON padded to a multiple of 256 bytes and sealed with AES-GCM. The item ID, format and key fingerprint are bound in as associated data, so a record moved to another ID or altered fails to open. A sealed item contains `id`, `format`, `keyID` and `ciphertext`. |
| Recovery key | 128 random bits shown as 28 characters in groups of four (Crockford base32 plus a 10-bit check that catches typos). It wraps a copy of the vault key (HKDF-SHA256, then AES-GCM) that can be stored in iCloud. Typing ignores case, spaces, dashes and O/0, I/L/1 mix-ups. |
| Local storage | One file per item, written atomically. On iPhone, files are protected until first unlock. Signed builds keep the files in an app group container (`<team ID>.dev.oriv.passwords` on Mac, `group.com.santhoshbalaji.oriv.passwords` on iPhone) and the key in the keychain group `<team ID>.dev.oriv.passwords`, which only Oriv and its AutoFill extension can open. At launch, Oriv moves a vault kept in its own container there: the key first, then the files, and only once the key reads back from the shared group. A move cut short finishes on the next launch, and nothing already in the shared place is replaced. Local Debug builds, which have no team, keep Oriv's own container. Turning Oriv Passwords on, and each launch, reads and decrypts them off the main thread. If it's turned off meanwhile, the reading stops and what was read is dropped. Only a launch that makes a new recovery key reads on the main thread, so that the key is shown right away. |
| Site matching | Logins are stored per origin. They're offered on the same host first, then on other hosts of the same registrable site, using the Public Suffix List including its private section: `alice.github.io` never matches `mallory.github.io`. A login saved over HTTPS is never offered on plain HTTP. |
| Edits on two devices | Each field keeps its newest value. An edit gets a later date than the value it replaces, even if the other device’s clock was fast. Ties resolve the same way everywhere. A password that loses goes into the history. Clearing history records a date past the current password and all old entries so a stale copy can’t bring them back. An older edit doesn't undo a newer delete. |
| Strong passwords | 20 characters in three groups of six, such as `kodbyp-3exhuc-Fazhoq`, with one capital and one digit. About 70 bits. |
| Keys | This device keeps the vault key in its keychain (never synced, readable after first unlock). iCloud keeps one copy in an end-to-end encrypted field that only the person's devices can read, and one copy wrapped by the recovery key. Touch ID guards each reveal and fill, not the key, so opening Oriv doesn't ask twice. If two devices set up at once, the first key saved wins and the other adopts it. A recovery key counts only once the person has said that they saved it. If Oriv ends before that, the device that made it makes a new one at the next launch, which replaces the copy in iCloud. The device remembers only a digest of that copy, never the key. Unlocking with a recovery key counts as saving it too. Both count only on the device that made the key: iCloud doesn't say whether anyone has it. If the person used the key on another device but never answered on the first, that first device still makes a new key at its next launch, shows it, and says that the earlier one no longer works. A device whose key differs from iCloud's stops syncing instead of mixing keys. |
| iCloud layout | Private database, Oriv's existing container. Zone `OrivVaultV1` holds items (`OrivVaultItemV1`, field `sealed`) and the recovery copy (`OrivVaultRecoveryV1`) in ordinary fields; it's already ciphertext. Zone `OrivVaultKeyV1` holds only the key (`OrivVaultKeyV1`: end-to-end encrypted field `key`, plus the key's fingerprint in `keyID`). An iCloud encryption reset deletes zones with encrypted fields, so it removes only the key zone: devices that still have the key put it back, and new devices ask for the recovery key. |
| Sync | Downloads changes and merges them field by field, then uploads items whose keyed fingerprint differs from what iCloud last had. That survives quitting between a save and an upload. Uploads carry CloudKit's change tag, so a stale upload turns into a merge rather than an overwrite. A remote deletion removes only items already in Recently Deleted here; anything else is uploaded again. Oriv checks the Apple Account before key setup, recovery and sync. If the account changes, sync pauses and the local key still opens the vault. |
| Incomplete sync | If iCloud fails to send a record, Oriv keeps the other changes and asks for that page again next time. If Oriv can’t read an item, it leaves both copies alone. An item too large for iCloud stays on this device until it fits. Other changes and deletions still sync. |
| Security warnings | Worked out inside the vault, which hands the app only flags: weak (short, common, a keyboard or alphabet run, a repeated piece, or under about 45 bits for its length and character mix), reused (the same password on another active login), and leaked. The leak check is off until the person turns it on. It sends the 5-character SHA-1 prefix of each password, never the password or full hash, to Have I Been Pwned's range API over an ephemeral session with padding on, a few requests at a time, and matches the returned suffixes inside the vault. Results stay in memory while the vault is open; each password is checked once per session. **Hide Warning** syncs with the item. |
| Fields added later | Fields added after 0.30.28, such as hidden warnings and verification codes, live in a separate `additions` map, each with its own date. Oriv 0.30.28 and earlier can still read these items and skip the new fields; if such a version saves its copy without them, the merge keeps the newer device's values. |
| Verification codes | TOTP (RFC 6238): SHA-1, SHA-256 or SHA-512, 6 to 8 digits, a 10 to 120 second period, and a secret of at least 80 bits. Whatever the person pastes is stored as one canonical `otpauth://totp` link in the sealed item; counter-based (HOTP) codes are refused. In-page fills use `Vault.oneTimeCode(_:for:requester:)` with the same site and presence checks as a password. Unlocked details and confirmed AutoFill choices can use the person-only version. With a site grant, an agent can ask Oriv to fill a code without seeing it. The page script fills only digits, at most 10, into the field the person picked or across a row of single-digit boxes, and skips card security codes and postcodes. It finds code fields by `autocomplete="one-time-code"` or by their names and labels. A code with under 3 seconds left isn't filled; Oriv waits for the next one. Codes are worked out on the device from the secret and the clock, with no server. |
| Codes from QR codes and links | `OneTimeCodeCollection` gathers `otpauth://totp` links and Google Authenticator's `otpauth-migration://offline` links, whose data is a base64 protobuf message (no published format; read by a small bounded parser that refuses anything malformed). Pictures are read on the device with Vision and never stored; the camera uses VisionKit, for QR codes only. `Vault.codeArrivals` matches each code to a login by website name and user name, or by the page that sent it, and `Vault.save` writes only what the person reviewed. Oriv accepts a page’s setup link when WebKit reports a link activation. It asks you to unlock Passwords if needed and review the code. The full link stays hidden because it holds the secret. |
| Sharing one login | The QR code contains `ORIV-LOGIN:1:` followed by Base64-encoded JSON. Use Oriv’s scanner to import it. It’s unencrypted, so anyone who gets the QR code can read the included details. `Vault.sharedLogin` follows `reveal`'s rules and always refuses agents. A scanned login is checked like any untrusted input and saved only after a review; a password it replaces goes into the history. |
| Unconfirmed strong passwords | A strong password put into a change-password form goes into the login's sealed item (`pendingPassword`, one of the added fields) the moment it's filled, next to the saved one. Accepting the update, or **Use New**, makes it the password; **Keep Old** moves it into the history. Agents can't read it. |
| Passkeys | WebAuthn ES256 (P-256) only. The extension creates the key pair after Touch ID or Face ID, answers with a "none" attestation (zero AAGUID, so sites can't tell which app holds it) and flags the passkey as backed up, with a signature counter of 0 like other synced passkeys. The private key lives in the login's sealed item and only ever signs inside the vault (`Vault.passkeyAssertion`), for the passkey's own relying party, after a fresh check; agents are refused. The extension never writes to the vault: it seals new passkeys with the vault key into an `Inbox` folder and posts a Darwin notification; Oriv takes them in (joining the login with the same website and user name, or replacing an older passkey for the same account) and syncs them. Credential Exchange imports and exports passkeys with their keys as PKCS #8. If the account already has a different passkey, an import keeps both in separate logins. |
| Permanent deletes | Oriv checks Recently Deleted when the vault opens and daily while it stays open, even offline. The 30 days start at the actual deletion time. For **Delete Now**, **Delete All** and expiry, devices that sync save just the item IDs before deleting the files. They keep those IDs until iCloud confirms deletion or you restore an item from a backup. |
| Backups | Oriv copies the encrypted items on this device once per day (UTC), even if it stays open. A backup holds the items as they were at one moment. The copying happens in the background; if an item changes before its turn, its old file is copied first. New passkeys from the AutoFill extension and what sync brings wait until it’s done or has failed. The backup gets its place only once it's whole, so quitting part way leaves the earlier ones as they were; the next launch removes what's left and tries again. An empty vault isn't backed up, so what a first sync brings is backed up the same day. It keeps the newest seven backups. A password you deleted or cleared from history can remain encrypted in up to seven backups. Restoring brings back only missing items. |

## Stages

| Stage | Contents |
| --- | --- |
| 1a | Vault engine, encryption, recovery key, storage, matching, merge, generator, access rules. |
| 1b | iCloud sync, key setup and recovery, the device keychain copy, daily backups. No new entitlement: it uses Oriv's existing iCloud container. `scripts/check-browser-scope.py` allows CloudKit and keychain calls only in the two vault files that need them. |
| 1c | **Done.** The vault in the app: off by default, setup, the recovery key window, sync at launch, after changes, when Oriv comes back to the front and every 15 minutes. Mac pages: login detection in an isolated script world, the suggestion list under the field, Touch ID before filling, save and update prompts, Never for this site, strong passwords on sign-up forms. Tested against the form fixtures in `scripts/qa-server.py`. |
| 1d | **Done.** The Passwords window: Touch ID to open, locks on close, screen lock, sleep or 5 minutes in the background (a timer, so it locks even if you never come back to Oriv); search, details, show and copy passwords with a fresh check after 55 seconds, password history, edit, add logins and secure notes, delete with undo. Import from Apple Passwords, Chrome and other Chromium browsers, Firefox and Bitwarden (CSV or unencrypted JSON), reviewed before saving. `Vault.details` gives the window notes and history dates (never to agents); `Vault.revealHistory` follows `reveal`'s rules. |
| 1e | **Done.** iPhone: the suggestion strip above the keyboard, Face ID before filling, the save prompt, strong passwords on sign-up forms, and a Passwords screen with search, details, edit, add, delete with undo and import. Copied passwords are local-only. The screen hides in the app switcher and locks in the background. |
| 2a | **Done.** Security warnings (weak, reused, and the opt-in leak check), Hide Warning, Change Password on Website; Recently Deleted with Recover, Delete Now and Delete All on Mac and iPhone. Export shipped in 3d. |
| 2b | **Done.** Verification codes: set up from a setup key or an `otpauth://` link, show and copy codes, fill them in Oriv (Mac list, iPhone strip) and through AutoFill in Safari and other apps (`ProvidesOneTimeCodes`), and import them from CSV, Bitwarden and Credential Exchange. QR codes, setup links and Google Authenticator came in 1.1. |
| 3a | Shared storage for Oriv and its AutoFill extension (see Local storage). Oriv stays the only part that syncs. Sync messages show iCloud's error number, and Settings says "Synced with iCloud" only while sync works. |
| 3b | iPhone AutoFill: Oriv as a password provider in **Settings → General → AutoFill & Passwords**, with logins above the keyboard in Safari and other apps, and Face ID before each fill. Oriv keeps iOS's suggestion list in step with the vault; the extension opens the shared vault read-only, releases a login only for a page on its sites unless the person confirms another site's login, and refuses while Oriv Passwords is off. |
| 3c | Mac AutoFill: the same in **System Settings → General → AutoFill & Passwords**, with Touch ID or the Mac password before each fill, and **Use in Safari and other apps** in Oriv's Settings. Mac builds signed without a team now keep the device key in the login keychain for every keychain operation, not only when saving. |
| 3d | Credential Exchange: import from Apple Passwords and other password managers with **Export Data to Another App**, no file needed, and export from Oriv the same way. The AutoFill extensions declare `SupportsCredentialExchange` (format 1.0) and the apps accept the `ASCredentialExchangeActivity`. `VaultExchange` reads the data into the usual import review; `Vault.exchangeExport` is for the person only, with a fresh Touch ID or Face ID check, and always refuses agents. |
| 3e | **Done, for Safari and other apps.** Passkeys: created and used through the AutoFill extension (`ProvidesPasskeys`), kept in their login and synced like passwords, shown in the details with Remove Passkey, and moved in and out with Credential Exchange. Inside Oriv's tabs, passkeys wait for Apple's browser passkey entitlement (issue #29). |
| 4 | **Done, beta, on Mac.** Agent access: a local MCP server (`AgentServer`) on a Unix socket only this user can open; per-connection, per-site grants for 5 minutes to 8 hours, approved with Touch ID (`Vault.grantAgent`); fills done by Oriv after the page's site is checked again; a log sealed with the vault key. Agents never receive a password, code or passkey. |
| 5 | Hosting Safari web extensions such as Bitwarden as optional providers, family sharing, and an outside security review before Oriv Passwords becomes the default. |

## Agent access (stage 4)

AI agents that speak MCP, such as Claude, can sign in for you on Mac without ever seeing a password or code.

1. Turn on **Settings → AI Agents → Let AI agents sign in for you**. It's off by default. Reading pages is a separate switch and permission: see [AI agents](ai-agents.md).
2. Under **Connect an agent**, copy the command for Claude Code or Codex into Terminal, or the settings for another agent. It runs the bundled `oriv mcp` helper. The socket lives in Oriv's own container, is readable only by your macOS user, and Oriv also checks that each connecting process runs as you. macOS may ask once whether the agent's app may access data from other apps.
3. In Oriv, open the website and click its user name or password field. The agent calls `request_sign_in_access`; Touch ID asks to let it sign in on that site for the time it asked for (1 hour unless it says otherwise, 8 hours at most).
4. The agent calls `list_logins` (IDs, titles, user names and whether a verification code is available) and `fill_login`. Submit the form yourself. For two-factor sign-ins, click the code field so the agent can call `fill_verification_code`.

Sign-in tools: `current_site`, `request_sign_in_access`, `list_logins`, `fill_login`, `fill_verification_code`. They work only on the front page, including a visible preview, never in private windows, and only while Oriv Passwords is unlocked.

Design: a grant (`VaultAgentGrant`) belongs to one connection, one exact origin and an expiry. Each connection gets a number that is never reused, and its grants end when it disconnects, so another program can't take over a permission by giving the same name. Unlike the person's fills, a grant for `github.com` doesn't cover `gist.github.com`, another port or plain HTTP, and agents get only logins saved for the page's own host: agents follow whatever links a page shows them, so they get no more than the person approved. Older connections can choose their own names. After the person declines, no agent can ask again for a minute, doubling with each decline up to 10 minutes. Replies are checked before they're written, so malformed requests can't take Oriv down. Grants live in memory only, so they end when the agent disconnects, when the vault locks, when Oriv quits, when you turn agent access off, or with **Stop**. The activity log (`VaultAgentEvent`) records vault decisions, including grants, releases for filling, refusals and revocations. It doesn’t track whether a form was submitted. The vault key seals the log in `agent-log.sealed` on this Mac. Settings shows the latest entries with **Clear**. `VaultRequester.agent` can never `reveal`, read notes or history, export, or use a passkey. Fills go through the same page script as the person's, which checks the frame's origin again just before writing. Agents that control the screen instead still see only what a person sees: masked fields, and Touch ID they can't pass.

## CloudKit schema

The record types `OrivVaultItemV1` (`sealed`, Bytes), `OrivVaultRecoveryV1` (`wrapped`, Bytes) and `OrivVaultKeyV1` (`key`, Encrypted Bytes, and `keyID`, String) were deployed to the Production environment on 2026-12-16, so release builds from 0.30.23 on sync passwords. Production record types can't be removed, only added to. A new record type or field must first appear in the Development environment, where CloudKit creates it on first use by a ContinuityDevelopment build, and then be deployed from the CloudKit Console before a release that writes it.
