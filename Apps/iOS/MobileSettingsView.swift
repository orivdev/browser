import SwiftUI
import BrowserCore
import BrowserEngine
import WebKit

struct MobileSettingsView: View {
    @Environment(\.browserTheme) private var theme
    @Bindable var controller: MobileController
    @Environment(\.dynamicTypeSize) private var typeSize
    let profiles: MobileProfiles
    @State private var showsCredits = false
    private var profileName: String { profiles.profiles.first { $0.id == controller.profileID }?.name ?? OrivStrings.privateBrowsing }
    var body: some View {
        @Bindable var settings = controller.session.settings
        Form {
            Section {
                NavigationLink { MobileProfileChooser(controller: controller, profiles: profiles) } label: {
                    settingsDestination("Profile", symbol: "person.crop.circle", detail: profileName)
                }
                NavigationLink { ContinuitySettingsView(continuity: profiles.continuity).modifier(MobileSheetDone()) } label: { rowLabel(OrivStrings.sync, "laptopcomputer.and.iphone", theme) }
                NavigationLink { MobileAppearanceSettings(appearance: $controller.appearance, profileName: controller.profileID == nil ? nil : profileName) } label: {
                    settingsDestination("Appearance", symbol: "circle.lefthalf.filled", detail: controller.appearance.displayName)
                }.accessibilityIdentifier("appearanceSettings")
            }.listRowBackground(theme.surfaceRaised)
            Section {
                Picker("Search engine", selection: $settings.searchEngine) { ForEach(SearchEngine.allCases) { Text($0.rawValue).tag($0) } }.id(controller.appearance)
                Toggle(OrivStrings.openLinksPrivately, isOn: Binding(get: { profiles.openExternalLinksPrivately }, set: { profiles.openExternalLinksPrivately = $0 })).tint(theme.accent)
                Toggle("Restore tabs when Oriv starts", isOn: $settings.restoreTabs).tint(theme.accent)
            } header: { Text("Browsing") } footer: {
                Text("Suggestions stay on this device; searches are sent only when you submit them. Private tabs are never restored.")
            }.listRowBackground(theme.surfaceRaised)
            Section {
                if let error = controller.session.adBlocker.preparationError { OrivErrorLabel(error) }
                if controller.session.adBlocker.mode == .strict, let error = controller.session.adBlocker.cnamePreparationError { OrivErrorLabel(error) }
                SettingRow(detail: controller.session.adBlocker.mode.detail) {
                    Picker(OrivStrings.adAndTrackerBlocking, selection: Binding(get: { controller.session.adBlocker.mode }, set: { controller.session.adBlocker.setMode($0) })) {
                        ForEach(AdBlockingMode.allCases) { Text($0.rawValue).tag($0) }
                    }.id(controller.appearance)
                }
                ListedSitesToggle(adBlocker: controller.session.adBlocker)
                if controller.session.adBlocker.mode == .strict, controller.session.adBlocker.isPreparingCNAME { ProgressView(OrivStrings.preparingTrackerProtection) }
                PrivacySettingsControls(session: controller.session)
                if !controller.session.adBlocker.regularExceptions.isEmpty {
                    NavigationLink {
                        MobileSiteList(title: "Allowed sites", sites: controller.session.adBlocker.regularExceptions.sorted(),
                                       footer: "Ads and trackers aren’t blocked on these sites. \(OrivStrings.reloadToApply)", action: "Remove",
                                       spoken: { "Remove exception for \($0)" }, perform: controller.session.adBlocker.removeRegularException)
                    } label: { settingsDestination("Allowed sites", symbol: "checkmark.shield", detail: "\(controller.session.adBlocker.regularExceptions.count)") }
                        .accessibilityIdentifier("allowedSites")
                }
                if !settings.privacy.regularExceptions.isEmpty {
                    NavigationLink {
                        MobileSiteList(title: "Privacy site exceptions", sites: settings.privacy.regularExceptions.keys.sorted(),
                                       footer: "Some protections are off on these sites. \(OrivStrings.reloadToApply)", action: "Reset",
                                       spoken: { "Reset privacy exceptions for \($0)" }) { host in
                            PrivacySettingsControls.resetExceptions(for: host, in: controller.session)
                        }
                    } label: { settingsDestination("Privacy site exceptions", symbol: "shield.slash", detail: "\(settings.privacy.regularExceptions.count)") }
                        .accessibilityIdentifier("privacyExceptions")
                }
                if !settings.rules.isEmpty {
                    NavigationLink {
                        MobileSiteList(title: "Site permissions", sites: settings.rules.keys.sorted(),
                                       footer: "Camera, microphone and pop-up choices you made for these sites. \(OrivStrings.reloadToApply)", action: "Reset",
                                       spoken: { "Reset permissions for \($0)" }) { origin in
                            settings.removeRule(origin); controller.session.tabs.forEach { $0.stopCapture() }
                        }
                    } label: { settingsDestination("Site permissions", symbol: "hand.raised", detail: "\(settings.rules.count)") }
                        .accessibilityIdentifier("sitePermissions")
                }
                NavigationLink { MobileWebsiteData(manager: controller.session.websiteData) } label: { rowLabel(OrivStrings.websiteData, "internaldrive", theme) }
                NavigationLink { MobileClearBrowsingData(session: controller.session) } label: { rowLabel("Clear browsing data", "eraser", theme) }
            } header: { Text("Privacy") } footer: {
                Text("Reload open pages to apply a change.")
            }.listRowBackground(theme.surfaceRaised)
            MobilePasswordsSettings(passwords: .shared, open: { controller.route($0) })
            Section {
                Button("Open iOS Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
            } header: { Text("Apple Passwords and permissions") } footer: {
                Text("Apple Passwords AutoFill keeps working alongside Oriv Passwords. Tap the key above the keyboard to fill from Apple Passwords; iOS fills the field, and Oriv never reads or stores passwords kept there. Camera, microphone and location always ask for your permission.")
            }.listRowBackground(theme.surfaceRaised)
            Section {
                Toggle(OrivStrings.allowWebInspector, isOn: Binding(
                    get: { settings.developerTools.allowsWebInspector },
                    set: { settings.developerTools.allowsWebInspector = $0 }
                )).tint(theme.accent)
            } header: { Text("Developer") } footer: { Text(OrivStrings.allowWebInspectorDetailIOS) }.listRowBackground(theme.surfaceRaised)
            Section {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                LabeledContent("Protection list version", value: AdBlocker.rulesVersion)
                Button("Acknowledgments") { showsCredits = true }
                    .sheet(isPresented: $showsCredits) { PrivacyAcknowledgements() }
            } header: { Text("About") } footer: { Text("WebKit is supplied by iOS. Install system updates for engine and media fixes.") }.listRowBackground(theme.surfaceRaised)
        }.orivListStyle(theme).navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .modifier(MobileSheetDone())
    }

    @ViewBuilder private func settingsDestination(_ title: String, symbol: String, detail: String) -> some View {
        if typeSize.isAccessibilitySize {
            SettingRow(detail: detail) { rowLabel(title, symbol, theme) }
        } else {
            LabeledContent {
                Text(detail).foregroundStyle(theme.textSecondary)
            } label: {
                rowLabel(title, symbol, theme)
            }
        }
    }
}

/// Sites that have a setting of their own. Each list has its own screen, like Never saved in Passwords.
struct MobileSiteList: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let title: String
    let sites: [String]
    let footer: String
    let action: String
    let spoken: (String) -> String
    /// How a site is written, where the list holds more than its name.
    var name: (String) -> String = { $0 }
    let perform: (String) -> Void

