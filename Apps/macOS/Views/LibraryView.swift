import BrowserCore
import BrowserEngine
import SwiftUI

struct LibraryView: View {
    @Environment(\.browserTheme) private var theme
    let controller: BrowserController
    var profiles: BrowserProfiles? = nil
    @State var section: LibrarySection
    @FocusState private var focusedSection: LibrarySection?
    @FocusState private var searchFocused: Bool
    @State private var search = ""
    @State private var historyOffset = 0
    @State private var confirmClear = false
    @State private var confirmClearArchive = false
    @State private var siteToForget: BrowserSite?
    @State private var forgetError: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings
    private var archivePolicy: AutoArchivePolicy { profiles?.autoArchive ?? .never }

    private var bookmarks: [Bookmark] { controller.savedBookmarks.filter { matches($0.title, $0.url) } }
    private let historyPageSize = 100
    private func count(for section: LibrarySection) -> Int? {
        switch section {
        case .bookmarks: controller.savedBookmarks.count
        case .history: controller.session.historyCount
        case .archived: controller.session.archivedTabs.count
        case .downloads: controller.downloads.items.count
        case .earlier, .devices: nil
        }
    }
    private var count: Int { count(for: section) ?? 0 }

    private var subtitle: String? {
        switch section {
        case .bookmarks, .history, .downloads: nil
        case .archived: "Tabs closed after going unused"
        case .earlier: "Open at the end of each day"
        case .devices: "Last synced tabs"
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sectionNavigation
            Divider()
            VStack(spacing: 0) {
                HStack(alignment: .top) {
                    OrivSheetHeader(title: section.title, subtitle: subtitle)
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }.padding(.horizontal, OrivSpacing.xl).padding(.top, OrivSpacing.larger).padding(.bottom, OrivSpacing.large)

                if section != .downloads {
                    OrivSearchField(text: $search, focused: searchFocused, onClear: { searchFocused = true }) {
                        TextField("Search \(section.title.lowercased())", text: $search)
                            .focused($searchFocused).accessibilityIdentifier("librarySearchField")
                    }
                    .padding(.horizontal, OrivSpacing.xl).padding(.bottom, OrivSpacing.medium)
                }
                Divider()
                contents.frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                if controller.session.canUndoBookmarkRemoval {
                    OrivBanner(message: "Bookmark removed", dismiss: { controller.session.dismissBookmarkUndo() }) {
                        Button("Undo") { controller.session.undoBookmarkRemoval() }.orivButton(.link)
                    }
                }
                HStack {
                    if section == .history && count > 0 {
                        Text("Private tabs aren’t included").font(OrivType.caption).foregroundStyle(theme.secondaryText)
                        Spacer()
                        Button(OrivStrings.clearHistoryPrompt, role: .destructive) { confirmClear = true }.orivButton(.destructive)
                    } else if section == .archived {
                        // With nothing archived and the setting off, the empty state already says so.
                        if count > 0 || archivePolicy != .never {
                            Text(archiveStatus).font(OrivType.caption).foregroundStyle(theme.secondaryText)
                        }
                        Spacer()
                        if count > 0 {
                            Button("Clear Archive…", role: .destructive) { confirmClearArchive = true }.orivButton(.destructive)
                        }
                    } else if section == .earlier {
                        Text(EarlierTabsView.footnote).font(OrivType.caption).foregroundStyle(theme.secondaryText)
                        Spacer()
                    } else if section == .downloads {
                        Text("Downloads are kept for this session").font(OrivType.caption).foregroundStyle(theme.secondaryText)
                        Spacer()
                        if controller.downloads.canRemoveFinished {
                            Button("Clear Finished") { controller.downloads.removeFinished() }
                        }
                    } else {
                        Text(section == .bookmarks ? "Save a page with ⌘D" : "Private tabs aren’t included")
                            .font(OrivType.caption).foregroundStyle(theme.secondaryText)
                        Spacer()
                    }
                }.padding(.horizontal, OrivSpacing.xl).frame(height: 48)
            }.background(theme.canvas)
        }
        .frame(width: 760, height: 540)
        .onChange(of: section) { _, _ in search = ""; historyOffset = 0 }
        .onChange(of: search) { _, _ in historyOffset = 0 }
        .onChange(of: controller.session.historyRevision) { _, _ in
            if controller.session.historyPage(search: search, offset: historyOffset, limit: 1).isEmpty { historyOffset = 0 }
        }
        .confirmationDialog("Clear archived tabs?", isPresented: $confirmClearArchive) {
            Button("Clear Archive", role: .destructive) { controller.session.clearArchivedTabs() }
        } message: { Text("Archived tabs can’t be reopened after this. Your history keeps the pages you visited.") }
        .confirmationDialog("Clear browsing history?", isPresented: $confirmClear) {
            Button(OrivStrings.clearHistory, role: .destructive) { controller.session.clearHistory() }
        } message: { Text("This removes your history list. Bookmarks and website login data will remain.") }
        .forgetSiteAlert($siteToForget, session: controller.session) { forgetError = $0 }
        .alert("Unable to forget site", isPresented: Binding(get: { forgetError != nil }, set: { if !$0 { forgetError = nil } })) {
            Button("OK") { forgetError = nil }
        } message: { Text(forgetError ?? "") }
    }

