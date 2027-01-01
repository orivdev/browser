import AppKit
import SwiftUI
import BrowserCore
import BrowserEngine

enum MacSettingsLayout {
    static let formHorizontalInset = OrivSpacing.xl
    static let formVerticalInset = OrivSpacing.large
    static let groupGap = OrivSpacing.larger
    static let groupHorizontalInset = OrivSpacing.large
    static let groupVerticalInset = OrivSpacing.medium
    static let rowGap = OrivSpacing.small
    static let headingGap = OrivSpacing.small
}

enum SettingsPane: String, CaseIterable, Hashable {
    case general, profiles, continuity, appearance, privacy, passwords, extensions, assistant, agents, about

    var title: String {
        switch self {
        case .continuity: OrivStrings.sync
        case .agents: "AI Agents"
        default: rawValue.capitalized
        }
    }
    // oriv:raw-metric Preferred Settings viewport heights, including the native toolbar and search field.
    var windowHeight: CGFloat {
        switch self {
        case .general: 760
        case .profiles: 540
        case .continuity: 640
        case .appearance: 810
        case .privacy: 940
        case .passwords: 760
        case .extensions: 660
        case .assistant, .agents: 760
        case .about: AppIdentity.isDevelopment ? 580 : 600
        }
    }

    var identifier: NSToolbarItem.Identifier { .init(rawValue: rawValue) }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .profiles: "person.crop.rectangle.stack"
        case .continuity: "laptopcomputer.and.iphone"
        case .appearance: "paintpalette"
        case .privacy: "shield.lefthalf.filled"
        case .passwords: "key"
        case .extensions: "puzzlepiece.extension"
        case .assistant: "sidebar.right"
        case .agents: "eye"
        case .about: "info.circle"
        }
    }
}

struct ProfileSettings: View {
    let profiles: BrowserProfiles

    var body: some View {
        let controller = profiles.controller
        AppearanceSettings(appearance: Binding(get: { controller.appearance }, set: { controller.appearance = $0 }),
                           controller: controller, profiles: profiles, navigation: .main)
    }
}

