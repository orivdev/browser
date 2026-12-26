import BrowserEngine
import SwiftUI

/// One thing Settings can find: a control or list, the pane it's on and the group that holds it.
struct SettingsEntry: Identifiable, Equatable {
    let title: String
    let pane: SettingsPane
    /// The group's anchor, usually its heading.
    let group: String
    /// Other words people use for it.
    var keywords = ""

    var id: String { "\(pane.rawValue)/\(group)/\(title)" }
    /// Where it is, as people read it: "Privacy → Browsing data".
    var location: String {
        let place = group == SettingsEntry.profileEditor ? nil : group
        return ([pane.title, place].compactMap { $0 }).joined(separator: " → ")
    }

    /// The profile editor's heading is the profile's name, so it has its own anchor.
    static let profileEditor = "profileEditor"
}

/// What Settings can show now. Some groups appear only when they apply.
struct SettingsAvailability: Equatable {
    var profiles = true
    var look = true
    var updates = true
    var agents = true
}

enum SettingsSearch {
    static func entries(_ available: SettingsAvailability) -> [SettingsEntry] {
        var entries: [SettingsEntry] = []
        func add(_ pane: SettingsPane, _ group: String, _ items: [(String, String)]) {
            entries += items.map { SettingsEntry(title: $0.0, pane: pane, group: group, keywords: $0.1) }
        }
        if available.profiles {
            add(.general, "External links", [
                (OrivStrings.openLinksPrivately, "external apps mail other apps incognito signed out"),
                (OrivStrings.smallWindowLinks, "external apps mail compact mini window popup quick look"),
            ])
            add(.general, OrivStrings.linkRules, [
                (OrivStrings.addLinkRule, "links rules routing always open in profile work slack mail app site account test"),
            ])
        }
        add(.general, "Browsing", [
            ("Search engine", "google duckduckgo bing address bar default suggestions"),
            ("Restore tabs when Oriv starts", "launch reopen startup session previous"),
            ("Default page zoom", "text size bigger smaller font percent sites own zoom reset all hidden parts show everywhere"),
        ])
        if available.profiles {
            add(.general, "Tabs", [
                ("Control-Tab order", "control tab switch recently used sidebar order keyboard shortcut"),
                (OrivStrings.previewLinks, "peek glance popup quick look open link over page"),
                ("Archive unused tabs", "auto close old inactive automatically"),
            ])
        }
        add(.general, "Default browser", [("Make Oriv the default browser", "open web links http https")])
        add(.general, "Developer", [(OrivStrings.allowWebInspector, "inspect element console debug tools")])
        if available.profiles {
            add(.profiles, SettingsEntry.profileEditor, [
                ("Add or edit a profile", "new create person work account user"),
                ("Profile name, icon and color", "rename emoji symbol picture"),
                ("Archive or delete a profile", "remove hide restore"),
            ])
            add(.continuity, OrivStrings.sync, [
                ("Sync this Mac", "icloud iphone devices bookmarks history tabs continuity"),
                (OrivStrings.syncNow, "icloud refresh last synced"),
            ])
            add(.continuity, "This device", [
                ("Device name", "rename mac computer"),
                ("Allow Handoff", "continue iphone nearby"),
            ])
            add(.continuity, "Stays on this device", [("What isn’t synced", "local logins downloads")])
        }
        add(.appearance, "Appearance", [
            ("Light, Dark or Black", "theme mode night system color scheme"),
        ])
        if available.look {
            add(.appearance, "Look", [
                ("Sidebar style", "glass tint theme profile"),
                ("Sidebar color", "tint gradient second custom theme"),
                ("See-through", "transparency transparent opacity glass blur"),
            ])
        }
        if available.profiles {
            add(.appearance, "Sidebar and gestures", [
                ("Swipe between profiles", "trackpad gesture two finger"),
            ])
        }
        add(.appearance, "Collapsed sidebar", [
            ("Show sidebar when hovering over collapsed tabs", "hide reveal mouse pointer"),
        ])
        add(.privacy, "Privacy controls", [
            ("Isolate each private tab", "incognito separate cookies"),
            (PrivacyLayer.linkCleaning.title, "utm parameters copy share url"),
            (PrivacyLayer.httpsUpgrade.title, "secure http encrypted connection"),
            (PrivacyLayer.globalPrivacyControl.title, "gpc do not track sell"),
            ("Cookie banners", "consent popups reject hide gdpr notice"),
        ])
        if available.profiles {
            add(.privacy, "Crash reports", [(CrashReports.setting, "unexpected quit notice diagnostic github")])
        }
        add(.privacy, OrivStrings.adAndTrackerBlocking, [
            (OrivStrings.adAndTrackerBlocking, "ad blocking mode ads adblock trackers off balanced strict standard allowed sites exceptions"),
            ("Allow ads on streaming services", "video music sites compatibility"),
            (PrivacyLayer.youtubeAds.title, "video adblock"),
            ("Skip ads that still start", "youtube button automatically"),
        ])
        add(.privacy, "Browsing data", [
            ("Manage Website Data…", "cookies storage offline site remove logins"),
            ("Clear Browsing Data…", "delete history cache cookies erase permissions zoom hidden parts"),
        ])
        add(.privacy, "Site permissions", [
            ("Saved permissions", "camera microphone location popups allow deny website"),
        ])
        add(.passwords, "Oriv Passwords", [
            ("Save and fill passwords with Oriv", "autofill login passkey credentials vault recovery key"),
            ("Import passwords", "csv bitwarden 1password chrome apple export move"),
            ("Use passwords in Safari and other apps", "autofill system"),
        ])
        add(.passwords, "Apple Passwords", [(OrivStrings.openApplePasswords, "manage apple passwords icloud keychain vault")])
        add(.passwords, "Set up on your Mac", [("Set up AutoFill on your Mac", "icloud keychain system settings touch id")])
        add(.extensions, "Extensions", ListedExtension.all.map { ($0.name, "add-on addon plugin extension \($0.summary)") })
        add(.assistant, "Assistant", [("Ask about this page", "enable ai questions conversation"),
                                      ("Default model", "on device local apple intelligence")])
        add(.assistant, "Anthropic", [("Anthropic API key", "claude billing")])
        add(.assistant, "OpenAI", [("OpenAI API key", "chatgpt gpt billing")])
        add(.agents, "AI agents", [("Let AI agents read pages you approve", "mcp claude codex assistant automation connect")]
            + (available.agents ? [("Let AI agents sign in for you", "mcp claude codex assistant automation passwords")] : []))
        add(.about, AppIdentity.name, [("Version", "build number webkit macos about release")])
        if available.updates {
            add(.about, "Updates", [
                ("Check for updates automatically", "new version upgrade"),
                ("Download and install updates automatically", "new version upgrade"),
            ])
        }
        add(.about, "Open source", [("Acknowledgments…", "licenses license credits")])
        return entries
    }

