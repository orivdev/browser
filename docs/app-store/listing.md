# Oriv on the App Store

Everything to enter in App Store Connect for the iPhone app. Text in code blocks is ready to paste. Items marked **You** need the account holder.

## App information

**Name** (30 characters at most)

```name
Oriv: Private Web Browser
```

**Subtitle** (30 at most)

```subtitle
Ad blocker, tabs & passwords
```

| Field | Value |
|---|---|
| Primary category | Utilities |
| Secondary category | Productivity |
| Primary language | English (U.S.) |
| Content rights | Yes, it shows third-party content: a browser opens websites. The bundled blocking lists are credited in Settings → About → Acknowledgments. |
| Privacy policy URL | `https://oriv.dev/privacy/` |
| Licence agreement | Apple's standard one |

## Version page

**Promotional text** (170 at most, can change without a review)

```promo
A calm browser that blocks ads and trackers from the first page. No account, no analytics, and nothing about your browsing is sent to us.
```

**Description** (4,000 at most)

```description
Oriv is a calm, private web browser for iPhone. It blocks ads and trackers, keeps its controls out of the way, and doesn't collect your data.

PRIVATE FROM THE START
• Ad and tracker blocking is on when you open Oriv. Choose Balanced or Strict, or turn it off for a single site.
• Cookie banners are answered with "reject" where Oriv recognizes them.
• Tracking codes are removed from the links you open and copy.
• Sites open over a secure connection when they support one.
• Each private tab keeps its own cookies and forgets them when it closes.

MADE FOR ONE HAND
• The address bar sits at the bottom, within reach.
• Swipe across it to change tabs, or up to see them all.
• Suggestions come from your own tabs, bookmarks and history. Nothing is sent while you type.
• Read a page in your own language. Apple's translator does it on your iPhone.
• Get the main points of a long page. Apple Intelligence does it on your iPhone (iPhone 15 Pro or later).
• Save a whole page as a picture or PDF, or print it.
• Light, Dark and Black appearances, or follow your iPhone.

SEPARATE PROFILES
Keep work and home apart. Each profile has its own tabs, bookmarks, history and logins.

ORIV PASSWORDS
• Save and fill passwords, passkeys and verification codes, in Oriv and in other apps.
• Everything is encrypted on your device and opens with Face ID or your passcode.
• Add verification codes by scanning a QR code, or move them from another authenticator app.
• Check for weak and reused passwords.
• It's optional and off until you turn it on. Passwords saved in Apple Passwords fill in too.

WITH ORIV ON YOUR MAC
Turn on sync to share tabs, bookmarks, history and profiles through your own iCloud account. Start a page on one device and continue on the other. Oriv for Mac is a free download from oriv.dev.

NO ACCOUNT, NO ADS, NO ANALYTICS
Oriv is free and open source. There is no sign-up, and the developer receives nothing about what you browse.

Ad blocking is off by default on some streaming services, because they can stop playback or limit accounts when ads are blocked. You can change this in Settings.
```

**Keywords** (100 bytes at most; words already in the name and subtitle are left out)

```keywords
internet,adblock,tracker,privacy,secure,bookmarks,profiles,sync,passkey,authenticator,2fa,cookie
```

**What's New** isn't shown for the first version. For later ones, use the iPhone lines from the changelog.

| Field | Value |
|---|---|
| Support URL | `https://oriv.dev/support/` |
| Marketing URL | `https://oriv.dev/` |
| Copyright | **You:** `2026` and the name on your developer account |
| Version | `1.7.9` |

## Screenshots

`scripts/capture-store-screens.sh` takes them from the real app with made-up sites, in this order: page, tabs, protections, passwords, start page, dark, private browsing. Pass an iPhone simulator of each size, then upload both sets of JPEGs:

| App Store Connect size | Simulator | Pixels |
|---|---|---|
| Dynamic Island, large display | iPhone 18 Pro Max | 1320 × 2868 |
| Dynamic Island, medium display | iPhone 17 | 1206 × 2622 |