struct AppearanceSettings: View {
    @Environment(\.colorScheme) private var sidebarSwatchScheme
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.chromeContrastOverride) private var captureContrast
    @Environment(\.chromeReduceTransparencyOverride) private var captureReduceTransparency
    private var contrast: ColorSchemeContrast { captureContrast ?? systemContrast }
    private var reduceTransparency: Bool { systemReduceTransparency || captureReduceTransparency }
    private var solidBackdrop: Bool { appearance == .t3Code || reduceTransparency || contrast == .increased }
    private var theme: Theme { appearance.theme.respecting(contrast) }
    @Binding var appearance: BrowserAppearance
    let controller: BrowserController
    var profiles: BrowserProfiles? = nil
    private var adBlocker: AdBlocker { controller.session.adBlocker }
    @State private var defaultBrowserStatus = ""
    @State private var changingDefault = false
    private struct DataSheet: Identifiable {
        enum Kind { case websiteData, clearBrowsingData }
        let id: Kind
        let session: BrowserSession
    }
    @State private var dataSheet: DataSheet?
    @State private var acknowledgments = false
    @State private var confirmZoomReset = false
    @State private var confirmShowHidden = false
    var initialPane: SettingsPane = .general
    @State var navigation = SettingsNavigation()
    private let runtime = BrowserRuntime.current
    private var panes: [SettingsPane] {
        SettingsPane.allCases.filter { profiles != nil || ($0 != .profiles && $0 != .continuity) }
    }
    private var selectedPane: SettingsPane {
        let selection = navigation.pane ?? initialPane
        return panes.contains(selection) ? selection : .general
    }

    private var entries: [SettingsEntry] {
        SettingsSearch.entries(SettingsAvailability(
            profiles: profiles != nil, look: controller.sidebarProfileColor(in: profiles) != nil,
            updates: AppUpdater.shared.isAvailable, agents: OrivPasswords.shared.isReady))
    }

    private var profileScope: String { "This profile · \(controller.profile?.name ?? "Private")" }
    private var syncedScope: String {
        profiles?.continuity.state.enabled == true ? "\(profileScope) · Synced" : profileScope
    }

    /// The reset clears private tabs' choices too, which the count leaves out.
    static func zoomResetQuestion(sites: Int) -> String {
        "\(OrivStrings.count(sites, "site goes", "sites go")) back to the default page zoom. Zoom set in private tabs is reset too. This can’t be undone."
    }
    static func showHiddenQuestion(sites: Int) -> String {
        "Everything you hid on \(OrivStrings.count(sites, "site", "sites")) shows again, and so does what you hid in private tabs. This can’t be undone."
    }

    var body: some View {
        let searching = navigation.isSearching
        let results = searching ? SettingsSearch.matches(navigation.query, in: entries) : []
        // The pane stays in place behind the results, so a half-finished edit survives a search.
        panel
            .opacity(searching ? 0 : 1).disabled(searching).accessibilityHidden(searching)
            .overlay { if searching { SettingsSearchResults(navigation: navigation, results: results) } }
            .safeAreaBar(edge: .top) { SettingsSearchField(navigation: navigation, results: results) }
            .environment(\.settingsTarget, navigation.target)
            .task(id: navigation.target) {
                guard let target = navigation.target else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                navigation.finish(target)
            }
            // oriv:raw-metric Fixed width for ten native toolbar items; the height follows the pane.
            .frame(width: 800)
            .frame(minHeight: 300, idealHeight: selectedPane.windowHeight, maxHeight: .infinity)
            .background { windowBackdrop.ignoresSafeArea() }
            .background {
                SettingsToolbar(panes: panes, selection: selectedPane,
                                opaqueBackground: solidBackdrop || BackgroundUIMode.isEnabled,
                                increasedContrast: contrast == .increased,
                                opaqueColor: solidBackdrop ? theme.canvas : theme.chrome) { navigation.show($0) }
            }
            .preferredColorScheme(appearance.colorScheme)
            .sheet(item: $dataSheet) { sheet in
                switch sheet.id {
                case .websiteData: WebsiteDataView(manager: sheet.session.websiteData)
                case .clearBrowsingData: ClearBrowsingDataView(session: sheet.session)
                }
            }
            .sheet(isPresented: $acknowledgments) { PrivacyAcknowledgements() }
            .environment(\.browserTheme, theme)
    }

    @ViewBuilder private var windowBackdrop: some View {
        if solidBackdrop {
            theme.canvas.ignoresSafeArea()
        } else if BackgroundUIMode.isEnabled {
            theme.chrome
        } else {
            WindowBackdropMaterial(material: .underWindowBackground)
        }
    }

    @ViewBuilder private var panel: some View {
        switch selectedPane {
        case .general: generalPanel
        case .profiles: if let profiles { ProfilesView(profiles: profiles, canSwitch: false, inSettings: true) }
        case .continuity: if let profiles { ContinuitySettingsView(continuity: profiles.continuity) }
        case .appearance: appearancePanel
        case .privacy: privacyPanel
        case .passwords: PasswordsGuide()
        case .extensions: ExtensionSettings(extensions: controller.session.extensions, scope: profileScope)
        case .assistant: SettingsForm { AssistantSettings(preferences: controller.assistantPreferences) }
        case .agents: SettingsForm { AgentSettings(server: .shared) }
        case .about: aboutPanel
        }
    }

    private var generalPanel: some View {
        @Bindable var settings = controller.session.settings
        return SettingsForm {
            if let profiles {
                SettingsGroup("External links", scope: "All profiles on this Mac") {
                    SettingRow(detail: "Each link opens signed out in a new private tab in your current profile. You can move it to a regular tab.") {
                        Toggle(OrivStrings.openLinksPrivately, isOn: Binding(
                            get: { profiles.openExternalLinksPrivately },
                            set: { profiles.openExternalLinksPrivately = $0 }
                        ))
                    }
                    SettingRow(detail: OrivStrings.smallWindowLinksDetail) {
                        Toggle(OrivStrings.smallWindowLinks, isOn: Binding(
                            get: { profiles.opensLinksInSmallWindow }, set: { profiles.opensLinksInSmallWindow = $0 }
                        ))
                    }
                }
            }
            if let profiles { LinkRulesGroup(profiles: profiles) }
            SettingsGroup("Browsing", scope: syncedScope) {
                SettingRow(detail: "Searches are sent only when you submit them. Address suggestions use local tabs, saved pages and history.") {
                    BrowsingPreferencePicker(title: "Search engine", selection: $settings.searchEngine,
                                             options: SearchEngine.allCases, label: \.rawValue)
                }
                SettingRow(detail: "Pinned tabs always return. Private tabs are never restored. This takes effect on the next launch.") {
                    Toggle("Restore tabs when Oriv starts", isOn: $settings.restoreTabs)
                }
                SettingRow(detail: "Sites you zoom keep their own size on this Mac.") {
                    BrowsingPreferencePicker(title: "Default page zoom", selection: $settings.defaultZoom,
                                             options: [0.75, 0.9, 1, 1.1, 1.25, 1.5, 2], label: { "\(Int(($0 * 100).rounded()))%" })
                }
                if !settings.siteZooms.isEmpty {
                    LabeledContent("Sites with their own zoom: \(settings.siteZooms.count)") {
                        Button("Reset All…") { confirmZoomReset = true }
                            .orivButton(.secondary)
                            .confirmationDialog("Reset zoom for all sites?", isPresented: $confirmZoomReset) {
                                Button("Reset All") { settings.clearZooms() }
                                Button("Cancel", role: .cancel) {}
                            } message: { Text(Self.zoomResetQuestion(sites: settings.siteZooms.count)) }
                            .accessibilityLabel("Reset zoom for all sites")
                            .accessibilityIdentifier("resetSiteZoomsButton")
                    }
                }
                if settings.hiddenItemSiteCount > 0 {
                    LabeledContent("Sites with hidden parts: \(settings.hiddenItemSiteCount)") {
                        Button(OrivStrings.showHiddenPartsEverywhere) { confirmShowHidden = true }
                            .orivButton(.secondary)
                            .confirmationDialog("Show hidden parts everywhere?", isPresented: $confirmShowHidden) {
                                Button("Show Hidden Parts") { settings.clearHiddenItems() }
                                Button("Cancel", role: .cancel) {}
                            } message: { Text(Self.showHiddenQuestion(sites: settings.hiddenItemSiteCount)) }
                            .accessibilityLabel("Show hidden parts on all sites")
                            .accessibilityIdentifier("showAllHiddenItemsButton")
                    }
                }
            }
            if let profiles {
                SettingsGroup("Tabs", scope: "All profiles on this Mac") {
                    SettingRow(detail: "Recently used: press ⌃Tab and keep ⌃ down to step through tabs, most recent first, then let go to switch. A quick ⌃Tab goes back to the previous tab.") {
                        BrowsingPreferencePicker(title: "Control-Tab order", selection: Binding(
                            get: { profiles.controlTabOrder }, set: { profiles.controlTabOrder = $0 }
                        ), options: ControlTabOrder.allCases, label: \.rawValue)
                    }
                    SettingRow(detail: OrivStrings.previewLinksDetail) {
                        Toggle(OrivStrings.previewLinks, isOn: Binding(
                            get: { profiles.previewsLinks }, set: { profiles.previewsLinks = $0 }
                        ))
                    }
                    SettingRow(detail: "Closes tabs left unused for the chosen time. Pinned and private tabs, and tabs playing audio or holding unsent text, stay open. Reopen them from ⌘T or \(OrivStrings.path("Library", OrivStrings.archivedTabs)).") {
                        BrowsingPreferencePicker(title: "Archive unused tabs", selection: Binding(
                            get: { profiles.autoArchive }, set: { profiles.autoArchive = $0 }
                        ), options: AutoArchivePolicy.allCases, label: \.rawValue)
                    }
                }
            }
            SettingsGroup("Default browser", scope: "All profiles on this Mac") {
                SettingRow(detail: defaultBrowserStatus.isEmpty ? (isDefaultBrowser ? "\(AppIdentity.name) is your default browser." : "macOS will ask you to confirm this change.") : defaultBrowserStatus) {
                    LabeledContent("Open web links with Oriv") {
                        Button("Make Default…") {
                            changingDefault = true
                            Task {
                                defer { changingDefault = false }
                                do {
                                    for scheme in ["https", "http"] {
                                        try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme)
                                    }
                                    defaultBrowserStatus = isDefaultBrowser ? "\(AppIdentity.name) is your default browser." : "The change wasn’t confirmed for both HTTP and HTTPS. Check macOS Settings."
                                } catch { defaultBrowserStatus = "The default browser wasn’t changed for every scheme. \(error.localizedDescription)" }
                            }
                        }
                        .orivButton(.secondary)
                        .accessibilityLabel("Make \(AppIdentity.name) the default browser")
                        .disabled(changingDefault || isDefaultBrowser)
                    }
                }
            }
            SettingsGroup("Developer", scope: "All profiles on this Mac") {
                SettingRow(detail: OrivStrings.allowWebInspectorDetailMac) {
                    Toggle(OrivStrings.allowWebInspector, isOn: Binding(
                        get: { settings.developerTools.allowsWebInspector },
                        set: { settings.developerTools.allowsWebInspector = $0 }
                    ))
                }
            }
        }
    }
    private var isDefaultBrowser: Bool {
        ["http", "https"].allSatisfy { scheme in
            NSWorkspace.shared.urlForApplication(toOpen: URL(string: "\(scheme)://example.com")!)?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
        }
    }

    private var appearancePanel: some View {
        SettingsForm {
            SettingsGroup("Appearance", scope: syncedScope, detail: OrivStrings.appearanceSummary,
                          marker: "settingsAppearanceHeader") {
                HStack(spacing: OrivSpacing.medium) {
                    ForEach(BrowserAppearance.allCases) { choice in
                        Button { appearance = choice } label: {
                            VStack(spacing: OrivSpacing.small) {
                                AppearancePreview(choice: choice)
                                    .overlay(alignment: .bottomTrailing) {
                                        if appearance == choice {
                                            Image(systemName: "checkmark")
                                                .font(OrivType.caption.weight(.semibold))
                                                .padding(OrivSpacing.xs)
                                                .foregroundStyle(theme.text)
                                                .background(theme.surfaceRaised, in: .circle)
                                                .accessibilityHidden(true)
                                        }
                                    }
                                Text(choice.displayName).font(OrivType.body.weight(appearance == choice ? .semibold : .regular))
                            }.padding(OrivSpacing.small).frame(maxWidth: .infinity)
                                .modifier(Tile(kind: .appearance(.clear), selected: appearance == choice))
                        }.orivButton(.quiet).accessibilityLabel("Use \(choice.displayName) appearance")
                            .accessibilityAddTraits(appearance == choice ? [.isSelected] : [])
                    }
                }
            }
            if let profileColor = controller.sidebarProfileColor(in: profiles) {
                SettingsGroup("Look", scope: profileScope,
                              detail: "Style, color and see-through for this profile’s windows on this Mac.",
                              marker: "settingsLookHeader") {
                    ProfileLookEditor(look: Binding(get: { controller.sidebarLook }, set: { controller.sidebarLook = $0 }),
                                      appearance: $appearance, profileColor: profileColor)
                }
            }
            SettingsGroup("Sidebar and gestures", scope: "All profiles on this Mac") {
                if let profiles {
                    LabeledContent("Swipe between profiles") {
                        Picker("Swipe between profiles", selection: Binding(
                            get: { profiles.profileSwipePreference }, set: { profiles.profileSwipePreference = $0 }
                        )) {
                            ForEach(ProfileSwipePreference.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.labelsHidden()
                    }
                }
            }
            SettingsGroup("Collapsed sidebar", scope: profileScope) {
                SettingRow(detail: "Off by default. Hover reveals titles over the page. Use ⌥⌘S to expand or collapse with the keyboard. Hover reveal is suspended while VoiceOver is running.") {
                    Toggle("Show sidebar when hovering over collapsed tabs", isOn: Binding(get: { controller.hoverSidebar }, set: { controller.hoverSidebar = $0 }))
                }
            }
        }
    }

    private var privacyPanel: some View {
        SettingsForm {
            SettingsGroup("Privacy controls", scope: profileScope) {
                PrivacySettingsControls(session: controller.session)
            }
            if let reports = profiles?.crashReports {
                SettingsGroup("Crash reports", scope: "All profiles on this Mac") {
                    SettingRow(detail: "Nothing is sent automatically. You can always report a crash from the Help menu.") {
                        Toggle(CrashReports.setting, isOn: Bindable(reports).asks)
                    }
                }
            }
            SettingsGroup(OrivStrings.adAndTrackerBlocking, scope: syncedScope,
                          detail: "Applies to normal and private tabs. Reload open pages to apply changes fully. Private site exceptions are forgotten when the last private tab closes.") {
                SettingRow(detail: adBlocker.mode.detail) {
                    LabeledContent("Mode") {
                        Picker(OrivStrings.adAndTrackerBlocking, selection: Binding(get: { adBlocker.mode }, set: { adBlocker.setMode($0) })) {
                            ForEach(AdBlockingMode.allCases) { Text($0.rawValue).tag($0) }
                        }.labelsHidden().pickerStyle(.segmented)
                    }
                }
                ListedSitesToggle(adBlocker: adBlocker)
                YouTubeAdControls(session: controller.session)
                if adBlocker.mode == .strict {
                    if adBlocker.isPreparingCNAME { ProgressView(OrivStrings.preparingTrackerProtection) }
                    if let error = adBlocker.cnamePreparationError { OrivErrorLabel(error) }
                }
                if !adBlocker.regularExceptions.isEmpty {
                    DisclosureGroup("Allowed sites (\(adBlocker.regularExceptions.count))") {
                        ForEach(adBlocker.regularExceptions.sorted(), id: \.self) { host in
                            HStack {
                                Text(host).lineLimit(1)
                                Spacer()
                                Button("Remove") { adBlocker.removeRegularException(host) }.orivButton(.secondary)
                                    .accessibilityLabel("Remove exception for \(host)")
                            }
                        }
                    }
                }
            }
            SettingsGroup("Browsing data", scope: profileScope,
                          detail: "Clearing history also clears Archived tabs and Earlier tabs, and reaches your other devices when Sync is on.") {
                LabeledContent("Cookies and offline storage") {
                    Button("Manage Website Data…") {
                        dataSheet = DataSheet(id: .websiteData, session: controller.session)
                    }.orivButton(.secondary)
                }
                LabeledContent("History and caches") {
                    Button("Clear Browsing Data…") {
                        dataSheet = DataSheet(id: .clearBrowsingData, session: controller.session)
                    }.orivButton(.destructive)
                }
            }
            SettingsGroup("Site permissions", scope: syncedScope) {
                if controller.session.settings.rules.isEmpty {
                    Text("No site permissions saved.").foregroundStyle(theme.textSecondary)
                } else {
                    DisclosureGroup("Saved permissions (\(controller.session.settings.rules.count))") {
                        ForEach(controller.session.settings.rules.keys.sorted(), id: \.self) { origin in
                            LabeledContent {
                                Button("Reset") { controller.session.settings.removeRule(origin) }.orivButton(.secondary)
                                    .accessibilityLabel("Reset site permissions for \(origin)")
                            } label: {
                                Text(origin).lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }
                }
            }
        }
    }

    private var aboutPanel: some View {
        SettingsForm {
            SettingsGroup(AppIdentity.name, detail: "Oriv uses the web engine supplied by macOS. Install macOS and Safari updates for WebKit fixes and media support.") {
                LabeledContent("Version", value: "\(runtime.appVersion) (\(runtime.appBuild))")
                LabeledContent("Build", value: AppIdentity.channel)
                LabeledContent("macOS", value: runtime.operatingSystem)
                LabeledContent("WebKit", value: runtime.webKitBuild)
                LabeledContent("Protection list version", value: AdBlocker.rulesVersion)
            }.textSelection(.enabled)
            if AppUpdater.shared.isAvailable {
                @Bindable var updater = AppUpdater.shared
                SettingsGroup("Updates", detail: "Oriv checks oriv.dev for a new version about once a day. New versions download in the background and install the next time Oriv quits or relaunches. Your tabs reopen.") {
                    Toggle("Check for updates automatically", isOn: $updater.automaticallyChecks)
                    Toggle("Download and install updates automatically", isOn: $updater.automaticallyInstalls)
                        .disabled(!updater.automaticallyChecks)
                    if let version = updater.readyVersion {
                        Button("Relaunch to Update to Oriv \(version)") { updater.relaunchToUpdate() }.orivButton(.primary)
                    } else {
                        Button("Check for Updates…") { updater.checkForUpdates() }.orivButton(.secondary)
                            .disabled(!updater.canCheckForUpdates)
                    }
                }
            }
            SettingsGroup("Open source") {
                Button("Acknowledgments…") { acknowledgments = true }.orivButton(.secondary)
            }
            if AppIdentity.isDevelopment {
                SettingsGroup("Development build") {
                    Text("This build keeps its browsing profiles and website data separate from the installed Oriv release.")
                        .foregroundStyle(theme.textSecondary)
                }
            }
        }
    }
}

struct SettingsForm<Content: View>: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.snapshotUnscrolled) private var unscrolled
    @Environment(\.settingsTarget) private var target
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewBuilder let content: () -> Content

    var body: some View {
        Group {
            if unscrolled {
                // Natural height, as inside the scroll view; overflow is clipped, not squeezed.
                form.fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 0, maxHeight: .infinity, alignment: .top).clipped()
            } else {
                ScrollViewReader { reader in
                    ScrollView { form }.scrollEdgeEffectStyle(.soft, for: .top)
                        .task(id: target) {
                            guard let target else { return }
                            withAnimation(reduceMotion ? nil : OrivMotion.standard) { reader.scrollTo(target.group, anchor: .center) }
                        }
                        // Another pane resizes the window as it opens, which can leave that scroll short.
                        .onScrollGeometryChange(for: [CGSize].self) { [$0.containerSize, $0.contentSize] } action: { _, _ in
                            if let target { reader.scrollTo(target.group, anchor: .center) }
                        }
                }
            }
        }
        .font(OrivType.body)
        .foregroundStyle(theme.text)
        .tint(theme.accent)
        .labeledContentStyle(SettingsLabelStyle())
        .toggleStyle(SettingsToggleStyle())
        .pickerStyle(.menu)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: MacSettingsLayout.groupGap, content: content)
            .padding(.horizontal, MacSettingsLayout.formHorizontalInset)
            .padding(.vertical, MacSettingsLayout.formVerticalInset)
    }
}