    var body: some View {
        List {
            Section {
                ForEach(sites, id: \.self) { site in
                    HStack(spacing: OrivSpacing.medium) {
                        Text(name(site)).font(OrivType.body).foregroundStyle(theme.text).rowTitleLines()
                            .frame(maxWidth: .infinity, alignment: .leading)
                        // Borderless, so only the button itself removes the site.
                        Button(action) { perform(site) }
                            .buttonStyle(.borderless).foregroundStyle(theme.accent)
                            .frame(minHeight: OrivTarget.touch.height).contentShape(Rectangle())
                            .accessibilityLabel(spoken(site))
                    }
                }
            } footer: { Text(footer) }
            .listRowBackground(theme.surfaceRaised)
        }
        .orivListStyle(theme).navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .modifier(MobileSheetDone())
        // Its row in Settings goes with the last site.
        .onChange(of: sites.isEmpty) { _, empty in if empty { dismiss() } }
    }
}

struct MobileAppearanceSettings: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var appearance: BrowserAppearance
    let profileName: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OrivSpacing.larger) {
                Text(profileName.map { "For the \($0) profile." } ?? "For this private session.").font(OrivType.body).foregroundStyle(theme.textSecondary)
                LazyVGrid(columns: typeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 155), spacing: OrivSpacing.large)], spacing: OrivSpacing.large) {
                    ForEach(BrowserAppearance.allCases) { choice in
                        Button { appearance = choice } label: {
                            VStack(alignment: .leading, spacing: OrivSpacing.medium) {
                                if !typeSize.isAccessibilitySize { AppearancePreview(choice: choice) }
                                HStack(alignment: .firstTextBaseline, spacing: OrivSpacing.small) {
                                    Text(choice.displayName).font(OrivType.body).foregroundStyle(theme.text)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                    if appearance == choice {
                                        Image(systemName: "checkmark").font(OrivType.detail.weight(.semibold))
                                            .foregroundStyle(theme.accent).accessibilityHidden(true)
                                    }
                                }
                            }.padding(OrivSpacing.large).frame(maxWidth: .infinity, alignment: .leading)
                                .modifier(Tile(kind: .appearance(theme.surfaceRaised), selected: appearance == choice))
                        }.buttonStyle(.plain).accessibilityLabel("Use \(choice.displayName) appearance")
                            .accessibilityAddTraits(appearance == choice ? [.isSelected] : [])
                    }
                }
                Text(OrivStrings.appearanceSummary).font(OrivType.body).foregroundStyle(theme.textSecondary)
            }.padding(OrivSpacing.larger)
        }.background(theme.surface).navigationTitle("Appearance").navigationBarTitleDisplayMode(.inline)
            .modifier(MobileSheetDone())
    }
}

