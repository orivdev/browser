import SwiftUI
import BrowserCore
import BrowserEngine
import WebKit

struct MobileLibraryView: View {
    @Environment(\.browserTheme) private var theme
    let controller: MobileController
    let profiles: MobileProfiles

    /// The line under Library and Downloads while files are coming in.
    static func downloading(_ count: Int) -> String? {
        count == 0 ? nil : OrivStrings.count(count, "download in progress", "downloads in progress")
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { MobileSavedPages(controller: controller, history: false) } label: { rowLabel(OrivStrings.bookmarks, "bookmark", theme) }
                    NavigationLink { MobileSavedPages(controller: controller, history: true) } label: { rowLabel(OrivStrings.history, "clock", theme) }
                    NavigationLink {
                        MobileOtherDevices(controller: controller, profiles: profiles)
                    } label: { rowLabel(OrivStrings.otherDevices, "laptopcomputer.and.iphone", theme) }
                    NavigationLink { MobileEarlierTabs(controller: controller) } label: { rowLabel(OrivStrings.earlierTabs, "calendar", theme) }
                        .accessibilityIdentifier("libraryEarlierTabs")
                    NavigationLink { MobileDownloadsView(downloads: controller.downloads) } label: {
                        SettingRow(detail: Self.downloading(controller.activeDownloads)) {
                            rowLabel(OrivStrings.downloads, "arrow.down.circle", theme)
                        }
                    }
                }.listRowBackground(theme.surfaceRaised)
                if OrivPasswords.shared.isEnabled {
                    Section {
                        NavigationLink { MobilePasswordsView(passwords: .shared, open: { controller.route($0) }) } label: { rowLabel("Passwords", "key", theme) }
                            .accessibilityIdentifier("libraryPasswords")
                    }.listRowBackground(theme.surfaceRaised)
                }
                Section {
                    NavigationLink { MobileSettingsView(controller: controller, profiles: profiles) } label: { rowLabel("Settings", "gearshape", theme) }
                }.listRowBackground(theme.surfaceRaised)
            }.orivListStyle(theme).navigationTitle("Library").navigationBarTitleDisplayMode(.inline)
                .modifier(MobileSheetDone())
        }
    }
}

/// Library in the page menu and the tab grid's menu, with a line while files are coming in.
struct MobileLibraryMenuItem: View {
    let controller: MobileController

    var body: some View {
        Button { controller.sheet = .library } label: {
            Label("Library", systemImage: "books.vertical")
            if let downloading = MobileLibraryView.downloading(controller.activeDownloads) { Text(downloading) }
        }
        .accessibilityIdentifier("openLibrary")
    }
}

/// The shared list, with the search field this device puts above every list.
private struct MobileOtherDevices: View {
    let controller: MobileController
    let profiles: MobileProfiles
    @State private var query = ""

    private var hasTabs: Bool {
        let state = profiles.continuity.state
        return profiles.continuity.isConfigured && state.enabled && !profiles.continuity.otherDevices.isEmpty
    }

    var body: some View {
        OtherDeviceTabsView(continuity: profiles.continuity, search: query.trimmingCharacters(in: .whitespacesAndNewlines)) { page in
            controller.sheet = nil
            // Dismiss before replacing the sheet's profile owner.
            Task { @MainActor in try? await Task.sleep(for: .milliseconds(350)); profiles.openContinuityPage(page) }
        }
        .modifier(MobileListSearch(query: $query, prompt: OrivStrings.search("other devices"), isShown: hasTabs))
        .modifier(MobileSheetDone())
    }
}

private struct MobileEarlierTabs: View {
    let controller: MobileController
    @State private var query = ""

    var body: some View {
        EarlierTabsView(session: controller.session, search: query.trimmingCharacters(in: .whitespacesAndNewlines)) { tab in
            controller.session.openEarlierTab(tab); controller.sheet = nil
        } openAll: { tabs in
            controller.session.reopenEarlierTabs(tabs); controller.sheet = .tabs
        }
        .modifier(MobileListSearch(query: $query, prompt: OrivStrings.search("earlier tabs"), isShown: true))
        .modifier(MobileSheetDone())
    }
}