    private var sectionNavigation: some View {
        VStack(spacing: OrivSpacing.xs) {
            ForEach(LibrarySection.allCases) { item in
                Button { section = item } label: {
                    HStack(spacing: OrivSpacing.small) {
                        HStack(spacing: OrivSpacing.small) {
                            // One width, so every title starts at the same place.
                            Image(systemName: item.symbol).frame(width: OrivLayout.sectionSymbolWidth)
                            Text(item.title)
                        }
                            .font(section == item ? OrivType.bodyEmphasized : OrivType.body)
                            .foregroundStyle(section == item ? theme.text : theme.textSecondary)
                        Spacer(minLength: 0)
                        if let count = count(for: item), count > 0 {
                            Badge(text: count.formatted(), kind: .count, padsLabel: false)
                        }
                    }
                    .padding(.horizontal, OrivLayout.rowInset)
                    .frame(minHeight: OrivLayout.listRowHeight)
                    .modifier(ListSelection(selected: section == item))
                    .contentShape(Rectangle())
                }
                .orivButton(.quiet)
                .focusable()
                .focused($focusedSection, equals: item)
                .accessibilityAddTraits(section == item ? [.isSelected] : [])
            }
            Spacer(minLength: 0)
        }
        .onMoveCommand { direction in
            guard let focusedSection, let index = LibrarySection.allCases.firstIndex(of: focusedSection) else { return }
            let offset: Int
            switch direction {
            case .up: offset = -1
            case .down: offset = 1
            default: return
            }
            let destination = index + offset
            guard LibrarySection.allCases.indices.contains(destination) else { return }
            section = LibrarySection.allCases[destination]
            self.focusedSection = section
        }
        .padding(.top, OrivSpacing.medium)
        .padding(.horizontal, OrivSpacing.small)
        .frame(width: 174)
        .background(theme.surface)
    }

