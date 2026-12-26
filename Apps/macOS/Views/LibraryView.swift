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
    @State private var notice: OrivNotice?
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
                    OrivSheetDone { dismiss() }
                }.padding(.horizontal, OrivSpacing.xl).padding(.top, OrivSpacing.larger).padding(.bottom, OrivSpacing.large)

                if section != .downloads {
                    OrivSearchField(text: $search, shortcut: "⌘F", focused: searchFocused, focus: $searchFocused) {
                        TextField(OrivStrings.search(section.title.lowercased()), text: $search)
                            .focused($searchFocused).accessibilityIdentifier("librarySearchField")
                    }
                    .modifier(FindShortcut { searchFocused = true })
                    .padding(.horizontal, OrivSpacing.xl).padding(.bottom, OrivSpacing.medium)
                }
                Divider()
                contents.frame(maxWidth: .infinity, maxHeight: .infinity).orivNotice($notice)
                Divider()
                BookmarkUndoBanner(session: controller.session, separatorBelow: true)
                HStack {
                    if section == .history && count > 0 {
                        Text(Self.noPrivateTabs).font(OrivType.caption).foregroundStyle(theme.textSecondary)
                        Spacer()
                        Button(OrivStrings.clearHistoryPrompt, role: .destructive) { confirmClear = true }.orivButton(.destructive)
                    } else if section == .archived {
                        // With nothing archived and the setting off, the empty state already says so.
                        if count > 0 || archivePolicy != .never {
                            Text(archiveStatus).font(OrivType.caption).foregroundStyle(theme.textSecondary)
                        }
                        Spacer()
                        if count > 0 {
                            Button("Clear Archive…", role: .destructive) { confirmClearArchive = true }.orivButton(.destructive)
                        }
                    } else if section == .earlier {
                        Text(EarlierTabsView.footnote).font(OrivType.caption).foregroundStyle(theme.textSecondary)
                        Spacer()
                    } else if section == .downloads {
                        Text("Downloads stay in this list until you quit Oriv.").font(OrivType.caption).foregroundStyle(theme.textSecondary)
                        Spacer()
                        if controller.downloads.canRemoveFinished {
                            Button("Clear Finished") { controller.downloads.removeFinished() }.orivButton(.secondary)
                        }
                    } else {
                        Text(section == .bookmarks ? "Save a page with ⌘D." : Self.noPrivateTabs)
                            .font(OrivType.caption).foregroundStyle(theme.textSecondary)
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
        } message: { Text(Self.clearHistoryMessage) }
        .forgetSiteAlert($siteToForget, session: controller.session) { forgetError = $0 }
        .alert(OrivStrings.couldNot("forget site"), isPresented: Binding(get: { forgetError != nil }, set: { if !$0 { forgetError = nil } })) {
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

    private static let noPrivateTabs = "Private tabs aren’t included."
    /// What clearing history also removes, said where the choice is made.
    static let clearHistoryMessage = "This also clears Recently Closed, Archived tabs and Earlier tabs. If Sync is on, the history is removed from your other devices too. Bookmarks and website logins stay."

    private func openInNewTab(_ url: URL) { controller.session.openSavedPage(url, inNewTab: true); dismiss() }
    private func forgetAction(_ url: URL) -> (() -> Void)? {
        controller.session.forgettableSite(forHistoryURL: url).map { site in { siteToForget = site } }
    }

    @ViewBuilder private var contents: some View {
        switch section {
        case .devices:
            if let profiles { OtherDeviceTabsView(continuity: profiles.continuity, search: search) { page in dismiss(); profiles.openContinuityPage(page) } }
        case .bookmarks:
            if count == 0 {
                BrowserEmptyState("No bookmarks yet. Save a page with ⌘D.")
            } else if bookmarks.isEmpty {
                BrowserEmptyState(noResultsFor: search)
            } else {
                let context = URLDisplay.Context(bookmarks.map { ($0.title, $0.url) })
                List(bookmarks) { bookmark in
                    HStack(spacing: OrivSpacing.medium) {
                        pageRow(bookmark.title, url: bookmark.url, context: context)
                        LibraryRemoveButton(help: OrivStrings.removeBookmark, label: "Remove bookmark for \(bookmark.title)") {
                            controller.session.removeBookmark(bookmark.id)
                        }
                    }
                    .contextMenu {
                        PageRowMenu(url: bookmark.url, notice: $notice, openInNewTab: { openInNewTab(bookmark.url) },
                                    removeTitle: OrivStrings.removeBookmark, remove: { controller.session.removeBookmark(bookmark.id) })
                    }
                }.libraryListStyle()
            }
        case .history:
            let page = controller.session.historyPage(search: search, offset: historyOffset, limit: historyPageSize + 1)
            let history = Array(page.prefix(historyPageSize))
            if count == 0 {
                BrowserEmptyState("No history yet. Regular pages you visit appear here.")
            } else if history.isEmpty {
                BrowserEmptyState(noResultsFor: search)
            } else {
                let context = URLDisplay.Context(history.map { ($0.title, $0.url) })
                List {
                    LibraryListTop()
                    ForEach(HistoryDay.group(history)) { day in
                        Section(day.title) {
                            ForEach(day.entries) { entry in
                                HStack(spacing: OrivSpacing.medium) {
                                    pageRow(entry.title, url: entry.url, context: context)
                                    Text(entry.visitedAt, format: .dateTime.hour().minute())
                                        .font(OrivType.caption.monospacedDigit()).foregroundStyle(theme.textSecondary).fixedSize()
                                        .help(entry.visitedAt.formatted(date: .complete, time: .shortened))
                                    LibraryRemoveButton(help: OrivStrings.removeFromHistory, label: "Remove \(entry.title) from history") {
                                        controller.session.removeHistory(entry.id)
                                    }
                                }
                                .contextMenu {
                                    PageRowMenu(url: entry.url, notice: $notice, openInNewTab: { openInNewTab(entry.url) },
                                                removeTitle: OrivStrings.removeFromHistory, remove: { controller.session.removeHistory(entry.id) },
                                                forget: forgetAction(entry.url))
                                }
                            }
                        }
                    }
                    if historyOffset > 0 || page.count > historyPageSize {
                        HStack {
                            Button("Previous Page") { historyOffset -= historyPageSize }.disabled(historyOffset == 0)
                            Spacer()
                            Button("Next Page") { historyOffset += historyPageSize }.disabled(page.count <= historyPageSize)
                        }.orivButton(.link)
                    }
                }.libraryListStyle()
            }
        case .archived:
            let archived = controller.session.archivedTabs.filter { item in
                item.record.url.map { matches(item.record.title, $0) } ?? false
            }
            if count == 0 {
                if archivePolicy == .never {
                    BrowserEmptyState("Auto-archive is off. Choose when unused tabs are closed in \(OrivStrings.path("Settings", "General", "Tabs")).") {
                        Button("Open Settings…") {
                            dismiss()
                            SettingsNavigation.main.show(.general, group: "Tabs")
                            openSettings()
                        }.orivButton(.secondary)
                    }
                } else {
                    BrowserEmptyState("No archived tabs yet. Tabs you haven’t used for \(archivePolicy.durationText) appear here.")
                }
            } else if archived.isEmpty {
                BrowserEmptyState(noResultsFor: search)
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
                                .font(OrivType.caption).foregroundStyle(theme.textSecondary).fixedSize()
                            LibraryRemoveButton(help: OrivStrings.removeFromArchive, label: "Remove \(item.record.title) from archived tabs") {
                                controller.session.removeArchivedTab(item.id)
                            }
                        }
                        .contextMenu {
                            PageRowMenu(url: url, notice: $notice, openInNewTab: { openInNewTab(url) },
                                        removeTitle: OrivStrings.removeFromArchive, remove: { controller.session.removeArchivedTab(item.id) },
                                        forget: forgetAction(url))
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
                List(controller.downloads.items) { item in downloadRow(item) }.libraryListStyle()
            }
        }
    }

    private func downloadRow(_ item: DownloadItem) -> some View {
        HStack(spacing: OrivSpacing.medium) {
            Image(systemName: item.isFailed ? "exclamationmark.triangle" : "doc")
                // oriv:raw-metric As wide as the site icons in the other sections.
                .font(.system(size: OrivIcon.rail)).foregroundStyle(theme.textSecondary).frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: OrivSpacing.xs) {
                Text(item.name).font(OrivType.bodyEmphasized).lineLimit(1).truncationMode(.middle)
                Text(item.status).font(OrivType.caption).foregroundStyle(theme.textSecondary)
                if !item.isFinished && item.temporaryURL != nil {
                    // oriv:raw-metric A bar this long still reads as one download, not as the row's edge.
                    if let fraction = item.fractionCompleted { ProgressView(value: fraction).tint(theme.accent).frame(maxWidth: 260) }
                    else { ProgressView().controlSize(.small) }
                    Text(received(item)).font(OrivType.caption.monospacedDigit()).foregroundStyle(theme.textSecondary)
                }
                if item.isPrivate { Badge(text: "Private download", kind: .privateBrowsing) }
            }
            Spacer(minLength: OrivSpacing.small)
            HStack(spacing: OrivSpacing.xs) { downloadActions(item) }
        }.padding(.vertical, OrivSpacing.small)
    }

    private func received(_ item: DownloadItem) -> String {
        let received = ByteCountFormatter.string(fromByteCount: item.bytesReceived, countStyle: .file)
        guard item.totalBytes > 0 else { return received }
        return "\(received) of \(ByteCountFormatter.string(fromByteCount: item.totalBytes, countStyle: .file))"
    }

    @ViewBuilder private func downloadActions(_ item: DownloadItem) -> some View {
        if item.status == "Completed", let url = item.destination {
            rowButton("Open", for: item) {
                if !NSWorkspace.shared.open(url) {
                    notice = OrivNotice(message: "\(OrivStrings.couldNot("open \(item.name)")). It may have been moved or deleted.", tone: .danger)
                }
            }
            Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                Image(systemName: "folder").frame(width: OrivTarget.macToolbar.width, height: OrivTarget.macToolbar.height)
            }.orivButton(.quiet).foregroundStyle(theme.textSecondary)
                .accessibilityLabel("Show \(item.name) in Finder").help("Show in Finder")
        } else if item.canResume {
            rowButton("Resume", for: item) { controller.downloads.resume(item) }
            rowButton("Cancel", for: item) { controller.downloads.cancel(item) }
        } else if item.needsSaveLocation {
            rowButton("Save…", for: item) { controller.downloads.chooseSaveLocation(item) }
            rowButton("Discard", for: item) { controller.downloads.cancel(item) }
        } else if item.canRetry {
            rowButton(OrivStrings.tryAgain, for: item) { controller.downloads.retry(item) }
        } else if !item.isFinished {
            if item.temporaryURL != nil {
                rowButton("Pause", for: item) { controller.downloads.pause(item) }.disabled(item.isCancelling)
            }
            rowButton("Cancel", for: item) { controller.downloads.cancel(item) }.disabled(item.isCancelling)
        }
    }

    private func rowButton(_ title: String, for item: DownloadItem, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(OrivType.detail).padding(.horizontal, OrivSpacing.small)
                .frame(minHeight: OrivTarget.macToolbar.height).contentShape(Rectangle())
        }.orivButton(.quiet).foregroundStyle(theme.textSecondary).accessibilityLabel("\(title), \(item.name)")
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
        case .never: "Auto-archive is off."
        case let policy: "Tabs unused for \(policy.durationText) are archived."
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
            // `LibraryListTop` takes next to no room.
            .environment(\.defaultMinListRowHeight, 1)
    }
}