/// Search in the same place above every list: hidden until the list is pulled down.
///
/// At accessibility text sizes it stays open. iOS then gives a field that can hide too little height, takes
/// that for being half hidden and fades its symbol and hint away. A smaller text size doesn't change that.
struct MobileListSearch: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var query: String
    let prompt: String
    var isShown = true

    @ViewBuilder func body(content: Content) -> some View {
        if isShown {
            content.searchable(text: $query, placement: .navigationBarDrawer(displayMode: typeSize.isAccessibilitySize ? .always : .automatic), prompt: prompt)
        } else {
            content
        }
    }
}

struct MobileSavedPages: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Bindable var controller: MobileController
    let history: Bool
    @State private var query = ""
    @State private var historyOffset = 0
    @State private var confirmClear = false
    @State private var siteToForget: BrowserSite?
    @State private var cleared = 0
    private let historyPageSize = 100
    private var title: String { history ? OrivStrings.history : OrivStrings.bookmarks }
    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func matches(_ title: String, _ url: URL) -> Bool { search.isEmpty || title.localizedCaseInsensitiveContains(search) || url.absoluteString.localizedCaseInsensitiveContains(search) }

    var body: some View {
        List {
            if history { historyRows } else { bookmarkRows }
        }
        .orivListStyle(theme).navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .modifier(MobileListSearch(query: $query, prompt: OrivStrings.search(title.lowercased())))
        .modifier(MobileSheetDone())
        .mobileUndo(history ? nil : controller.bookmarkUndo)
        .orivNotice($controller.notice)
        .onChange(of: query) { _, _ in historyOffset = 0 }
        .onChange(of: controller.session.historyRevision) { _, _ in
            if history && controller.session.historyPage(search: search, offset: historyOffset, limit: 1).isEmpty { historyOffset = 0 }
        }
        .confirmationDialog("Clear all browsing history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button(OrivStrings.clearHistory, role: .destructive) { controller.session.clearHistory(); cleared += 1 }
                .accessibilityIdentifier("confirmClearHistory")
        } message: { Text(Self.clearMessage) }
        .forgetSiteAlert($siteToForget, session: controller.session) { reason in
            controller.notice = OrivNotice(message: "\(OrivStrings.couldNot("forget this site")). \(reason)", tone: .danger)
        }
        .sensoryFeedback(.success, trigger: cleared)
    }

    static let clearMessage = "This also clears Recently Closed and Earlier tabs. If Sync is on, the history is removed from your other devices too. Bookmarks and website logins stay. This can’t be undone."

    @ViewBuilder private var historyRows: some View {
        let page = controller.session.historyPage(search: search, offset: historyOffset, limit: historyPageSize + 1)
        let entries = Array(page.prefix(historyPageSize))
        if entries.isEmpty { empty(isEmpty: controller.session.historyCount == 0) }
        let context = URLDisplay.Context(entries.map { ($0.title, $0.url) })
        ForEach(HistoryDay.group(entries)) { day in
            Section(day.title) {
                ForEach(day.entries) { entry in
                    link(entry.title, url: entry.url, context: context, time: entry.visitedAt,
                         removeTitle: OrivStrings.removeFromHistory,
                         remove: { controller.session.removeHistory(entry.id) },
                         forget: controller.session.forgettableSite(forHistoryURL: entry.url).map { site in { siteToForget = site } })
                        .listRowBackground(theme.surfaceRaised)
                        // There's no way back, so a long swipe alone must not remove it.
                        .swipeActions(allowsFullSwipe: false) {
                            Button("Delete", systemImage: "trash", role: .destructive) { controller.session.removeHistory(entry.id) }
                                .accessibilityLabel(OrivStrings.removeFromHistory)
                        }
                }
            }
        }
        if historyOffset > 0 || page.count > historyPageSize {
            HStack {
                Button("Previous Page") { historyOffset -= historyPageSize }.disabled(historyOffset == 0)
                Spacer()
                Button("Next Page") { historyOffset += historyPageSize }.disabled(page.count <= historyPageSize)
            }.buttonStyle(.borderless).listRowBackground(theme.surfaceRaised)
        }
        if controller.session.historyCount > 0 {
            DestructiveRow(title: OrivStrings.clearHistoryPrompt) { confirmClear = true }
                .listRowBackground(theme.surfaceRaised).accessibilityIdentifier("clearHistory")
        }
    }

    @ViewBuilder private var bookmarkRows: some View {
        let entries = controller.session.bookmarks.filter { matches($0.title, $0.url) }
        if entries.isEmpty { empty(isEmpty: controller.session.bookmarks.isEmpty) }
        let context = URLDisplay.Context(entries.map { ($0.title, $0.url) })
        ForEach(entries) { entry in
            link(entry.title, url: entry.url, context: context, removeTitle: OrivStrings.removeBookmark,
                 remove: { controller.session.removeBookmark(entry.id) })
                .listRowBackground(theme.surfaceRaised)
                // Undo follows, so a long swipe may do it at once.
                .swipeActions(allowsFullSwipe: true) {
                    Button("Delete", systemImage: "trash", role: .destructive) { controller.session.removeBookmark(entry.id) }
                        .accessibilityLabel(OrivStrings.removeBookmark)
                }
        }
    }

    @ViewBuilder private func empty(isEmpty: Bool) -> some View {
        Group {
            if isEmpty {
                BrowserEmptyState(history ? "No history yet. Private tabs aren’t included." : "No bookmarks yet. Choose Add Bookmark in the page menu to save a page.")
            } else {
                BrowserEmptyState(noResultsFor: search)
            }
        }
        .listRowBackground(theme.surfaceRaised).listRowSeparator(.hidden)
    }

    private func link(_ title: String, url: URL, context: URLDisplay.Context, time: Date? = nil, removeTitle: String,
                      remove: @escaping () -> Void, forget: (() -> Void)? = nil) -> some View {
        Button { controller.open(url) } label: {
            let shown = time?.formatted(date: .omitted, time: .shortened)
            // At the largest sizes the time goes under the page, so it never squeezes the title.
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: OrivSpacing.xxs))
                : AnyLayout(HStackLayout(spacing: OrivSpacing.medium))
            layout {
                PageRowContent(title: title, url: url, context: context).frame(maxWidth: .infinity, alignment: .leading)
                if let shown {
                    Text(shown).font(OrivType.caption.monospacedDigit()).foregroundStyle(theme.textSecondary).fixedSize()
                }
            }
            .frame(minHeight: OrivTarget.touch.height)
        }.contextMenu {
            PageRowMenu(url: url, notice: $controller.notice,
                        openInNewTab: { controller.session.openSavedPage(url, inNewTab: true); controller.sheet = nil },
                        removeTitle: removeTitle, remove: remove, forget: forget)
        }
    }
}