## App privacy

Choose **Data Not Collected**. Apple counts data as collected when it leaves the device in a way the developer or a partner can read for longer than it takes to answer the request.

- Oriv has no analytics, advertising or server. It sends no crash reports by itself. Apple handles crash sharing for App Store and TestFlight builds.
- Sync and passwords use the person's own private iCloud database, which the developer can't read.
- Websites receive what any browser sends them. Apple excludes traffic from browsing the open web.
- The optional leaked-password check sends the first 5 characters of a hash to Have I Been Pwned. It never sends a password.

## Age rating

Answer **No** or **None** to everything except:

| Question | Answer |
|---|---|
| Unrestricted Web Access | **Yes** |

The result should be **16+**, as Apple gives other browsers. Oriv has no messaging, user posts, advertising of its own, parental controls or age checks.

## Price and availability

- **Price:** free, with no in-app purchases.
- **Countries:** everywhere except mainland China, where Apple asks for a local licence.
- **You:** in **Business → Compliance**, say whether you're a trader under the EU's Digital Services Act. Traders' contact details are shown in the EU store. The app can't be offered in the EU without an answer.

## Encryption

Nothing to upload. The app declares `ITSAppUsesNonExemptEncryption` as false: it uses HTTPS and Apple's own encryption.

## App Review information

**You:** a contact name, phone number (with `+` and country code) and email. Sign-in required: **No**.

**Notes** (4,000 bytes at most)

```notes
Oriv is a web browser. It needs no account, and every feature is free.

WEB ENGINE
All pages use WKWebView. The app has the default web browser entitlement (com.apple.developer.web-browser).

AD AND TRACKER BLOCKING
On by default. It uses WebKit content rules and scripts bundled with the app; no rules or code are downloaded. To see it: open any site, then the page menu (•••) and Site Privacy. It can be turned off for one site there, or everywhere in Settings.

ORIV PASSWORDS (optional, off by default)
1. Set a passcode on the device.
2. Page menu > Settings > Passwords > turn on "Save and fill passwords with Oriv".
3. Sign in on any website to be offered Save, or open Library > Passwords to add a login.
The AutoFill extension offers the same logins in other apps, once Oriv is chosen in the iPhone's Settings > General > AutoFill & Passwords. Entries are encrypted on the device and sync only through the person's private iCloud database.

SYNC (optional, off by default)
Settings > Sync. It uses CloudKit in the person's private database and needs a second device on the same Apple Account to see an effect. The remote-notification background mode is only for silent CloudKit changes; the app shows no notifications.

CAMERA
Used when the person scans a QR code in Oriv Passwords (Library > Passwords > + > Verification Codes), or when a website asks and the person allows it.

LINKS FROM OTHER APPS
With Oriv as the default browser, a link opens signed out in a new private tab. A link that looks like a sign-in or one-time link first asks where to open. To open links as normal tabs: Settings > Browsing > "Open links from other apps privately".

MICROPHONE AND LOCATION
Used only when a website asks and the person allows it.

PAGE SUMMARIES
Page menu > Summarize Page appears on iPhones that support Apple Intelligence. If Apple Intelligence is off, it says so. It uses Apple's on-device model, and the page's text isn't sent anywhere.

The source code is public: https://github.com/orivdev/browser
```

## Before submitting

- [ ] Use 1.7.9 (118) or later, which has every fix since 1.0. Builds before 0.30.46 contain a private WebKit name that only Oriv for Mac needs, and `scripts/release-iphone.sh` now refuses such a build.
- [ ] oriv.dev/support/ no longer says the iPhone app is coming soon.
- [ ] Under **Version Release**, choose **Manually release this version** to pick the day.

One risk to know about: Oriv also hides ads on YouTube, and Apple sometimes questions features that change another company's service. Other browsers on the App Store do the same. If the reviewer objects, it can be turned off in the iPhone app without affecting the rest.