/// Site Privacy: what protects this site, what it may use, and starting over with it.
struct MobileSiteSettings: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let session: BrowserSession
    let tab: BrowserTab
    @State private var resetSite = false
    @State private var siteToForget: BrowserSite?
    @State private var forgetError: String?
    @State private var changes = 0
    /// What the page was loaded with, as far as this screen has seen.
    @State private var loaded: PageRules?
    private var rule: SiteRule { session.settings.rule(for: tab.url, isPrivate: tab.isPrivate) }

    /// Everything a page takes over only when it loads.
    private struct PageRules: Equatable {
        let protections: SiteProtections
        let automaticPopups: Bool
    }
    private var rules: PageRules { PageRules(protections: SiteProtections(session, tab), automaticPopups: rule.allowsAutomaticPopups) }

    var body: some View {
        Form {
            if let forgetError { OrivErrorLabel(forgetError).listRowBackground(theme.surfaceRaised) }
            Section {
                Text(tab.url.flatMap(SiteOrigin.init)?.displayName ?? "No website open")
                    .font(OrivType.headline).foregroundStyle(theme.text).textSelection(.enabled).accessibilityAddTraits(.isHeader)
                let connection = ConnectionCue(tab, includeRecording: false)
                SettingRow(detail: tab.isSecure
                    ? nil
                    : "Check the address before sharing sensitive information.") {
                    cue(connection)
                }
                if tab.isCapturingCamera || tab.isCapturingMicrophone {
                    cue(.recording)
                    DestructiveRow(title: "Stop Camera and Microphone") { tab.stopCapture() }
                }
                if tab.isPrivate { Label(OrivStrings.privateBrowsing, systemImage: "eyeglasses").foregroundStyle(theme.private) }
            }.listRowBackground(theme.surfaceRaised)
            if let url = tab.url {
                Section("Protection") {
                    PrivacyShieldControls(session: session, tab: tab)
                }.listRowBackground(theme.surfaceRaised)
                Section {
                    permission("Camera", path: \.camera, url: url)
                    permission("Microphone", path: \.microphone, url: url)
                    Toggle("Allow automatic pop-ups", isOn: Binding(get: { rule.allowsAutomaticPopups }, set: {
                        var updated = rule
                        updated.allowsAutomaticPopups = $0
                        session.settings.setRule(updated, for: url, isPrivate: tab.isPrivate)
                    })).tint(theme.accent)
                } header: {
                    Text("Permissions")
                } footer: {
                    Text(tab.isPrivate
                         ? "Private permissions and blocking exceptions expire when the last private tab closes."
                         : "Ask uses WebKit and iOS permission prompts.")
                }.listRowBackground(theme.surfaceRaised)
                Section {
                    DestructiveRow(title: OrivStrings.resetSite) { resetSite = true }.accessibilityIdentifier("resetSite")
                    if let site = session.forgettableSite(for: tab) {
                        DestructiveRow(title: "Forget This Site…") { siteToForget = site }
                    }
                }.listRowBackground(theme.surfaceRaised)
            }
        }.orivListStyle(theme).navigationTitle(OrivStrings.sitePrivacy).navigationBarTitleDisplayMode(.inline)
            .modifier(MobileSheetDone(identifier: "siteSettingsDone"))
            // Docked, because the protections are longer than the screen and the row would appear out of sight.
            .safeAreaInset(edge: .bottom, spacing: .zero) {
                if let loaded, loaded != rules {
                    ReloadToApplyRow(tab: tab) { tab.reload(); dismiss() }
                        .padding(.horizontal, OrivSpacing.large).padding(.vertical, OrivSpacing.small)
                        .background(theme.surface)
                        .overlay(alignment: .top) { Divider() }
                }
            }
            .onAppear { if loaded == nil { loaded = rules } }
            .onChange(of: tab.documentRevision) { _, _ in loaded = rules }
            .confirmationDialog("Reset this site?", isPresented: $resetSite, titleVisibility: .visible, presenting: tab.url) { url in
                Button("Reset Site", role: .destructive) { reset(url); changes += 1 }.accessibilityIdentifier("confirmResetSite")
            } message: { _ in
                Text("Restores default protections and permissions for this site. Browsing data is kept. Reload to apply the changes.")
            }
            .forgetSiteAlert($siteToForget, session: session) { forgetError = "\(OrivStrings.couldNot("forget this site")). \($0)" }
            .sensoryFeedback(.success, trigger: changes)
    }

    private func cue(_ cue: ConnectionCue) -> some View {
        Label { Text(cue.label).foregroundStyle(theme.text) } icon: { Image(systemName: cue.symbol).foregroundStyle(cue.color(theme)) }
    }

    private func reset(_ url: URL) {
        session.settings.setRule(SiteRule(), for: url, isPrivate: tab.isPrivate)
        session.adBlocker.resetSite(url, isPrivate: tab.isPrivate)
        for layer in PrivacyLayer.allCases {
            session.settings.privacy.setException(false, layer, for: url, isPrivate: tab.isPrivate)
        }
        tab.stopCapture()
    }

    private func permission(_ title: String, path: WritableKeyPath<SiteRule, SitePermission>, url: URL) -> some View {
        Picker(title, selection: Binding(get: { rule[keyPath: path] }, set: { var updated = rule; updated[keyPath: path] = $0; session.settings.setRule(updated, for: url, isPrivate: tab.isPrivate); if $0 == .block { tab.stopCapture() } })) {
            ForEach(SitePermission.allCases) { Text($0.rawValue).tag($0) }
        }
    }
}

