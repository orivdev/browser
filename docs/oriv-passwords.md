# Oriv Passwords

Oriv's own password manager. It fills, saves and suggests strong passwords inside Oriv, keeps everything in your iCloud, and is designed so AI agents can sign in for you without ever seeing a password. Apple Passwords AutoFill ([passwords.md](passwords.md)) keeps working alongside it.

Status: **stage 1b**. The vault engine and its iCloud sync exist in `Packages/BrowserKit/Sources/OrivVault` with tests. Nothing in the app uses them yet.

## Rules

1. **Only the person ever sees a password.** Lists, menus, the AutoFill extensions and agents get `VaultEntry` (title, username, sites), never secrets. Passwords leave the vault only through `Vault.reveal` (needs a Touch ID check from the last 60 seconds) and `Vault.credential` (also bound to the page's site). Agents can never `reveal`.
2. **Your data stays in your iCloud.** There's no Oriv server. Items are encrypted on the device before they're stored or synced.
3. **Losing data is worse than a missing feature.** Files that can't be read are kept, never deleted. Replaced passwords go into a history. Deleted items wait 30 days in Recently Deleted.

## How the vault works

| Part | Design |
| --- | --- |
| Items | `VaultItem`: login or secure note, sites, username, password, notes, password history (last 20), a timestamp per field, and the deletion time. Descriptions, debug output and `dump` show `<redacted>` instead of secrets. |
| Encryption | One random 256-bit vault key. Each item is JSON padded to a multiple of 256 bytes and sealed with AES-GCM. The item ID, format and key fingerprint are bound in as associated data, so a record moved to another ID or altered fails to open. Storage and iCloud see only the ID, the key fingerprint and ciphertext. |
| Recovery key | 128 random bits shown as 28 characters in groups of four (Crockford base32 plus a 10-bit check that catches typos). It wraps a copy of the vault key (HKDF-SHA256, then AES-GCM) that can be stored in iCloud. Typing ignores case, spaces, dashes and O/0, I/L/1 mix-ups. |
| Local storage | One file per item, written atomically. On iPhone, files are protected until first unlock. |
| Site matching | Logins are stored per origin. They're offered on the same host first, then on other hosts of the same registrable site, using the Public Suffix List including its private section: `alice.github.io` never matches `mallory.github.io`. A login saved over HTTPS is never offered on plain HTTP. |
| Edits on two devices | Merging is field by field: the newer value wins, and ties resolve the same way everywhere. A password that loses goes into the history. An older edit doesn't undo a newer delete. |
| Strong passwords | 20 characters in three groups of six, such as `kodbyp-3exhuc-Fazhoq`, with one capital and one digit. About 70 bits. |
| Keys | This device keeps the vault key in its keychain (never synced, readable after first unlock). iCloud keeps one copy in an end-to-end encrypted field that only the person's devices can read, and one copy wrapped by the recovery key. Touch ID guards each reveal and fill, not the key, so opening Oriv doesn't ask twice. If two devices set up at once, the first key saved wins and the other adopts it. A device whose key differs from iCloud's stops syncing instead of mixing keys. |
| iCloud layout | Private database, Oriv's existing container. Zone `OrivVaultV1` holds items (`OrivVaultItemV1`, field `sealed`) and the recovery copy (`OrivVaultRecoveryV1`) in ordinary fields; it's already ciphertext. Zone `OrivVaultKeyV1` holds only the key (`OrivVaultKeyV1`, end-to-end encrypted field `key`). An iCloud encryption reset deletes zones with encrypted fields, so it removes only the key zone: devices that still have the key put it back, and new devices ask for the recovery key. |
| Sync | Downloads changes and merges them field by field, then uploads items whose keyed fingerprint differs from what iCloud last had. That survives quitting between a save and an upload. Uploads carry CloudKit's change tag, so a stale upload turns into a merge rather than an overwrite. A remote deletion removes only items already in Recently Deleted here; anything else is uploaded again. Sync stops if a different Apple account signs in. Items under another key or from a newer Oriv stay in iCloud untouched. |
| Backups | Once a day, a copy of the sealed files into a dated folder on the device, keeping the newest seven. Restoring brings back only items the vault no longer has. |

## Stages

| Stage | Contents |
| --- | --- |
| 1a | Vault engine, encryption, recovery key, storage, matching, merge, generator, access rules. |
| 1b | iCloud sync, key setup and recovery, the device keychain copy, daily backups. No new entitlement: it uses Oriv's existing iCloud container. `scripts/check-browser-scope.py` allows CloudKit and keychain calls only in the two vault files that need them. |
| 1c | Wiring the vault into the app (setup, recovery key screen, sync on launch and on change). Mac pages: login detection in an isolated script world, fill menu, save and update prompts, Never for this site, strong-password suggestions on sign-up forms. Uses the existing form fixtures in `scripts/qa-server.py`. |
| 1d | Passwords window and Settings, import from Apple Passwords, Chrome and Bitwarden files. Ships as a beta setting. |
| 1e | iPhone: fill, save, strong passwords, Passwords screen. |
| 2 | Verification codes, security warnings (weak, reused, and an opt-in leaked-password check that sends only a 5-character hash prefix), Recently Deleted screen, export. |
| 3 | AutoFill provider extensions for Mac and iPhone; passkeys in Oriv pages and as a system provider. |
| 4 | Agent access: a local MCP interface; per-site, time-limited grants approved with Touch ID; an audit log; fills that check the page's site again just before filling; password and code fields hidden from anything an agent reads. |
| 5 | Hosting Safari web extensions such as Bitwarden as optional providers, family sharing, and an outside security review before Oriv Passwords becomes the default. |

## Agent access (stage 4)

Agents get references to entries and a fill action, never secrets. `VaultRequester.agent` already can't `reveal` anything, and its fills are refused until grants exist. A grant names one agent, one site and an expiry, and the person approves it with Touch ID. Agents that only control the screen see what a person sees. Revealing and filling still need Touch ID, which an agent can't provide.

## Before the first release with sync

CloudKit creates the new record types in the Development environment on first use. Someone with access to the team's CloudKit Console must **deploy the schema to Production** before a release build syncs passwords.