private struct SettingsLabelStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: OrivSpacing.medium) {
            configuration.label
            Spacer(minLength: 0)
            configuration.content
        }
    }
}

private struct SettingsToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(isOn: configuration.$isOn) {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
    }
}

struct SettingsGroup<Content: View>: View {
    @Environment(\.browserTheme) private var theme
    let title: String
    var scope: String?
    var detail: String?
    var marker: String?
    /// Names the group for Settings search when its heading can change.
    var anchor: String?
    @Environment(\.settingsTarget) private var target
    @AccessibilityFocusState private var headingFocused: Bool
    @ViewBuilder let content: () -> Content

    init(_ title: String, scope: String? = nil, detail: String? = nil, marker: String? = nil,
         anchor: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.scope = scope
        self.detail = detail
        self.marker = marker
        self.anchor = anchor
        self.content = content
    }

    var body: some View {
        let found = target?.group == (anchor ?? title)
        VStack(alignment: .leading, spacing: MacSettingsLayout.headingGap) {
            HStack(alignment: .firstTextBaseline) {
                if let marker { heading.browserGeometryMarker(marker) }
                else { heading }
                Spacer(minLength: OrivSpacing.small)
                if let scope {
                    Text(scope).font(OrivType.caption).foregroundStyle(theme.textSecondary)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(2)
                }
            }
            // Rows are separated by hairlines, as in System Settings, so a long group scans row by row.
            Group(subviews: content()) { rows in
                VStack(alignment: .leading, spacing: MacSettingsLayout.rowGap) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { SettingsRowDivider() }
                        row
                    }
                }
            }
            if let detail {
                Text(detail).font(OrivType.caption).foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsGroupSurface(found: found)
        .accessibilityElement(children: .contain)
        .browserGeometryMarker("settingsFoundGroup", when: found)
        .onChange(of: target, initial: true) { if found { headingFocused = true } }
        .id(anchor ?? title)
    }

