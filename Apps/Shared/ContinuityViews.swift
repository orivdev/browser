import SwiftUI
import BrowserCore
import BrowserEngine

struct ContinuitySettingsView: View {
    @Environment(\.browserTheme) private var theme
    let continuity: BrowserContinuity
    @State private var deviceName: String

    init(continuity: BrowserContinuity) {
        self.continuity = continuity
        // The field shows the name from its first frame. Later changes never replace what's being typed.
        _deviceName = State(initialValue: continuity.state.deviceName)
    }

    var body: some View {
        pane.onChange(of: continuity.state.deviceName) { old, new in if deviceName == old { deviceName = new } }
    }

    @ViewBuilder private var pane: some View {
        #if os(macOS)
        SettingsForm {
            SettingsGroup(OrivStrings.sync, scope: "All profiles on this Mac", detail: syncDetail) {
                macStatus
                syncSwitch
            }
            SettingsGroup("This device", scope: continuity.state.enabled ? "Synced" : nil) {
                macDeviceName
                handoffSwitch
            }
            SettingsGroup("Stays on this device") { localData }
        }
        #else
        Form {
            Section {
                syncSwitch
            } footer: {
                Text(syncDetail)
            }.listRowBackground(theme.surfaceRaised)
            Section("Status") { status }.listRowBackground(theme.surfaceRaised)
            Section("This device") {
                deviceNameControls
                handoffSwitch
            }.listRowBackground(theme.surfaceRaised)
            Section("Stays on this device") { localData }.listRowBackground(theme.surfaceRaised)
        }.formStyle(.grouped).orivListStyle(theme)
            .navigationTitle(OrivStrings.sync).navigationBarTitleDisplayMode(.inline)
        #endif
    }