/// The first row of a list with headings. AppKit pins the first heading of an inset list above its
/// place, which leaves more space under it than under the others. With a row before it, it stays put.
struct LibraryListTop: View {
    var body: some View {
        Spacer(minLength: 0).frame(height: 1).listRowInsets(EdgeInsets()).listRowSeparator(.hidden).accessibilityHidden(true)
    }
}

/// Takes a row out of a Library list. The tooltip names the action, VoiceOver the row too.
struct LibraryRemoveButton: View {
    @Environment(\.browserTheme) private var theme
    let help: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(OrivIcon.close)
                .frame(width: OrivTarget.macCompact.width, height: OrivTarget.macCompact.height)
        }.orivButton(.quiet).foregroundStyle(theme.textSecondary).help(help).accessibilityLabel(label)
    }
}

/// “Bookmark removed” with Undo, which the Edit menu keeps after the banner has gone.
struct BookmarkUndoBanner: View {
    let session: BrowserSession
    var separatorBelow = false

    var body: some View {
        if let offer = session.bookmarkUndoOffer {
            // An old banner can still be pressed, or run out, just after a newer removal.
            let isCurrent = { session.bookmarkUndoOffer == offer }
            OrivBanner(message: "Bookmark removed", timing: .undo(offer) { if isCurrent() { session.endBookmarkUndoOffer() } },
                       dismiss: { if isCurrent() { session.endBookmarkUndoOffer() } }) {
                Button(OrivStrings.undo) { if isCurrent() { session.undoBookmarkRemoval() } }.orivButton(.link)
            }
            .browserGeometryMarker("bookmarkUndoBanner")
            if separatorBelow { Divider() }
        }
    }
}

/// ⌘F puts the cursor in a window's search field.
struct FindShortcut: ViewModifier {
    let focus: () -> Void

    func body(content: Content) -> some View {
        content.background {
            Button("Search", action: focus).keyboardShortcut("f")
                .buttonStyle(.plain).focusable(false).opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}