struct MobileClearBrowsingData: View {
    @Environment(\.browserTheme) private var theme
    let session: BrowserSession
    @State private var hours = 1
    @State private var history = true
    @State private var cache = false
    @State private var sites = false
    @State private var permissions = false
    @State private var confirm = false
    @State private var working = false
    @State private var completed = false
    /// History goes from these places whatever the time range, so it's said before the person chooses.
    static let historyNote = "Clearing history also clears Recently Closed and Earlier tabs. If Sync is on, the history is removed from your other devices too."
    var body: some View {
        Form {
            Section {
                Picker("Time range", selection: $hours) {
                    Text("Last hour").tag(1); Text("Last 24 hours").tag(24); Text("Last 7 days").tag(168); Text("All time").tag(0)
                }
                Toggle("Browsing history", isOn: $history).tint(theme.accent)
                Toggle("Cached website files", isOn: $cache).tint(theme.accent)
                Toggle("Cookies and website data", isOn: $sites).tint(theme.accent)
                Toggle("Site permissions and page zoom", isOn: $permissions).tint(theme.accent)
            } footer: {
                Text("Website data includes logins and offline work. WebKit applies the time range to stored records, which may contain older content. Bookmarks, open tabs and files you saved stay.\(history ? " \(Self.historyNote)" : "")")
            }.listRowBackground(theme.surfaceRaised).disabled(working)
            Section {
                DestructiveRow(title: OrivStrings.clearSelectedData) { confirm = true }
                    .disabled(working || !history && !cache && !sites && !permissions).accessibilityIdentifier("clearSelectedData")
                if working { ProgressView("Clearing data…") }
                if completed { Label("Selected browsing data cleared", systemImage: "checkmark.circle").foregroundStyle(theme.success).accessibilityAddTraits(.updatesFrequently) }
            }.listRowBackground(theme.surfaceRaised)
        }.orivListStyle(theme).navigationTitle("Clear browsing data").navigationBarTitleDisplayMode(.inline)
            .modifier(MobileSheetDone())
            .sensoryFeedback(trigger: completed) { _, done in done ? .success : nil }
            .confirmationDialog("Clear selected browsing data?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Clear Data", role: .destructive) {
                    working = true; completed = false
                    let since = hours == 0 ? Date.distantPast : Date.now.addingTimeInterval(-Double(hours) * 3600)
                    Task {
                        if history { session.clearHistory(since: since) }
                        if permissions { session.settings.clearRules(); session.tabs.forEach { $0.stopCapture() } }
                        if cache || sites { await session.websiteData.clear(since: since, cacheOnly: !sites) }
                        if cache || sites { await session.siteIcons.clear() }
                        working = false; completed = true
                    }
                }
            } message: { Text(confirmation) }
    }
}