/// A view of its own, so counting duplicates doesn't make the whole grid follow every tab's address.
private struct TabTidyingItems: View {
    let controller: MobileController
    let isPrivate: Bool
    var body: some View {
        let session = controller.session, duplicates = session.duplicateTabIDs(isPrivate: isPrivate)
        Menu("Sort Tabs", systemImage: "arrow.up.arrow.down") {
            ForEach(TabSort.allCases) { sort in Button(sort.label) { session.sortTabs(by: sort, isPrivate: isPrivate) } }
        }
        .disabled(session.tabs.count { $0.isPrivate == isPrivate && !$0.isPinned } < 2)
        if !duplicates.isEmpty {
            Button(duplicates.count == 1 ? "Close Duplicate Tab" : "Close \(duplicates.count) Duplicate Tabs", systemImage: "square.on.square.dashed") {
                controller.close(duplicates)
            }
        }
    }
}

struct MobileTabsView: View {
    @Environment(\.browserTheme) private var theme
    let controller: MobileController
    let profiles: MobileProfiles
    let dismissGrid: () -> Void
    let onPull: (CGFloat, Bool) -> Void
    var onPinch: ((BrowserTab, CGFloat, Bool) -> Void)? = nil
    var presented = true
    var visible = true
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    var reduceMotionOverride:Bool? = nil
    private var reduceMotion:Bool { reduceMotionOverride ?? systemReduceMotion }
    @State private var query = ""
    @State private var searching = false
    @State private var privateMode = false
    private var modeTabs: [BrowserTab] { controller.session.orderedTabs.filter { $0.isPrivate == privateMode } }
    var body: some View {
        let matches = modeTabs.filter {
            query.isEmpty || $0.displayTitle.localizedCaseInsensitiveContains(query) || $0.hostname.localizedCaseInsensitiveContains(query)
        }
        NavigationStack {
            MobileTabGrid(controller: controller, profiles: profiles, tabs: matches,
                largeText: typeSize.isAccessibilitySize, reduceMotion: reduceMotion, open: { tab in controller.tabPresentation.pendingSelection = tab.id; dismissGrid() }, onPull: onPull, onPinch: onPinch, presented:presented, visible:visible)
                // UIKit keeps a prewarmed collection mounted across presentations.
                // Give each browsing mode its own collection identity so hidden
                // cells from the other mode cannot survive a mode change.
                .id(privateMode)
                .background(theme.canvas)
                .overlay {
                    if presented && matches.isEmpty {
                        Group {
                            if query.isEmpty { BrowserEmptyState(privateMode ? "No private tabs." : "No tabs.") }
                            else { BrowserEmptyState(noResultsFor: query) }
                        }
                            .padding(OrivSpacing.large)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottom) {
                    if presented && controller.hasFloatingNotice { MobileFloatingNotices(controller: controller) }
                }
                .modifier(OrivNoticeFeedback(notice: presented ? controller.notice : nil))
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $query, isPresented: $searching, placement: .toolbar, prompt: OrivStrings.searchTabs)
                .toolbar(removing: .search)
                .onAppear { privateMode = controller.session.selectedTab?.isPrivate == true }
                .onChange(of:presented) { _, visible in if visible { privateMode = controller.session.selectedTab?.isPrivate == true } }
                .onChange(of:controller.session.selectedTab?.isPrivate) { _, value in if !presented { privateMode = value == true } }
                .toolbar(visible ? .visible : .hidden, for: .navigationBar, .bottomBar)
                .toolbarColorScheme(presented ? controller.appearance.colorScheme : nil, for: .navigationBar, .bottomBar)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            MobileLibraryMenuItem(controller: controller)
                            Menu("Recently Closed Tabs") { recentlyClosed }
                            Divider()
                            TabTidyingItems(controller: controller, isPrivate: privateMode)
                            Button("Close All Tabs", role: .destructive) { closeModeTabs() }
                        } label: { BarButtonIcon(symbol: "ellipsis", secondary: true, width: OrivTarget.touch.width) }
                            .accessibilityLabel("Tab actions").menuOrder(.fixed).tint(.primary)
                    }
                    if typeSize.isAccessibilitySize {
                        ToolbarItem(placement: .principal) { profilePicker }
                    }
                    DefaultToolbarItem(kind: .search, placement: .topBarTrailing)
                    ToolbarItem(placement: .bottomBar) { gridControls }.sharedBackgroundVisibility(.hidden)
                }
        }
    }
    private var gridControls: some View {
        HStack(spacing: OrivSpacing.small) {
            BarButton {
                Button { controller.newTab(isPrivate: privateMode) } label: {
                    BarButtonIcon(symbol: "plus")
                }
                .accessibilityLabel(privateMode ? "New Private Tab" : "New Tab")
                .contextMenu { recentlyClosed }.menuOrder(.fixed)
            }
            Spacer(minLength: 0)
            Picker("Browsing mode", selection: $privateMode) {
                Text("Tabs").tag(false)
                Text("Private").tag(true)
            }
            .pickerStyle(.segmented)
            .frame(width: typeSize.isAccessibilitySize ? 164 : 124)
            .frame(minHeight: OrivTarget.touch.height)
            .accessibilityIdentifier("tabGridMode")
            if !typeSize.isAccessibilitySize { profilePicker }
            Spacer(minLength: 0)
            BarButton {
                Button(action: finishBrowsingMode) {
                    BarButtonIcon(symbol: "checkmark")
                }
                .accessibilityLabel("Done").accessibilityIdentifier("tabGridDone")
                .contextMenu { Button("Close All Tabs", role: .destructive) { closeModeTabs() } }.menuOrder(.fixed)
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var recentlyClosed: some View {
        if controller.session.recentlyClosedTabs.isEmpty { Text("No Recently Closed Tabs") }
        ForEach(controller.session.recentlyClosedTabs) { record in
            Button(record.title.isEmpty ? "New Tab" : record.title) { controller.session.reopenClosedTab(record.id); dismissGrid() }
        }
    }
    private func finishBrowsingMode() {
        if controller.session.selectedTab?.isPrivate != privateMode {
            if let tab = modeTabs.first { controller.tabPresentation.pendingSelection = tab.id }
            else { controller.tabPresentation.pendingNewTab = privateMode }
        }
        dismissGrid()
    }
    private func closeModeTabs() { controller.close(modeTabs.map(\.id), confirmAll: true) }
    @ViewBuilder private var profileChoices: some View {
        ForEach(profiles.profiles.filter { $0.archivedAt == nil }) { profile in
            Button {
                guard controller.profileID != profile.id else { return }
                controller.sheet = nil
                profiles.select(profile); profiles.current.sheet = .tabs
            } label: {
                Label {
                    Text(profile.name)
                } icon: {
                    controller.profileID == profile.id ? Image(systemName: "checkmark") : profile.displayIcon.image(pointSize: 17)
                }
            }
        }
        if profiles.externalPrivate != nil {
            Button(OrivStrings.externalPrivateTabs, systemImage: controller.profileID == nil ? "checkmark" : "eyeglasses") {
                guard controller.profileID != nil else { return }
                controller.sheet = nil
                profiles.showExternalPrivate()
                profiles.current.sheet = .tabs
            }
        }
        Divider()
        Button("Manage Profiles…", systemImage: "person.crop.circle") { controller.sheet = .profiles }
    }

    private var profilePicker: some View {
        let profile = profiles.profiles.first { $0.id == controller.profileID }
        let name = profile?.name ?? OrivStrings.externalPrivateTabs
        return Menu {
            profileChoices
        } label: {
            HStack(spacing: OrivSpacing.xs) {
                Group {
                    if let profile { ProfileIconView(icon: profile.displayIcon) } else { Image(systemName: "eyeglasses") }
                }
                    .foregroundStyle(theme.profileInk(profile?.color))
                Text(name).font(OrivType.detail.weight(.semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down").font(OrivType.caption)
            }
            .padding(.horizontal, OrivSpacing.small)
            .frame(minHeight: OrivTarget.touch.height)
        }
        .accessibilityLabel("Profile").accessibilityValue(name)
        .accessibilityIdentifier("tabGridProfile")
        .menuOrder(.fixed).tint(theme.text).modifier(OrivMaterial.control())
    }
}

struct MobileDownloadsView: View {
    @Environment(\.browserTheme) private var theme
    let downloads: MobileDownloads
    @State private var pendingDelete: MobileDownloads.Entry?
    @State private var confirmClear = false
    /// What had finished when the question opened. One that finishes behind it hasn't been seen.
    @State private var askedToClear: Set<UUID> = []

    var body: some View {
        List {
            if downloads.entries.isEmpty {
                BrowserEmptyState("No downloads yet. Save files you want to keep to Files.")
                    .listRowBackground(theme.surfaceRaised).listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(downloads.entries) { entry in
                        row(entry).listRowBackground(theme.surfaceRaised)
                            .swipeActions(allowsFullSwipe: false) {
                                if !entry.isActive {
                                    Button("Delete", systemImage: "trash", role: .destructive) { delete(entry) }
                                }
                            }
                    }
                } footer: {
                    Text("Downloads are kept until you close Oriv. Save the ones you want to keep to Files.")
                }
                if downloads.entries.contains(where: \.isFinished) {
                    Section {
                        DestructiveRow(title: "Clear Finished…") {
                            askedToClear = Set(downloads.entries.filter(\.isFinished).map(\.id))
                            confirmClear = true
                        }
                            .accessibilityIdentifier("clearFinishedDownloads")
                    }.listRowBackground(theme.surfaceRaised)
                }
            }
        }
        .orivListStyle(theme).navigationTitle(OrivStrings.downloads).navigationBarTitleDisplayMode(.inline)
        .modifier(MobileSheetDone())
        .confirmationDialog(pendingDelete.map { "Delete “\($0.name)”?" } ?? "",
                            isPresented: Binding { pendingDelete != nil } set: { if !$0 { pendingDelete = nil } },
                            titleVisibility: .visible, presenting: pendingDelete) { entry in
            Button("Delete", role: .destructive) { downloads.remove([entry.id]) }
        } message: { _ in Text("Copies you saved to Files stay. This can’t be undone.") }
        .confirmationDialog("Clear finished downloads?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear Finished", role: .destructive) {
                downloads.remove(downloads.entries.filter { $0.isFinished && askedToClear.contains($0.id) }.map(\.id))
            }
        } message: { Text("Copies you saved to Files stay. Files you haven’t saved are deleted. This can’t be undone.") }
    }

    /// Only a finished file is worth asking about. A failed or cancelled one has nothing left.
    private func delete(_ entry: MobileDownloads.Entry) {
        if entry.url == nil { downloads.remove([entry.id]) } else { pendingDelete = entry }
    }

    private func row(_ entry: MobileDownloads.Entry) -> some View {
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                Text(entry.name).font(OrivType.bodyEmphasized).foregroundStyle(theme.text)
                Text(entry.url == nil ? entry.status : "Ready").font(OrivType.detail).foregroundStyle(theme.textSecondary)
            }
            .accessibilityElement(children: .combine)
            if entry.isActive {
                Group {
                    if entry.totalBytes > 0 { ProgressView(value: Double(entry.bytesReceived), total: Double(max(entry.totalBytes, entry.bytesReceived))).tint(theme.accent) }
                    else { ProgressView() }
                }
                .accessibilityLabel("Downloading \(entry.name)")
                Text(Self.size(entry)).font(OrivType.caption.monospacedDigit()).foregroundStyle(theme.textSecondary)
            }
            let buttons = buttons(entry)
            if !buttons.isEmpty {
                HStack(spacing: OrivSpacing.larger) {
                    ForEach(buttons, id: \.title) { button in
                        Button(button.title, action: button.perform)
                            .frame(minHeight: OrivTarget.touch.height).contentShape(Rectangle())
                            .accessibilityLabel("\(button.title), \(entry.name)")
                    }
                }
                // Borderless, so a tap elsewhere in the row does nothing.
                .buttonStyle(.borderless).tint(theme.accent)
            }
            if let url = entry.url {
                ShareLink("Save to Files or Share", item: url)
                    .buttonStyle(.borderless).tint(theme.accent)
                    .frame(minHeight: OrivTarget.touch.height).contentShape(Rectangle())
            }
        }
        .padding(.vertical, OrivSpacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func buttons(_ entry: MobileDownloads.Entry) -> [(title: String, perform: () -> Void)] {
        if entry.isActive { [("Cancel", { downloads.cancel(entry.id) })] }
        else if entry.canResume { [("Resume", { downloads.resume(entry.id) }), ("Cancel", { downloads.cancel(entry.id) })] }
        else if entry.canRetry { [(OrivStrings.tryAgain, { downloads.retry(entry.id) })] }
        else { [] }
    }

    /// “3.1 MB of 8 MB”, or only what has arrived when the site didn't say how long the file is.
    static func size(_ entry: MobileDownloads.Entry) -> String {
        func text(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        return entry.totalBytes >= entry.bytesReceived && entry.totalBytes > 0
            ? "\(text(entry.bytesReceived)) of \(text(entry.totalBytes))" : text(entry.bytesReceived)
    }
}

extension MobileDownloads.Entry {
    /// Nothing more will happen to it on its own, and there's nothing to resume.
    var isFinished: Bool { !isActive && !canResume }
}

extension MobileDownloads {
    /// Takes downloads off the list with Oriv's own copies of their files.
    func remove(_ ids: [UUID]) {
        for id in ids {
            guard let entry = entries.first(where: { $0.id == id }), !entry.isActive else { continue }
            // Lets go of anything kept to resume it. A finished one has nothing.
            cancel(id)
            if let folder = entry.url?.deletingLastPathComponent(), folder.lastPathComponent == id.uuidString {
                try? FileManager.default.removeItem(at: folder)
            }
        }
        entries.removeAll { ids.contains($0.id) && !$0.isActive }
    }
}

/// Library and settings rows: quiet icons, primary text.
func rowLabel(_ title: String, _ symbol: String, _ theme: Theme) -> some View {
    Label { Text(title).foregroundStyle(theme.text) } icon: { Image(systemName: symbol).foregroundStyle(theme.textSecondary) }
}

/// Snapshots only already-loaded tabs; never creates a WebView or starts background loads.
struct MobileTabThumbnail: View {
    @Environment(\.browserTheme) private var theme
    let tab: BrowserTab
    var presentation: MobileTabPresentation? = nil
    @State private var image: UIImage?
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                theme.surface
                if let image = presentation?.images[tab.id] ?? image {
                    Image(uiImage: image).resizable().scaledToFill().frame(width: geometry.size.width, height: geometry.size.height, alignment: .top).clipped()
                } else {
                    VStack(spacing: OrivSpacing.large) { SiteIdentity(url: tab.url, size: 48, isPrivate: tab.isPrivate); Text(tab.displayTitle).font(OrivType.title).lineLimit(2).multilineTextAlignment(.center).foregroundStyle(theme.text) }.padding()
                }
            }
        }.accessibilityHidden(true)
            .task(id: "\(tab.documentRevision)-\(presentation?.cacheRevision ?? 0)") {
                if let presentation { presentation.capture(tab); return }
                guard tab.hasLoaded else { return }
                let configuration = WKSnapshotConfiguration(); configuration.snapshotWidth = 360
                image = try? await tab.webView.takeSnapshot(configuration: configuration)
            }
    }
}
