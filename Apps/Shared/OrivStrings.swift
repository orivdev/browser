/// Shared US English labels for actions and states used on both platforms.
enum OrivStrings {
    static let addressPlaceholder = "Search or enter address"
    static let search = "Search"
    static let privateSearch = "Private search"
    static let searchTabs = "Search tabs"
    #if os(macOS)
    static let searchPrivateTabs = "Search private tabs"
    #endif
    static let pageError = "This page couldn’t load"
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
    static let smallWindowLinksDetail = "A compact window with only the page. Press Command-O to open it in a full window, or Esc to close it."
    static let previewLinks = "Preview links with Shift-click"
    static let previewLinksDetail = "Shows a link over the page you’re on. Press Command-O to keep it as a tab, or Esc to close it."
    static let allowWebInspector = "Allow Web Inspector"
    #if os(macOS)
    static let allowWebInspectorDetailMac = "Shows Oriv’s Develop menu, and lets Safari’s Develop menu inspect pages open in Oriv on this Mac. An inspector can see everything in a page, including its cookies. Private tabs are never inspectable."
    #else
    static let allowWebInspectorDetailIOS = "Lets Safari on a Mac inspect pages open in Oriv. Also turn on Web Inspector in iOS Settings > Apps > Safari > Advanced, connect this iPhone to the Mac, then choose it in Safari’s Develop menu. An inspector can see everything in a page, including its cookies. Private tabs are never inspectable."
    #endif
    static let appearanceSummary = "System follows your device appearance. Black uses a black canvas. Websites keep their own colors."
    static let profileColor = "Profile color"
    static let openLinksPrivately = "Open links from other apps privately"
    static let websiteData = "Website data"
    static let globalPrivacyControlUnavailable = "Global Privacy Control is unavailable on this device."
    static let preparingTrackerProtection = "Preparing additional tracker protection…"
    static let clearHistory = "Clear History"
    static let clearHistoryPrompt = "Clear History…"
    static let clearSelectedData = "Clear Selected Data…"
    static let removeAll = "Remove All…"
    static let deleteProfile = "Delete Profile"
    static let deleteProfilePrompt = "Delete Profile…"
    static let alreadyOpen = "Already open"
}