private extension MobileClearBrowsingData {
    /// Names what was chosen, and only what matters for it.
    var confirmation: String {
        let chosen = [history ? "browsing history" : nil, cache ? "cached website files" : nil, sites ? "cookies and website data" : nil,
                      permissions ? "site permissions and page zoom" : nil].compactMap(\.self)
        var text = "This clears \(chosen.formatted(.list(type: .and).locale(Locale(identifier: "en_US"))))."
        if history { text += " \(Self.historyNote)" }
        if sites { text += " You may be signed out of websites. Close website tabs first, or they may create new data." }
        return text + " This can’t be undone."
    }
}

struct MobileWebsiteData: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    let manager: WebsiteDataManager
    @State private var query = ""
    @State private var pending: [WKWebsiteDataRecord] = []
    @State private var confirm = false
    @State private var removals = 0
    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let records = manager.records.filter { search.isEmpty || $0.displayName.localizedCaseInsensitiveContains(search) }
        List {
            Section {
                if manager.records.isEmpty {
                    placeholder(manager.isWorking ? BrowserEmptyState(loading: "Loading website data…") : BrowserEmptyState("No website data yet."))
                } else if records.isEmpty {
                    placeholder(BrowserEmptyState(noResultsFor: search))
                }
                ForEach(records, id: \.displayName) { record in row(record) }
            } header: {
                if !manager.records.isEmpty { Text(OrivStrings.count(manager.records.count, "website", "websites")) }
            } footer: {
                Text("Cookies, caches and offline storage. Removing data can sign you out. Bookmarks are kept separately.")
            }.listRowBackground(theme.surfaceRaised)
            if !manager.records.isEmpty {
                Section {
                    DestructiveRow(title: OrivStrings.removeAll) { pending = manager.records; confirm = true }.disabled(manager.isWorking)
                        .accessibilityIdentifier("removeAllWebsiteData")
                    if manager.isWorking { ProgressView("Removing data…") }
                }.listRowBackground(theme.surfaceRaised)
            }
        }
        .orivListStyle(theme).navigationTitle(OrivStrings.websiteData).navigationBarTitleDisplayMode(.inline)
        .modifier(MobileListSearch(query: $query, prompt: OrivStrings.search("websites")))
        .modifier(MobileSheetDone())
        .task { await manager.refresh() }
        .sensoryFeedback(.success, trigger: removals)
        .confirmationDialog(Self.question(pending.map(\.displayName)), isPresented: $confirm, titleVisibility: .visible) {
            Button("Remove Data", role: .destructive) {
                let records = pending
                pending = []
                Task { await manager.remove(records); removals += 1 }
            }.accessibilityIdentifier("confirmRemoveWebsiteData")
        } message: { Text("You may be signed out. Close their tabs first, or they may create new data. This can’t be undone.") }
    }

    static func question(_ sites: [String]) -> String {
        sites.count == 1 ? "Remove data for \(sites[0])?" : "Remove data for \(OrivStrings.count(sites.count, "website", "websites"))?"
    }

    private func placeholder(_ state: some View) -> some View { state.listRowSeparator(.hidden) }

    private func row(_ record: WKWebsiteDataRecord) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: OrivSpacing.xs))
            : AnyLayout(HStackLayout(spacing: OrivSpacing.medium))
        return layout {
            Text(record.displayName).font(OrivType.body).foregroundStyle(theme.text).rowTitleLines()
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Remove…", role: .destructive) { ask(record) }
                .buttonStyle(.borderless).foregroundStyle(theme.danger)
                .frame(minHeight: OrivTarget.touch.height).contentShape(Rectangle())
                .accessibilityLabel("Remove data for \(record.displayName)")
        }
        .disabled(manager.isWorking)
        .swipeActions(allowsFullSwipe: false) {
            Button("Delete", systemImage: "trash", role: .destructive) { ask(record) }.accessibilityLabel("Remove data for \(record.displayName)")
        }
    }

    private func ask(_ record: WKWebsiteDataRecord) { pending = [record]; confirm = true }
}