    @ViewBuilder private var contents: some View {
        switch section {
        case .devices:
            if let profiles { OtherDeviceTabsView(continuity: profiles.continuity, search: search) { page in dismiss(); profiles.openContinuityPage(page) } }
        case .bookmarks:
            if count == 0 {
                BrowserEmptyState("No bookmarks yet. Save a page with ⌘D.")
            } else if bookmarks.isEmpty {
                BrowserEmptyState("No results for “\(search)”.")
            } else {
                let context = URLDisplay.Context(bookmarks.map { ($0.title, $0.url) })
                List(bookmarks) { bookmark in
                    HStack(spacing: OrivSpacing.medium) {
                        pageRow(bookmark.title, url: bookmark.url, context: context)
                        Button { controller.session.removeBookmark(bookmark.id) } label: {
                            Image(systemName: "trash").font(OrivType.caption).frame(width: OrivTarget.macMinimum.width, height: OrivTarget.macMinimum.height)
                        }.buttonStyle(.borderless).foregroundStyle(theme.secondaryText)
                            .accessibilityLabel("Remove bookmark for \(bookmark.title)")
                    }
                }.libraryListStyle()
            }
        case .history:
            let page = controller.session.historyPage(search: search, offset: historyOffset, limit: historyPageSize + 1)
            let history = Array(page.prefix(historyPageSize))
            if count == 0 {
                BrowserEmptyState("No history yet. Regular pages you visit appear here.")
            } else if history.isEmpty {
                BrowserEmptyState("No results for “\(search)”.")
            } else {
                let context = URLDisplay.Context(history.map { ($0.title, $0.url) })
                List {
                    ForEach(HistoryDay.group(history)) { day in
                        Section(day.title) {
                            ForEach(day.entries) { entry in
                                HStack(spacing: OrivSpacing.medium) {
                                    pageRow(entry.title, url: entry.url, context: context)
                                    Text(entry.visitedAt, format: .dateTime.hour().minute())
                                        .font(OrivType.caption.monospacedDigit()).foregroundStyle(theme.secondaryText).fixedSize()
                                        .help(entry.visitedAt.formatted(date: .complete, time: .shortened))
                                    Button { controller.session.removeHistory(entry.id) } label: { Image(systemName: "xmark").font(OrivIcon.close).frame(width: OrivTarget.macMinimum.width, height: OrivTarget.macMinimum.height) }
                                        .buttonStyle(.borderless).foregroundStyle(theme.secondaryText).accessibilityLabel("Remove \(entry.title) from history")
                                }
                                .contextMenu {
                                    if let site = controller.session.forgettableSite(forHistoryURL: entry.url) {
                                        Button("Forget This Site…", role: .destructive) { siteToForget = site }
                                    }
                                }
                            }
                        }
                    }
                    if historyOffset > 0 || page.count > historyPageSize {
                        HStack {
                            Button("Previous Page") { historyOffset -= historyPageSize }.disabled(historyOffset == 0)
                            Spacer()
                            Button("Next Page") { historyOffset += historyPageSize }.disabled(page.count <= historyPageSize)
                        }.buttonStyle(.borderless)
                    }
                }.libraryListStyle()
            }
        case .archived:
            let archived = controller.session.archivedTabs.filter { item in
                item.record.url.map { matches(item.record.title, $0) } ?? false
            }
            if count == 0 {
                if archivePolicy == .never {
                    BrowserEmptyState("Auto-archive is off. Choose when unused tabs are closed in Settings → General → Tabs.") {
                        Button("Open Settings…") { dismiss(); openSettings() }
                    }
                } else {
                    BrowserEmptyState("No archived tabs yet. Tabs you haven’t used for \(archivePolicy.durationText) appear here.")
                }
            } else if archived.isEmpty {
                BrowserEmptyState("No results for “\(search)”.")
            } else {
                let context = URLDisplay.Context(archived.compactMap { item in item.record.url.map { (item.record.title, $0) } })
                List(archived) { item in
                    if let url = item.record.url {
                        HStack(spacing: OrivSpacing.medium) {
                            Button {
                                controller.session.reopenArchivedTab(item.id)
                                dismiss()
                            } label: {
                                PageRowContent(title: item.record.title, url: url, context: context)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, OrivSpacing.xxs).contentShape(Rectangle())
                            }.orivButton(.quiet).help("Reopen \(url.absoluteString)")
                                .accessibilityHint("Reopens this tab")
                            Text(item.archivedAt, format: .dateTime.month(.abbreviated).day())
                                .font(OrivType.caption).foregroundStyle(theme.secondaryText).fixedSize()
                            Button { controller.session.removeArchivedTab(item.id) } label: {
                                Image(systemName: "xmark").font(OrivIcon.close).frame(width: OrivTarget.macMinimum.width, height: OrivTarget.macMinimum.height)
                            }.buttonStyle(.borderless).foregroundStyle(theme.secondaryText)
                                .accessibilityLabel("Remove \(item.record.title) from archived tabs")
                        }
                        .contextMenu {
                            if let site = controller.session.forgettableSite(forHistoryURL: url) {
                                Button("Forget This Site…", role: .destructive) { siteToForget = site }
                            }
                        }
                    }
                }.libraryListStyle()
            }
        case .earlier:
            EarlierTabsView(session: controller.session, search: search) { tab in
                controller.session.openEarlierTab(tab); dismiss()
            } openAll: { tabs in
                controller.reopenEarlierTabs(tabs); dismiss()
            }
        case .downloads:
            if controller.downloads.items.isEmpty {
                BrowserEmptyState("No downloads yet. Save a file from a page to see it here.")
            } else {
                List(controller.downloads.items) { item in
                    HStack(spacing: OrivSpacing.medium) {
                        Image(systemName: item.isFailed ? "exclamationmark.triangle" : "doc")
                            .font(.system(size: OrivIcon.rail)).foregroundStyle(theme.secondaryText).frame(width: 32)
                        VStack(alignment: .leading, spacing: OrivSpacing.xs) {
                            Text(item.name).font(OrivType.bodyEmphasized).lineLimit(1)
                            Text(item.status).font(OrivType.caption).foregroundStyle(theme.secondaryText)
                            if !item.isFinished && item.temporaryURL != nil {
                                if let fraction = item.fractionCompleted { ProgressView(value: fraction).frame(maxWidth: 260) }
                                else { ProgressView().controlSize(.small) }
                                Text(item.totalBytes > 0 ? "\(ByteCountFormatter.string(fromByteCount: item.bytesReceived, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: item.totalBytes, countStyle: .file))" : ByteCountFormatter.string(fromByteCount: item.bytesReceived, countStyle: .file))
                                    .font(OrivType.caption).foregroundStyle(theme.secondaryText)
                            }
                            if item.isPrivate { Badge(text: "Private download", kind: .privateBrowsing) }
                        }
                        Spacer()
                        if item.status == "Completed", let url = item.destination {
                            Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                                Image(systemName: "magnifyingglass").frame(width: 28, height: 28)
                            }.buttonStyle(.borderless).accessibilityLabel("Show \(item.name) in Finder").help("Show in Finder")
                        } else if item.canResume {
                            Button("Resume") { controller.downloads.resume(item) }.buttonStyle(.borderless)
                            Button("Cancel") { controller.downloads.cancel(item) }.buttonStyle(.borderless)
                        } else if item.needsSaveLocation {
                            Button("Save…") { controller.downloads.chooseSaveLocation(item) }.buttonStyle(.borderless)
                            Button("Discard") { controller.downloads.cancel(item) }.buttonStyle(.borderless)
                        } else if item.canRetry {
                            Button("Retry") { controller.downloads.retry(item) }.buttonStyle(.borderless)
                        } else if !item.isFinished {
                            if item.temporaryURL != nil { Button("Pause") { controller.downloads.pause(item) }.buttonStyle(.borderless).disabled(item.isCancelling) }
                            Button("Cancel") { controller.downloads.cancel(item) }.buttonStyle(.borderless).disabled(item.isCancelling)
                        }
                    }.padding(.vertical, OrivSpacing.small)
                }.libraryListStyle()
            }
        }
    }

    private func pageRow(_ title: String, url: URL, context: URLDisplay.Context) -> some View {
        Button {
            controller.session.openSavedPage(url)
            dismiss()
        } label: {
            PageRowContent(title: title, url: url, context: context)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, OrivSpacing.xxs).contentShape(Rectangle())
        }.orivButton(.quiet).help(url.absoluteString)
    }
    private var archiveStatus: String {
        switch archivePolicy {
        case .never: "Auto-archive is off"
        case let policy: "Tabs unused for \(policy.durationText) are archived"
        }
    }
    private func matches(_ title: String, _ url: URL) -> Bool {
        search.isEmpty || title.localizedCaseInsensitiveContains(search) || url.absoluteString.localizedCaseInsensitiveContains(search)
    }
}

extension View {
    /// An inset list whose rows line up with the title and search field above it.
    func libraryListStyle() -> some View {
        listStyle(.inset).scrollContentBackground(.hidden)
            // Mac inset lists ignore content margins.
            .padding(.horizontal, OrivSpacing.small)
    }
}
