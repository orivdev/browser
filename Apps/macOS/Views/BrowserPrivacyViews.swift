import BrowserCore
import BrowserEngine
import SwiftUI
import WebKit

struct SiteInformationView: View {
    @Environment(\.browserTheme) private var theme
    @FocusState private var cameraFocused: Bool
    let session: BrowserSession
    let tab: BrowserTab
    private var rule: SiteRule { session.settings.rule(for: tab.url, isPrivate: tab.isPrivate) }
    var body: some View {
        let connection = ConnectionCue(tab, includeRecording: false)
        OrivPopover(title: connection.label, symbol: connection.symbol, titleInk: connection.color(theme), width: 330) {
            Text(tab.url.flatMap(SiteOrigin.init)?.displayName ?? "No website open").font(OrivType.headline).textSelection(.enabled)
            Text(tab.isSecure ? "WebKit reports HTTPS with secure page content. This does not verify the site’s identity or claims." : "An encrypted connection with fully secure content has not been confirmed. Check the address before sharing sensitive information.")
                .font(OrivType.caption).foregroundStyle(theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            if let url = tab.url, SiteOrigin(url) != nil {
                Divider()
                permission("Camera", path: \.camera, url: url)
                    .focused($cameraFocused)
                permission("Microphone", path: \.microphone, url: url)
                Picker("Location", selection: Binding(get: { rule.location }, set: {
                    var updated = rule; updated.location = $0; session.settings.setRule(updated, for: url, isPrivate: tab.isPrivate)
                })) { ForEach(LocationPermission.allCases) { Text($0.rawValue).tag($0) } }.focusable()
                Toggle("Allow automatic pop-ups", isOn: Binding(get: { rule.allowsAutomaticPopups }, set: {
                    var updated = rule; updated.allowsAutomaticPopups = $0; session.settings.setRule(updated, for: url, isPrivate: tab.isPrivate)
                })).tint(theme.accent).focusable()
                Text("Ask uses WebKit and macOS permission prompts. Changes apply to this exact site and port. Reload for pop-up changes.")
                    .font(OrivType.caption).foregroundStyle(theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                if tab.needsReloadToApply { ReloadToApplyRow(tab: tab) { tab.reload() } }
                if tab.isCapturingCamera || tab.isCapturingMicrophone {
                    Label("This tab is using camera or microphone", systemImage: "record.circle.fill").foregroundStyle(theme.danger)
                    Button("Stop Camera and Microphone") { tab.stopCapture() }.orivButton(.secondary).focusable()
                }
                Button("Reset Site Permissions") { session.settings.setRule(SiteRule(), for: url, isPrivate: tab.isPrivate); tab.stopCapture() }.orivButton(.secondary).focusable()
                if tab.isPrivate {
                    Text("Private site settings are forgotten when the last private tab closes.").font(OrivType.caption)
                        .foregroundStyle(theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
            .defaultFocus($cameraFocused, true)
            .browserGeometryMarker("siteInformationPanelGeometry")
    }
    private func permission(_ title: String, path: WritableKeyPath<SiteRule, SitePermission>, url: URL) -> some View {
        Picker(title, selection: Binding(get: { rule[keyPath: path] }, set: {
            var updated = rule; updated[keyPath: path] = $0; session.settings.setRule(updated, for: url, isPrivate: tab.isPrivate)
        })) { ForEach(SitePermission.allCases) { Text($0.rawValue).tag($0) } }.focusable()
    }
}

struct WebsiteDataView: View {
    @Environment(\.browserTheme) private var theme
    let manager: WebsiteDataManager
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var pending: [WKWebsiteDataRecord] = []
    @State private var confirm = false
    @Environment(\.dismiss) private var dismiss
    private var records: [WKWebsiteDataRecord] { manager.records.filter { query.isEmpty || $0.displayName.localizedCaseInsensitiveContains(query) } }
    var body: some View {
        // Closing always works. Only what changes the data waits for it.
        OrivSheet(title: OrivStrings.websiteData,
                  subtitle: "Removing cookies and offline storage may sign you out or delete a site’s offline work.",
                  height: 520, busy: manager.isWorking && !manager.records.isEmpty) {
            OrivSearchField(text: $query, shortcut: "⌘F", focused: searchFocused, focus: $searchFocused) {
                TextField(OrivStrings.search("websites"), text: $query).focused($searchFocused)
                    .accessibilityIdentifier("websiteDataSearchField")
            }
            .modifier(FindShortcut { searchFocused = true })
            List(records, id: \.displayName) { record in
                HStack {
                    VStack(alignment: .leading, spacing: OrivSpacing.xs) {
                        Text(record.displayName)
                        Text(OrivStrings.count(record.dataTypes.count, "storage type", "storage types"))
                            .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                    }
                    Spacer()
                    Button("Remove…", role: .destructive) { pending = [record]; confirm = true }.orivButton(.destructive)
                        .disabled(manager.isWorking)
                        .accessibilityLabel("Remove data for \(record.displayName)")
                }.padding(.vertical, OrivSpacing.xs)
            }
            .listStyle(.inset).scrollContentBackground(.hidden)
            .overlay { placeholder }
        } actions: {
            HStack(spacing: OrivSpacing.small) {
                Button("Refresh") { Task { await manager.refresh() } }.orivButton(.secondary).disabled(manager.isWorking)
                if !manager.records.isEmpty {
                    Text(OrivStrings.count(manager.records.count, "website", "websites"))
                        .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                }
            }
            // It takes the free room, so it starts at the leading edge.
            .frame(maxWidth: .infinity, alignment: .leading).layoutPriority(1)
            Button(OrivStrings.removeAll, role: .destructive) { pending = manager.records; confirm = true }
                .orivButton(.destructive).fixedSize().disabled(manager.isWorking || manager.records.isEmpty)
            OrivSheetDone { dismiss() }.fixedSize()
        }
            .task { await manager.refresh() }
            .confirmationDialog("Remove website data?", isPresented: $confirm) {
                Button("Remove Data", role: .destructive) { let selected = pending; pending = []; Task { await manager.remove(selected) } }
            } message: {
                Text("This removes stored data for \(OrivStrings.count(pending.count, "website", "websites")). This can’t be undone. Open sites may create new data; close their tabs first.")
            }
    }

    @ViewBuilder private var placeholder: some View {
        if manager.records.isEmpty {
            if manager.isWorking { BrowserEmptyState(loading: "Loading website data…") } else { BrowserEmptyState("No website data yet.") }
        } else if records.isEmpty {
            BrowserEmptyState(noResultsFor: query)
        }
    }
}

struct ClearBrowsingDataView: View {
    @Environment(\.browserTheme) private var theme
    let session: BrowserSession
    @State private var hours = 1
    @State private var clearHistory = true
    @State private var clearCache = false
    @State private var clearSites = false
    @State private var clearPermissions = false
    @State private var confirm = false
    @State private var working = false
    @Environment(\.dismiss) private var dismiss
    /// What goes with history whatever the time range, said before the person chooses.
    static let historyNote = "Clearing history also clears Recently Closed, Archived tabs and Earlier tabs. If Sync is on, the history is removed from your other devices too."

    var body: some View {
        OrivSheet(title: "Clear browsing data", busy: working) {
            Group {
                Picker("Time range", selection: $hours) {
                    Text("Last hour").tag(1); Text("Last 24 hours").tag(24); Text("Last 7 days").tag(168); Text("All time").tag(0)
                }
                Toggle("Browsing history", isOn: $clearHistory).tint(theme.accent)
                Toggle("Cached website files", isOn: $clearCache).tint(theme.accent)
                Toggle("Cookies and website data", isOn: $clearSites).tint(theme.accent)
                Toggle(OrivStrings.sitePermissionsZoomAndHiddenParts, isOn: $clearPermissions).tint(theme.accent)
            }.disabled(working)
            if clearHistory {
                Text(Self.historyNote).font(OrivType.body).foregroundStyle(theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            Text("Website data includes logins and offline work. WebKit applies the time range to stored records, which may contain older content. Open tabs, bookmarks and downloaded files remain.")
                .font(OrivType.body).foregroundStyle(theme.textSecondary).fixedSize(horizontal: false, vertical: true)
        } actions: {
            OrivSheetCancel(isDefault: true) { dismiss() }
            Button(OrivStrings.clearSelectedData, role: .destructive) { confirm = true }
                .orivButton(.destructive)
                .disabled(working || !clearHistory && !clearCache && !clearSites && !clearPermissions)
        }
            .confirmationDialog("Clear selected browsing data?", isPresented: $confirm) {
                Button("Clear Data", role: .destructive) {
                    working = true
                    Task {
                        let since = hours == 0 ? Date.distantPast : Date.now.addingTimeInterval(-Double(hours) * 3600)
                        if clearHistory { session.clearHistory(since: since) }
                        if clearPermissions { session.settings.clearRules(); session.livePages.forEach { $0.stopCapture() } }
                        if clearCache || clearSites { await session.websiteData.clear(since: since, cacheOnly: !clearSites) }
                        if clearCache || clearSites { await session.siteIcons.clear() }
                        working = false; dismiss()
                    }
                }
            } message: { Text(Self.question(history: clearHistory, siteSettings: clearPermissions)) }
    }

    static func question(history: Bool, siteSettings: Bool) -> String {
        (["This can’t be undone."] + (history ? [historyNote] : []) + (siteSettings ? [OrivStrings.clearsSiteSettingsEverywhere] : [])
            + ["Close website tabs first to prevent them from recreating data."]).joined(separator: " ")
    }
}
