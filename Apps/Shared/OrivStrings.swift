import Foundation

/// Shared US English labels for actions and states used on both platforms.
///
/// Buttons and commands use title case, and end in “…” when they ask something first. Labels,
/// section names and messages use sentence case; messages end with a period.
enum OrivStrings {
    static let addressPlaceholder = "Search or enter address"
    static let search = "Search"
    static let privateSearch = "Private search"
    static let searchTabs = "Search tabs"
    #if os(macOS)
    static let searchPrivateTabs = "Search private tabs"
    #endif
    static let pageError = "This page couldn’t load"
    static let recoveryKeyDetail = "Your Apple devices unlock Oriv Passwords on their own. If you ever lose all of them, or reset iCloud’s end-to-end encryption, this key is the only way to get your passwords back. It works once you’ve saved it and chosen Done. Oriv can’t show it again."
    static let recoveryKeyNotInUse = "This recovery key isn’t in use"
    static let recoveryKeyNotInUseDetail = "Another of your devices set up its recovery key first, and only that one works. Keep the key from that device and throw this one away."
    static let recoveryKeyNotNow = "Choose Done to try again, or Not Now and Oriv asks again the next time it opens. Keep this key until Oriv shows you a new one."
    static let linkProfileGone = "The link wasn’t opened, because its profile is no longer available"
    static let linkAddressProblem = "The link wasn’t opened, because its address isn’t valid"
    static let pageErrorRecovery = "Check the address or your connection."
    static let tryAgain = "Try Again"
    static let sitePrivacy = "Site Privacy"
    static let sync = "Sync"
    static let syncNow = "Sync Now"
    static let setupSync = "Set Up Sync"
    static let setupSyncInSettings = "Set Up Sync in Settings"
    static let otherDevices = "Other devices"
    static let black = "Black"
    static let smallWindowLinks = "Open links from other apps in a small window"
    static let smallWindowLinksDetail = "A compact window with only the page. Press ⌘O to open it in a full window, or Esc to close it."
    static let linkRules = "Link rules"
    static let addLinkRule = "Add link rule"
    static let previewLinks = "Preview links with Shift-click"
    static let previewLinksDetail = "Shows a link over the page you’re on. Press ⌘O to keep it as a tab, or Esc to close it."
    static let allowWebInspector = "Allow Web Inspector"
    #if os(macOS)
    static let allowWebInspectorDetailMac = "Shows Oriv’s Develop menu, and lets Safari’s Develop menu inspect pages open in Oriv on this Mac. An inspector can see everything in a page, including its cookies. Private tabs are never inspectable."
    #else
    static let allowWebInspectorDetailIOS = "Lets Safari on a Mac inspect pages open in Oriv. Also turn on Web Inspector in iOS Settings → Apps → Safari → Advanced, connect this iPhone to the Mac, then choose it in Safari’s Develop menu. An inspector can see everything in a page, including its cookies. Private tabs are never inspectable."
    #endif
    static let appearanceSummary = "System follows your device appearance. Black uses a black canvas. Websites keep their own colors."
    static let profileColor = "Profile color"
    static let openLinksPrivately = "Open links from other apps privately"
    static let openLinksPrivatelyDetail = "Each link opens signed out in a new private tab in your current profile. A link that may sign you in or work only once asks first."
    static let privateTab = "Private Tab"
    static let websiteData = "Website data"
    static let globalPrivacyControlUnavailable = "Global Privacy Control is unavailable on this device."
    static let preparingTrackerProtection = "Preparing additional tracker protection…"
    static let clearHistory = "Clear History"
    static let clearHistoryPrompt = "Clear History…"
    static let clearSelectedData = "Clear Selected Data…"
    /// One choice, because the site's settings are cleared together.
    static let sitePermissionsZoomAndHiddenParts = "Site permissions, page zoom and hidden parts"
    /// Said before they go: neither the time range nor private browsing limits them.
    static let clearsSiteSettingsEverywhere = "Site permissions, page zoom and hidden parts are cleared for every site, whatever the time range, including choices made in private tabs."
    static let removeAll = "Remove All…"
    static let deleteProfile = "Delete Profile"
    static let deleteProfilePrompt = "Delete Profile…"
    static let alreadyOpen = "Already open"