    private var heading: some View {
        Text(title).font(OrivType.headline).layoutPriority(1).accessibilityAddTraits(.isHeader)
            .accessibilityFocused($headingFocused)
    }
}

extension View {
    /// `found` outlines the group a search result opened.
    func settingsGroupSurface(found: Bool = false) -> some View { modifier(SettingsGroupSurface(found: found)) }
}

/// The hairline between two rows of a Settings group; stronger with Increase Contrast.
struct SettingsRowDivider: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.chromeContrastOverride) private var captureContrast

    var body: some View {
        let increased = (captureContrast ?? systemContrast) == .increased
        Rectangle().fill(theme.separator)
            .frame(height: increased ? OrivOutline.enhanced : OrivOutline.hairline)
            .accessibilityHidden(true)
    }
}

private struct SettingsGroupSurface: ViewModifier {
    @Environment(\.browserTheme) private var theme
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.chromeContrastOverride) private var captureContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let found: Bool

    func body(content: Content) -> some View {
        let increased = (captureContrast ?? systemContrast) == .increased
        let shape = RoundedRectangle(cornerRadius: OrivRadius.panel)
        content.padding(.horizontal, MacSettingsLayout.groupHorizontalInset)
            .padding(.vertical, MacSettingsLayout.groupVerticalInset)
            .background(theme.surfaceRaised, in: shape)
            .overlay { shape.strokeBorder(theme.separator, lineWidth: increased ? 1.5 : 0.5) }
            .overlay { shape.strokeBorder(theme.accent, lineWidth: 2).opacity(found ? 1 : 0) }
            .animation(reduceMotion ? nil : OrivMotion.standard, value: found)
    }
}