    /// Entries where every typed word starts a word of the title, place or keywords. Matches in the
    /// title come first; entries that match equally keep the order of Settings itself.
    static func matches(_ query: String, in entries: [SettingsEntry]) -> [SettingsEntry] {
        let typed = words(query)
        guard !typed.isEmpty else { return [] }
        let ranked = entries.enumerated().compactMap { index, entry -> (rank: Int, index: Int, entry: SettingsEntry)? in
            let title = words(entry.title)
            let place = words(entry.location)
            let everything = title + place + words(entry.keywords)
            func covered(by candidates: [String]) -> Bool {
                typed.allSatisfy { word in candidates.contains { starts($0, with: word) } }
            }
            guard covered(by: everything) else { return nil }
            let rank = title.starts(with: typed, by: { starts($0, with: $1) }) ? 0
                : covered(by: title) ? 1 : covered(by: title + place) ? 2 : 3
            return (rank, index, entry)
        }
        return ranked.sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }.map(\.entry)
    }

    /// A plural finds the singular too, so "cookies" finds "Cookie banners".
    private static func starts(_ candidate: String, with word: String) -> Bool {
        candidate.hasPrefix(word) || (word.count > 3 && word.hasSuffix("s") && candidate.hasPrefix(word.dropLast()))
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }
}

