import BrowserCore
import BrowserEngine
import SwiftUI

/// The tabs open at the end of each of the last days, to open again one by one or a day at a time.
struct EarlierTabsView: View {
    @Environment(\.browserTheme) private var theme
    let session: BrowserSession
    var search = ""
    /// Shows this page: its tab if it's still open, a new one if not.
    let open: (TabRecord) -> Void
    let openAll: ([TabRecord]) -> Void
    /// Nil until the files have been read.
    @State private var days: [TabBackup]?
    @State private var notice: OrivNotice?

    private func matching(_ day: TabBackup) -> [TabRecord] {
        day.tabs.filter { tab in
            search.isEmpty || tab.title.localizedCaseInsensitiveContains(search)
                || tab.url?.absoluteString.localizedCaseInsensitiveContains(search) == true
        }
    }

    var body: some View {
        Group {
            if let days {
                if days.isEmpty {
                    BrowserEmptyState("No earlier tabs yet. The tabs you have open at the end of a day appear here the next time you use Oriv.")
                } else if days.allSatisfy({ matching($0).isEmpty }) {
                    BrowserEmptyState(noResultsFor: search)
                } else {
                    list(days)
                }
            } else {
                BrowserEmptyState(loading: "Loading earlier tabs…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: session.tabBackupRevision) { days = await session.earlierTabs() }
        .orivNotice($notice)
        #if os(iOS)
        .background(theme.surface).navigationTitle(OrivStrings.earlierTabs).navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func list(_ days: [TabBackup]) -> some View {
        let openPages = Set(session.tabs.filter { !$0.isPrivate }.compactMap(\.url?.pageAddress))
        return List {
            #if os(macOS)
            LibraryListTop()
            #endif
            ForEach(days) { day in
                let tabs = matching(day)
                if !tabs.isEmpty {
                    let context = URLDisplay.Context(tabs.compactMap { tab in tab.url.map { (tab.title, $0) } })
                    let closed = Set(tabs.compactMap(\.url?.pageAddress)).subtracting(openPages)
                    Section {
                        ForEach(tabs) { tab in
                            let isOpen = tab.url.map { openPages.contains($0.pageAddress) } == true
                            Button { open(tab) } label: { row(tab, isOpen: isOpen, context: context) }
                                .orivButton(.quiet)
                                .accessibilityHint(isOpen ? "Shows this tab" : "Opens this page in a new tab")
                                #if os(iOS)
                                .listRowBackground(theme.surfaceRaised)
                                #endif
                                .contextMenu {
                                    if let url = tab.url {
                                        PageRowMenu(url: url, notice: $notice, openInNewTab: isOpen ? nil : { open(tab) })
                                    }
                                }
                        }
                    } header: {
                        HStack(alignment: .firstTextBaseline) {
                            Text(HistoryDay.title(for: day.savedAt))
                            Spacer()
                            if closed.isEmpty {
                                Text("All open").font(OrivType.caption).foregroundStyle(theme.textSecondary)
                            } else if closed.count > 1 {
                                Button("Open \(closed.count) Tabs") { openAll(tabs) }.orivButton(.link)
                                    .accessibilityLabel("Open \(closed.count) tabs from \(HistoryDay.title(for: day.savedAt))")
                            }
                        }
                    }
                }
            }
            #if os(iOS)
            Section {} footer: { Text(Self.footnote) }
            #endif
        }
        #if os(iOS)
        .orivListStyle(theme)
        #else
        .libraryListStyle()
        #endif
    }

    private func row(_ tab: TabRecord, isOpen: Bool, context: URLDisplay.Context) -> some View {
        PageRowContent(title: tab.title, url: tab.url, context: context, accessory: isOpen ? .alreadyOpen : .none)
            .frame(maxWidth: .infinity, alignment: .leading)
            #if os(iOS)
            .frame(minHeight: OrivTarget.touch.height)
            #else
            .padding(.vertical, OrivSpacing.xxs)
            #endif
            .contentShape(Rectangle())
    }

    #if os(iOS)
    static let footnote = "Kept only on this iPhone, for the last seven days you used Oriv. Clearing history removes them."
    #else
    static let footnote = "Kept only on this Mac, for the last seven days you used Oriv. Clearing history removes them."
    #endif
}