/// A native pop-up exposes both its label and AppKit's standard AX press action.
struct BrowsingPreferencePicker<Value: Equatable>: View {
    let title: String
    @Binding var selection: Value
    let options: [Value]
    let label: (Value) -> String

    var body: some View {
        LabeledContent {
            Popup(title: title, selection: $selection, options: options, label: label)
                .fixedSize()
        } label: {
            Text(title).accessibilityHidden(true)
        }
    }

    private struct Popup: NSViewRepresentable {
        let title: String
        @Binding var selection: Value
        let options: [Value]
        let label: (Value) -> String

        func makeNSView(context: Context) -> Control {
            let button = Control(frame: .zero, pullsDown: false)
            button.setAccessibilityLabel(title)
            button.target = button
            button.action = #selector(Control.choose)
            return button
        }

        func updateNSView(_ button: Control, context: Context) {
            let titles = options.map(label)
            if button.itemTitles != titles {
                button.removeAllItems()
                button.addItems(withTitles: titles)
            }
            button.selectItem(at: options.firstIndex(of: selection) ?? -1)
            button.onSelect = { index in
                if options.indices.contains(index) { selection = options[index] }
            }
        }

        final class Control: NSPopUpButton {
            var onSelect: ((Int) -> Void)?
            @objc func choose() { onSelect?(indexOfSelectedItem) }
        }
    }
}