/// Which pane Settings shows, what's typed in its search field and the group a result opened.
@MainActor @Observable final class SettingsNavigation {
    static let main = SettingsNavigation()
    /// A group to scroll to and point out. Each opening is new, so the same result works twice.
    struct Target: Equatable {
        let group: String
        private let id = UUID()
        init(group: String) { self.group = group }
    }

    var pane: SettingsPane?
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            highlighted = nil
            target = nil
        }
    }
    private(set) var highlighted: SettingsEntry.ID?
    private(set) var target: Target?

    var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The result Return opens: the one chosen with the arrow keys, or the first.
    func selected(in results: [SettingsEntry]) -> SettingsEntry? {
        results.first { $0.id == highlighted } ?? results.first
    }

    func move(_ step: Int, in results: [SettingsEntry]) {
        guard let current = selected(in: results), let index = results.firstIndex(of: current) else { return }
        highlighted = results[min(max(index + step, 0), results.count - 1)].id
    }

    /// Opens a pane, at one of its groups if there's one to point out.
    func show(_ pane: SettingsPane, group: String? = nil) {
        self.pane = pane
        query = ""
        target = group.map(Target.init(group:))
    }

    func open(_ entry: SettingsEntry) {
        pane = entry.pane
        query = ""
        target = Target(group: entry.group)
    }

    func finish(_ target: Target) { if self.target == target { self.target = nil } }
}

extension EnvironmentValues {
    /// The Settings group a search result opened, while it's pointed out.
    @Entry var settingsTarget: SettingsNavigation.Target? = nil
}

/// The field at the top of every Settings pane.
struct SettingsSearchField: View {
    @Bindable var navigation: SettingsNavigation
    let results: [SettingsEntry]
    @FocusState private var focused: Bool

    var body: some View {
        OrivSearchField(text: $navigation.query, shortcut: "⌘F", focused: focused, focus: $focused) {
            TextField(OrivStrings.search("settings"), text: $navigation.query)
                .focused($focused)
                .accessibilityIdentifier("settingsSearchField")
                .onExitCommand { navigation.query = "" }
                .onSubmit { if let entry = navigation.selected(in: results) { navigation.open(entry) } }
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
        }
        .modifier(FindShortcut { focused = true })
        .padding(.horizontal, MacSettingsLayout.formHorizontalInset)
        .padding(.top, OrivSpacing.small)
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard navigation.isSearching else { return .ignored }
        navigation.move(step, in: results)
        return .handled
    }
}

struct SettingsSearchResults: View {
    @Environment(\.browserTheme) private var theme
    let navigation: SettingsNavigation
    let results: [SettingsEntry]

    var body: some View {
        if results.isEmpty {
            BrowserEmptyState(noResultsFor: navigation.query)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(MacSettingsLayout.formHorizontalInset)
        } else {
            let selected = navigation.selected(in: results)
            ScrollViewReader { reader in
                SettingsForm {
                    VStack(spacing: OrivSpacing.xxs) {
                        ForEach(results) { entry in row(entry, selected: entry == selected).id(entry.id) }
                    }
                    .settingsGroupSurface()
                }
                .onChange(of: navigation.highlighted) { _, id in if let id { reader.scrollTo(id) } }
            }
            .accessibilityIdentifier("settingsSearchResults")
        }
    }

    private func row(_ entry: SettingsEntry, selected: Bool) -> some View {
        Button { navigation.open(entry) } label: {
            HStack(spacing: OrivSpacing.medium) {
                Image(systemName: entry.pane.symbol).font(OrivIcon.toolbarFont)
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: OrivTarget.macCompact.width)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                    Text(entry.title).font(OrivType.body).foregroundStyle(theme.text)
                    Text(entry.location).font(OrivType.caption).foregroundStyle(theme.textSecondary)
                }
                Spacer(minLength: OrivSpacing.small)
            }
            .padding(.horizontal, OrivSpacing.small)
            .padding(.vertical, OrivSpacing.small)
            .contentShape(Rectangle())
            .modifier(ListSelection(selected: selected))
        }
        .orivButton(.quiet)
        .accessibilityLabel("\(entry.title), \(entry.location)")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