    #if os(macOS)
    /// One row: what sync is doing, with Sync Now when it can run.
    @ViewBuilder private var macStatus: some View {
        let ready = continuity.isConfigured
        HStack(alignment: .firstTextBaseline, spacing: OrivSpacing.small) {
            Image(systemName: !ready ? "exclamationmark.icloud" : continuity.state.enabled ? "checkmark.icloud" : "icloud.slash")
                .foregroundStyle(theme.textSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                Text(continuity.status).accessibilityIdentifier("continuityStatus")
                if let date = continuity.state.lastSync {
                    Text("Last synced \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                }
            }
            Spacer(minLength: OrivSpacing.small)
            if ready {
                Button { Task { await continuity.syncNow() } } label: {
                    HStack { Text(OrivStrings.syncNow); if continuity.isSyncing { ProgressView().controlSize(.small) } }
                }
                .orivButton(.secondary)
                .disabled(!continuity.state.enabled || continuity.isSyncing)
                .help("Sync runs while Oriv is active and resumes when you return.")
            }
        }
    }

    /// The name other devices see, saved with Return or Save.
    private var macDeviceName: some View {
        LabeledContent("Device name") {
            HStack(spacing: OrivSpacing.small) {
                TextField("Device name", text: $deviceName, prompt: Text("Name")).labelsHidden()
                    // oriv:raw-metric Fits a typical Mac name without stretching across the group.
                    .frame(width: 220)
                    .accessibilityIdentifier("continuityDeviceName")
                    .accessibilityLabel("Device name").onSubmit { saveDeviceName() }
                Button("Save") { saveDeviceName() }
                    .orivButton(.secondary)
                    .disabled(!deviceNameChanged)
                    .accessibilityLabel("Save Device Name")
            }
        }
    }
    #endif

    private var deviceNameChanged: Bool {
        deviceName != continuity.state.deviceName && !deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && deviceName.count <= 80
    }

    private func saveDeviceName() {
        guard deviceNameChanged else { return }
        continuity.setDeviceName(deviceName)
    }

    private let syncDetail = "Uses your private iCloud database. Turning sync off pauses this device and retains existing copies. History deletions sync when your devices reconnect."

    private var syncSwitch: some View {
        SettingRow(detail: "Keep bookmarks, history, profiles, regular tabs and browser preferences available on your Mac and iPhone.") {
            // Wrap actor-isolated setters to avoid Xcode 26's method-reference reabstraction crash.
            Toggle(Self.syncToggleTitle, isOn: Binding(get: { continuity.state.enabled }, set: { continuity.setEnabled($0) })).tint(theme.accent)
                .disabled(!continuity.isConfigured || !continuity.canSave)
                .accessibilityIdentifier("continuityEnabled")
        }
    }

    @ViewBuilder private var status: some View {
        Text(continuity.status).accessibilityIdentifier("continuityStatus")
        if let date = continuity.state.lastSync {
            LabeledContent("Last successful sync", value: date.formatted(date: .abbreviated, time: .shortened))
        }
        SettingRow(detail: "Sync runs while Oriv is active and resumes when you return. Tabs on other devices reflect their last sync.") {
            Button { Task { await continuity.syncNow() } } label: {
                HStack { Text(OrivStrings.syncNow); if continuity.isSyncing { ProgressView().controlSize(.small) } }
            }.disabled(!continuity.state.enabled || continuity.isSyncing || !continuity.isConfigured)
        }
    }

    @ViewBuilder private var deviceNameControls: some View {
        LabeledContent("Device name") {
            TextField("Device name", text: $deviceName, prompt: Text("Name")).labelsHidden().multilineTextAlignment(.trailing)
                .accessibilityIdentifier("continuityDeviceName")
                .accessibilityLabel("Device name").onSubmit { continuity.setDeviceName(deviceName) }
        }
        Button("Save Device Name") { saveDeviceName() }
            .disabled(!deviceNameChanged)
    }

    private var handoffSwitch: some View {
        SettingRow(detail: "Continue your current regular page on a nearby device signed in to the same Apple Account. Opens a new tab in the matching profile.") {
            Toggle(Self.handoffToggleTitle, isOn: Binding(get: { continuity.isConfigured && continuity.state.handoffEnabled }, set: { continuity.setHandoff($0) })).tint(theme.accent)
                .disabled(!continuity.isConfigured || !continuity.canSave)
        }
    }

    #if os(macOS)
    private static let syncToggleTitle = "Sync this Mac"
    private static let handoffToggleTitle = "Allow Handoff"
    #else
    private static let syncToggleTitle = OrivStrings.sync
    private static let handoffToggleTitle = "Handoff"
    #endif

    private var passwordsNote: String { Self.passwordsNote(orivSyncs: OrivPasswords.shared.isEnabled && OrivPasswords.shared.syncsWithICloud) }
    /// Oriv Passwords has a vault of its own in iCloud, which the switch above never stops.
    static func passwordsNote(orivSyncs: Bool) -> String {
        orivSyncs
            ? "Oriv Passwords syncs with iCloud on its own, even when this is off. Passwords and passkeys in Apple Passwords sync with iCloud Keychain."
            : "Passwords and passkeys in Apple Passwords sync with iCloud Keychain, separately from Oriv."
    }

    @ViewBuilder private var localData: some View {
        #if os(macOS)
        SettingRow(detail: passwordsNote) {
            Text("Website logins and cookies, private tabs, form drafts, downloads, device permissions and profile selection. Archiving a profile is local to this device.")
                .font(OrivType.detail).foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        #else
        Text("Website logins and cookies, private tabs, form drafts, downloads, device permissions and profile selection. Archiving a profile is local to this device.")
        Text(passwordsNote)
            .font(OrivType.caption).foregroundStyle(theme.textSecondary)
        #endif
    }
}

struct OtherDeviceTabsView: View {
    @Environment(\.browserTheme) private var theme
    let continuity: BrowserContinuity
    var search = ""
    let open: (ContinuityPage) -> Void
    @State private var notice: OrivNotice?
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif
    private var devices: [ContinuityDevice] { continuity.state.devices.filter { $0.id != continuity.state.deviceID } }
    private func tabs(_ profile: ContinuityProfile, _ device: ContinuityDevice) -> [TabRecord] {
        continuity.state.tabs(for: profile.id, device: device.id).filter { tab in
            search.isEmpty || tab.title.localizedCaseInsensitiveContains(search) || (tab.url?.absoluteString.localizedCaseInsensitiveContains(search) ?? false)
        }
    }
    var body: some View {
        Group {
            if !continuity.isConfigured {
                BrowserEmptyState(ContinuityError.unavailable.localizedDescription)
            } else if !continuity.state.enabled {
                BrowserEmptyState("Turn on sync to see tabs from your other devices.") { setupAction }
            } else if devices.isEmpty {
                BrowserEmptyState("No other devices yet. Turn on sync with the same Apple Account on your other device.")
            } else if !search.isEmpty && devices.allSatisfy({ device in continuity.state.profiles.allSatisfy { tabs($0, device).isEmpty } }) {
                BrowserEmptyState(noResultsFor: search)
            } else {
                List {
                    #if os(macOS)
                    LibraryListTop()
                    #endif
                    ForEach(devices) { device in
                        Section {
                            ForEach(continuity.state.profiles) { profile in
                                let matches = tabs(profile, device)
                                if !matches.isEmpty {
                                    if continuity.state.profiles.count > 1 {
                                        Text(profile.name).font(OrivType.caption.weight(.medium)).foregroundStyle(theme.textSecondary).modifier(DeviceRow())
                                    }
                                    let context = URLDisplay.Context(matches.compactMap { tab in tab.url.map { (tab.title, $0) } })
                                    ForEach(matches) { tab in
                                        let show = {
                                            if let page = ContinuityPage(url: tab.url, title: tab.title, profile: profile.browserProfile, isPrivate: false) { open(page) }
                                        }
                                        Button(action: show) {
                                            PageRowContent(title: tab.title, url: tab.url, context: context)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                #if os(iOS)
                                                .frame(minHeight: OrivTarget.touch.height)
                                                #else
                                                .padding(.vertical, OrivSpacing.xxs)
                                                #endif
                                                .contentShape(Rectangle())
                                        }.orivButton(.quiet).modifier(DeviceRow())
                                            .accessibilityHint("Opens a new regular tab in \(profile.name)")
                                            .contextMenu {
                                                if let url = tab.url { PageRowMenu(url: url, notice: $notice, openInNewTab: show) }
                                            }
                                    }
                                }
                            }
                            if continuity.state.profiles.allSatisfy({ continuity.state.tabs(for: $0.id, device: device.id).isEmpty }) {
                                BrowserEmptyState("No open tabs at last sync.").modifier(DeviceRow()).listRowSeparator(.hidden)
                            }
                        } header: {
                            HStack(alignment: .firstTextBaseline) {
                                Text(device.name)
                                Spacer()
                                Text(device.updatedAt.formatted(.relative(presentation: .named))).font(OrivType.caption).foregroundStyle(theme.textSecondary)
                            }.accessibilityElement(children: .combine)
                        }
                    }
                }
                #if os(iOS)
                .orivListStyle(theme)
                #else
                .libraryListStyle()
                #endif
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .orivNotice($notice)
            #if os(iOS)
            .background(theme.surface).navigationBarTitleDisplayMode(.inline)
            #else
            .background(theme.canvas)
            #endif
            .navigationTitle(OrivStrings.otherDevices)
    }
    @ViewBuilder private var setupAction: some View {
        #if os(macOS)
        Button(OrivStrings.setupSyncInSettings) {
            SettingsNavigation.main.show(.continuity)
            openSettings()
        }.orivButton(.secondary)
        #else
        NavigationLink(OrivStrings.setupSync) { ContinuitySettingsView(continuity: continuity).modifier(MobileSheetDone()) }
        #endif
    }
}

/// iPhone's lists sit on raised cards. The Mac's Library rows are bare.
private struct DeviceRow: ViewModifier {
    @Environment(\.browserTheme) private var theme

    func body(content: Content) -> some View {
        #if os(iOS)
        content.listRowBackground(theme.surfaceRaised)
        #else
        content
        #endif
    }
}

@MainActor final class HandoffPublisher {
    private var activity: NSUserActivity?
    private var page: ContinuityPage?
    private var type = ""
    private var hasTitle = false
    /// Some pages change their title every second, and each activity is offered to the person's other devices.
    private(set) lazy var titleDelay = ChangeDelay(pause: .seconds(5), limit: .seconds(10)) { [weak self] in self?.publish() }
    var makeCurrent: (NSUserActivity) -> Void = { $0.becomeCurrent() }

    func update(_ page: ContinuityPage?, type: String) {
        var renamed = self.page
        if let page { renamed?.title = page.title }
        let onlyTitle = page != nil && renamed == page && self.type == type
        self.page = page; self.type = type
        // A page's first title usually comes just after its address, and goes out at once.
        if onlyTitle, hasTitle { titleDelay.schedule(); return }
        hasTitle = onlyTitle
        publish()
    }
    private func publish() {
        titleDelay.cancel()
        activity?.invalidate(); activity = nil
        guard let page else { return }
        let next = NSUserActivity(activityType: type)
        next.title = page.title; next.webpageURL = page.url; next.userInfo = page.userInfo
        next.requiredUserInfoKeys = Set(page.userInfo.keys)
        next.isEligibleForHandoff = true; next.isEligibleForSearch = false; next.isEligibleForPublicIndexing = false
        #if os(iOS)
        next.isEligibleForPrediction = false
        #endif
        activity = next; makeCurrent(next)
    }
}

struct BrowserHandoff: ViewModifier {
    let continuity: BrowserContinuity
    let session: BrowserSession
    let profile: BrowserProfile
    let open: (ContinuityPage) -> Void
    @Environment(\.scenePhase) private var phase
    @State private var publisher = HandoffPublisher()
    #if os(iOS)
    /// A page handed off before sync finished verifying the account, as at a cold launch.
    @State private var pendingIncoming: (page: ContinuityPage, received: Date)?
    #endif
    private var page: ContinuityPage? {
        guard phase == .active, continuity.canHandoff, let tab = session.selectedTab else { return nil }
        return ContinuityPage(url: tab.url, title: tab.title, profile: profile, isPrivate: tab.isPrivate)
    }
    func body(content: Content) -> some View {
        content.onChange(of: page, initial: true) { _, value in publisher.update(value, type: continuity.activityType) }
            .onDisappear { publisher.update(nil, type: continuity.activityType) }
            // On Mac the app delegate takes the page, so it needs no open window.
            #if os(iOS)
            .onContinueUserActivity(continuity.activityType) { activity in
                guard let page = ContinuityPage(userInfo: activity.userInfo) else { return }
                if continuity.canHandoff { open(page) }
                else if continuity.awaitsHandoffAccount { pendingIncoming = (page, .now) }
            }
            .onChange(of: continuity.canHandoff) { _, ready in
                guard ready, let pending = pendingIncoming else { return }
                pendingIncoming = nil
                // Opening a page long after the tap would be a surprise.
                if pending.received.timeIntervalSinceNow > -60 { open(pending.page) }
            }
            #endif
    }
}

struct SendPageMenu: View {
    let continuity: BrowserContinuity
    let session: BrowserSession
    let profile: BrowserProfile?
    private var page: ContinuityPage? {
        guard let profile, let tab = session.selectedTab else { return nil }
        return ContinuityPage(url: tab.url, title: tab.title, profile: profile, isPrivate: tab.isPrivate)
    }
    var body: some View {
        if continuity.canSendPage, let page {
            if continuity.otherDevices.count == 1, let device = continuity.otherDevices.first {
                Button("Open on \(device.name)", systemImage: "paperplane") { continuity.sendPage(page, to: device.id) }
            } else {
                #if os(macOS)
                Menu("Open on iPhone", systemImage: "paperplane") { destinations(page) }
                #else
                Menu("Open on Mac", systemImage: "paperplane") { destinations(page) }
                #endif
            }
        }
    }
    private func destinations(_ page: ContinuityPage) -> some View {
        ForEach(continuity.otherDevices) { device in
            Button(device.name) { continuity.sendPage(page, to: device.id) }
        }
    }
}

struct ContinuityNotice: View {
    let text: String

    var body: some View {
        OrivBanner(text, tone: .success).accessibilityAddTraits(.updatesFrequently)
    }
}

struct DeleteProfileConfirmation: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let profile: BrowserProfile
    let confirm: () -> Void

    var body: some View {
        OrivSheet(title: "Delete \(profile.name)?", size: .small) {
            Text("This permanently deletes this profile’s tabs, history, bookmarks, website data, and synced records. Deletion reaches other devices when they sync. This can’t be undone.")
                .font(OrivType.body).fixedSize(horizontal: false, vertical: true)
        } actions: {
            OrivSheetCancel(isDefault: true) { dismiss() }
            Button(OrivStrings.deleteProfile, role: .destructive) { dismiss(); confirm() }
                .orivButton(.destructive)
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
    }
}