/// AppKit owns the icon, label and accent rendering for each selection item.
private struct SettingsToolbar: NSViewRepresentable {
    let panes: [SettingsPane]
    let selection: SettingsPane
    let opaqueBackground: Bool
    let increasedContrast: Bool
    let opaqueColor: Color
    let select: (SettingsPane) -> Void

    func makeNSView(context: Context) -> ToolbarHost { ToolbarHost() }
    func updateNSView(_ view: ToolbarHost, context: Context) {
        view.panes = panes
        view.selection = selection
        view.select = select
        view.opaqueBackground = opaqueBackground
        view.increasedContrast = increasedContrast
        view.opaqueColor = opaqueColor
        view.installToolbar()
    }

    final class ToolbarHost: NSView, NSToolbarDelegate {
        var panes: [SettingsPane] = []
        var selection = SettingsPane.general
        var select: ((SettingsPane) -> Void)?
        var opaqueBackground = true
        var increasedContrast = false
        var opaqueColor = Color(nsColor: .windowBackgroundColor)
        private var sizedPane: SettingsPane?
        private var appliedBackground: Color?
        private var appliedBackgroundOnce = false
        private lazy var settingsToolbar: NSToolbar = {
            let toolbar = NSToolbar(identifier: "OrivSettings")
            toolbar.delegate = self
            toolbar.autosavesConfiguration = false
            toolbar.allowsUserCustomization = false
            toolbar.displayMode = .iconAndLabel
            return toolbar
        }()

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            appliedBackgroundOnce = false
            installToolbar()
        }

