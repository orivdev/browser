# Oriv

A native Mac and iPhone browser built with SwiftUI and Apple's system WebKit. No account, no analytics and no Oriv server.

**[Download for Mac](https://oriv.dev/)** (macOS 26 or later, Apple silicon and Intel) · [Releases and checksums](https://github.com/orivdev/browser/releases) · [Changelog](docs/releases/CHANGELOG.md) · [Features](https://oriv.dev/features/) · [Help](https://oriv.dev/support/)

The iPhone app (iOS 26 or later) is in a TestFlight beta without a public invitation.

Open source under the [MIT license](LICENSE). See [contributing](CONTRIBUTING.md), [reporting a security problem](SECURITY.md) and [dependencies and asset provenance](THIRD_PARTY_NOTICES.md).

## Maintainer

Oriv is developed and maintained by [Santhosh Balaji S](https://github.com/santhoshbalaji), currently the sole maintainer.

## What it does

On Mac and iPhone:

- Profiles with their own tabs, sign-ins, bookmarks and history, and private tabs with separate website data.
- Ad and tracker blocking built on WebKit content rules, per-site controls and HTTPS-first browsing. See [ad blocking](docs/ad-blocking.md) and [privacy](docs/privacy.md).
- Ranked local address suggestions, Find in Page, zoom, downloads, session recovery and Earlier Tabs.
- [Oriv Passwords](docs/oriv-passwords.md), an optional encrypted password manager, alongside Apple Passwords.
- Page translation and summaries with Apple's on-device models.
- Optional sync through your own iCloud account. See [continuity](docs/browser-continuity.md).

On Mac only:

- Split view, small windows, link rules, reading view, HTML bookmark import and export, and page printing and export.
- A short, fixed list of [extensions](docs/extensions.md).
- An optional [assistant](docs/assistant-panel.md) that answers on the Mac or, with your own API key, through Claude or GPT. Off by default.
- The [`oriv` command](docs/command-line.md), and [page reading for AI agents](docs/ai-agents.md) that you allow site by site. Off by default.

Older versions had notes, reminders, dashboards and a chat workspace. They were removed. Their saved databases and documents stay on disk, and active saved links are imported into bookmarks once. See [upgrade behavior](docs/architecture.md#upgrade-and-data-preservation).

## Run locally

Requirements: macOS 26 or later, Xcode 26 or later and Swift 6. Current validation uses Xcode 27. No provider account is required for browsing.

Open `PersonalBrowser.xcodeproj`, choose **PersonalBrowser / My Mac**, and run. Debug is **Oriv-Dev** (`local.personalbrowser.qa`); Release retains `local.personalbrowser.mac`. These identities preserve existing browsing data and keep the development sandbox separate from the installed release.

`./scripts/run-mac.sh` builds, installs and opens `/Applications/Oriv-Dev.app`; it replaces that development installation. To build without installing:

```sh
xcodebuild -project PersonalBrowser.xcodeproj -scheme PersonalBrowser \
  -configuration Debug -destination 'platform=macOS' -derivedDataPath build/mac build
xcodebuild -project PersonalBrowser.xcodeproj -scheme OrivMobile \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/mobile CODE_SIGNING_ALLOWED=NO build
```

Browser continuity supports optional iCloud bookmarks, history, profile metadata, regular-tab lists, preferences and Handoff. See [continuity scope and validation](docs/browser-continuity.md). Development and Production CloudKit databases are separate; local test results do not establish production acceptance.

`project.yml` is the XcodeGen source of truth. Regenerate using `xcodegen generate` after changing targets or adding files. `OrivBrowserMobile` declares Apple's managed browser entitlement; contributors must obtain any required capability approval for their own team. See [local signing setup](CONTRIBUTING.md#local-signing-setup). No iCloud container or developer-account sign-in is needed for unsigned local builds.

## Verify

```sh
./scripts/check-browser.sh
```

This runs the scope checks, shared tests, native Mac fixtures, signature/entitlement checks and whitespace validation. Media tests need an unobscured foreground window; a skipped test is not a pass. [Browser quality and remaining priorities](docs/browser-quality.md) distinguishes implementation, local test evidence and release gates. See [manual testing](docs/testing.md), [architecture](docs/architecture.md), [profiles](docs/profiles.md), [ad blocking](docs/ad-blocking.md) and [media compatibility](docs/media-compatibility.md).

## More

How versions are built and published: [releasing](docs/releasing.md).

Keyboard: [Mac and address-editor shortcuts](docs/keyboard-shortcuts.md).

Appearance: [T3 Code and the built-in themes](docs/appearance.md) are shared by Mac and iPhone.