    // MARK: Site protections

    static let adAndTrackerBlocking = "Ad and tracker blocking"
    static let turnOffProtections = "Turn Off Protections for This Site"
    static let resetSiteProtections = "Reset Site Protections"
    /// iPhone, where one button also resets the site's permissions.
    static let resetSite = "Reset This Site…"
    static let appliesToProfile = "Applies to this profile."
    static let reloadToApply = "Reload to apply changes."

    // MARK: The page

    #if os(macOS)
    static let findInPage = "Find in Page…"
    static let hidePart = "Hide Part of Page…"
    static let reloadWithoutCache = "Reload Without Cache"
    #else
    static let findInPage = "Find in Page"
    static let hidePart = "Hide Part of Page"
    #endif
    static let showHiddenPartsEverywhere = "Show Hidden Parts Everywhere…"
    static let reloadPage = "Reload Page"
    static let stopLoading = "Stop Loading"
    /// Spoken names and tooltips of the two toolbar symbols.
    static let reload = "Reload"
    static let stop = "Stop"
    static let showPageSource = "Show Page Source"
    static let showOriginal = "Show Original"

    // MARK: Tabs and Library

    static let duplicateTab = "Duplicate Tab"
    static let closeTab = "Close Tab"
    static let addBookmark = "Add Bookmark"
    static let removeBookmark = "Remove Bookmark"
    static let removeFromHistory = "Remove from History"
    static let removeFromArchive = "Remove from Archive"
    static let bookmarks = "Bookmarks"
    static let history = "History"
    static let archivedTabs = "Archived tabs"
    static let earlierTabs = "Earlier tabs"
    static let downloads = "Downloads"
    /// For a private page's download, wherever that page isn't on screen.
    static let downloadingAFile = "Downloading a file…"
    static let downloadedAFile = "Downloaded a file"
    static let privateBrowsing = "Private browsing"

    // MARK: Passwords

    /// Apple’s Passwords app, never Oriv Passwords.
    static let openApplePasswords = "Open Apple Passwords…"
    static let openPasswords = "Open Passwords…"
    static let userName = "User name"
    static let verificationCode = "Verification code"
    static let passwordHistory = "Password history"
    static let securityRecommendations = "Security recommendations"
    static let clearPasswordHistory = "Clear Password History…"

    // MARK: Profiles

    static let newProfile = "New Profile…"
    static let archiveProfile = "Archive Profile…"
    static let restoreProfile = "Restore Profile"

    // MARK: Everywhere

    static let undo = "Undo"
    static let dismiss = "Dismiss"
    static let copy = "Copy"
    static let copied = "Copied"
    static let copyLink = "Copy Link"
    static let linkCopied = "Link copied"
    static let discardChanges = "Discard your changes?"
    static let keepEditing = "Keep Editing"
    static let discard = "Discard"

    /// “Search bookmarks”. A search field always says what it searches.
    static func search(_ things: String) -> String { "\(search) \(things)" }

    /// “No results for “atlas”.”
    static func noResults(for query: String) -> String {
        "No results for “\(query.trimmingCharacters(in: .whitespacesAndNewlines))”."
    }

    /// The title of an alert about something that failed: “Couldn’t save the report”.
    static func couldNot(_ action: String) -> String { "Couldn’t \(action)" }

    /// “Settings → General → Tabs”
    static func path(_ steps: String...) -> String { steps.joined(separator: " → ") }

    /// “1 item”, “2 items”
    static func count(_ value: Int, _ one: String, _ many: String) -> String { "\(value) \(value == 1 ? one : many)" }
}