        func installToolbar() {
            guard let window, !panes.isEmpty else { return }
            let identifiers = panes.map(\.identifier)
            if window.toolbar !== settingsToolbar {
                window.toolbarStyle = .preference
                window.styleMask.insert(.fullSizeContentView)
                window.titlebarAppearsTransparent = true
                window.title = "\(AppIdentity.name) Settings"
                window.setAccessibilityIdentifier("orivSettingsWindow")
                window.toolbar = settingsToolbar
            }
            // Assign window state only when it changes: each assignment invalidates the hosting
            // view's environment, which re-runs this update and loops on heavy panes.
            if window.isOpaque != opaqueBackground { window.isOpaque = opaqueBackground }
            let background: Color? = opaqueBackground ? opaqueColor : nil
            if !appliedBackgroundOnce || appliedBackground != background {
                appliedBackgroundOnce = true
                appliedBackground = background
                window.backgroundColor = background.map { NSColor($0) } ?? .clear
            }
            let separator: NSTitlebarSeparatorStyle = increasedContrast ? .line : .none
            if window.titlebarSeparatorStyle != separator { window.titlebarSeparatorStyle = separator }
            resizeWindow(for: selection, in: window)
            if settingsToolbar.itemIdentifiers != identifiers { settingsToolbar.itemIdentifiers = identifiers }
            if settingsToolbar.selectedItemIdentifier != selection.identifier {
                settingsToolbar.selectedItemIdentifier = selection.identifier
            }
        }

        private func resizeWindow(for pane: SettingsPane, in window: NSWindow) {
            guard sizedPane != pane else { return }
            sizedPane = pane
            // Wait for the new pane's layout and preserve the native toolbar's position.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window, self.sizedPane == pane else { return }
                let available = (window.screen ?? NSScreen.main)?.visibleFrame
                let height = min(pane.windowHeight, available?.height ?? pane.windowHeight)
                var frame = window.frame
                frame.origin.y = frame.maxY - height
                frame.size.height = height
                if let available, !BackgroundUIMode.isEnabled {
                    frame.origin.y = max(available.minY, min(frame.minY, available.maxY - height))
                }
                window.setFrame(frame, display: true)
            }
        }

        func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { panes.map(\.identifier) }
        func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { panes.map(\.identifier) }
        func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { panes.map(\.identifier) }

        func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                     willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
            guard let pane = panes.first(where: { $0.identifier == identifier }) else { return nil }
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = pane.title
            item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
            item.target = self
            item.action = #selector(selectItem(_:))
            return item
        }

        @objc private func selectItem(_ item: NSToolbarItem) {
            if let pane = panes.first(where: { $0.identifier == item.itemIdentifier }) { select?(pane) }
        }
    }
}
