import AppKit
import BrowserCore
import BrowserEngine
import Observation
import SwiftUI

/// One action the ⌘T command bar can run. Add a command by adding it to `OrivCommandRegistry`.
struct OrivCommand: Identifiable {
    enum Icon { case symbol(String), profile(BrowserProfile) }

    let id: String
    let title: String
    var subtitle: String? = nil
    /// Other words people type for it, such as "incognito".
    var keywords: [String] = []
    let icon: Icon
    /// The menu shortcut, as shown, such as "⇧⌘N".
    var shortcut: String? = nil
    /// Draws the symbol with the private accent.
    var isPrivate = false
    /// Listed when the bar opens with nothing typed.
    var suggested = false
    let run: @MainActor () -> Void
}

/// What commands act on: the window's controller, its profiles and the app's window actions.
@MainActor struct OrivCommandContext {
    let controller: BrowserController
    let profiles: BrowserProfiles?
    let openPrivateWindow: () -> Void
    let openSettings: () -> Void
}

/// Every command the bar can find. Each one appears only while it can run.
@MainActor enum OrivCommandRegistry {
    static func commands(_ context: OrivCommandContext) -> [OrivCommand] {
        let controller = context.controller
        let session = controller.session
        let tab = session.selectedTab
        let hasPage = tab?.url != nil
        let external = session.isExternalPrivate
        var list: [OrivCommand] = []
        func add(_ command: OrivCommand, when available: Bool = true) { if available { list.append(command) } }

        // Tabs and windows
        add(OrivCommand(id: "new-private-tab", title: "New Private Tab", keywords: ["incognito", "private"],
                        icon: .symbol("eyeglasses"), shortcut: "⇧⌘N", isPrivate: true, suggested: true) {
            controller.newTab(isPrivate: true)
        })
        add(OrivCommand(id: "new-private-window", title: "New Private Window", keywords: ["incognito"],
                        icon: .symbol("macwindow.badge.plus"), shortcut: "⌥⇧⌘N", isPrivate: true) {
            context.openPrivateWindow()
        }, when: context.profiles != nil)
        add(OrivCommand(id: "start-page", title: "Open Start Page", subtitle: "A new tab with the start page",
                        keywords: ["new tab", "blank", "empty"], icon: .symbol("plus.square.on.square")) {
            controller.newTab()
        })
        add(OrivCommand(id: "reopen-tab", title: "Reopen Closed Tab", keywords: ["undo", "restore"],
                        icon: .symbol("arrow.uturn.backward"), shortcut: "⇧⌘T") {
            session.reopenClosedTab()
        }, when: session.canReopenTab)
        if let tab {
            add(OrivCommand(id: "close-tab", title: "Close Tab", icon: .symbol("xmark.square"), shortcut: "⌘W") {
                controller.requestCloseTab(tab.id)
            })
            add(OrivCommand(id: "duplicate-tab", title: "Duplicate Tab", keywords: ["copy"],
                            icon: .symbol("plus.square.on.square")) { session.duplicateTab(tab.id) }, when: hasPage)
            add(OrivCommand(id: "pin-tab", title: tab.isPinned ? "Unpin Tab" : "Pin Tab",
                            icon: .symbol(tab.isPinned ? "pin.slash" : "pin")) { controller.togglePinned(tab.id) },
                when: hasPage && !tab.isPrivate)
            add(OrivCommand(id: "mute-tab", title: tab.isAudioMuted ? "Unmute Tab" : "Mute Tab", keywords: ["sound", "audio"],
                            icon: .symbol(tab.isAudioMuted ? "speaker.wave.2" : "speaker.slash"), shortcut: "⌃⌘M") {
                tab.toggleAudioMute()
            }, when: hasPage)
            if let split = session.visibleSplit {
                add(OrivCommand(id: "separate-split", title: "Separate Split View", subtitle: "Keep both tabs open",
                                keywords: ["unsplit", "close split", "exit split", "single"],
                                icon: .symbol("rectangle"), shortcut: "⌥⌘\\") { controller.separateSplit() })
                add(OrivCommand(id: "focus-split-partner", title: "Focus Other Split Pane", keywords: ["split", "pane", "other side"],
                                icon: .symbol("arrow.left.and.right.square")) { controller.focusSplitPartner() })
                add(OrivCommand(id: "swap-split", title: "Swap Split Panes", keywords: ["split", "switch", "flip", "left", "right"],
                                icon: .symbol("arrow.left.arrow.right")) { controller.swapSplit() }, when: controller.splitPanesShown)
                add(OrivCommand(id: "equalize-split", title: "Equalize Split Panes", keywords: ["split", "reset", "50", "half"],
                                icon: .symbol("rectangle.split.2x1")) { controller.equalizeSplit() },
                    when: controller.splitPanesShown && abs(split.fraction - TabSplit.defaultFraction) >= 0.01)
            } else {
                add(OrivCommand(id: "split-view", title: "Split View with New Tab", subtitle: "Open a new tab beside this one",
                                keywords: ["split", "side by side", "tile", "pane"],
                                icon: .symbol("rectangle.split.2x1"), shortcut: "⌥⌘\\") { controller.splitWithNewTab() })
            }
        }
        let duplicates = session.duplicateTabIDs(isPrivate: tab?.isPrivate == true).count
        add(OrivCommand(id: "close-duplicates", title: duplicates == 1 ? "Close Duplicate Tab" : "Close \(duplicates) Duplicate Tabs",
                        subtitle: "Pages open in more than one tab", keywords: ["same", "tidy", "clean up", "repeated"],
                        icon: .symbol("square.on.square.dashed")) { controller.closeDuplicateTabs() }, when: duplicates > 0)
        for sort in TabSort.allCases {
            add(OrivCommand(id: "sort-tabs-\(sort.rawValue)", title: "Sort Tabs \(sort.label)", subtitle: "Pinned tabs stay where they are",
                            keywords: ["order", "arrange", "tidy", "group"], icon: .symbol("arrow.up.arrow.down")) { controller.sortTabs(by: sort) },
                when: session.tabsInSelectedMode.count { !$0.isPinned } > 1)
        }
        add(OrivCommand(id: "search-tabs", title: "Search Tabs", keywords: ["find tab"],
                        icon: .symbol("rectangle.and.text.magnifyingglass"), shortcut: "⇧⌘A") {
            controller.searchTabs()
        })

        // The page
        add(OrivCommand(id: "ask-page", title: controller.assistantVisible ? "Close Assistant" : "Ask about This Page",
                        keywords: ["assistant", "ask", "question", "ai"], icon: .symbol("sidebar.right"), shortcut: "⌃⌘A") {
            controller.toggleAssistant(openSettings: context.openSettings)
        }, when: controller.canAsk && !controller.commandBarIsPrivate)
        if let tab, hasPage {
            add(OrivCommand(id: "reload", title: OrivStrings.reloadPage, keywords: ["refresh"],
                            icon: .symbol("arrow.clockwise"), shortcut: "⌘R") { tab.reload() })
            add(OrivCommand(id: "back", title: "Back", icon: .symbol("chevron.backward"), shortcut: "⌘[") { tab.goBack() },
                when: tab.canGoBack)
            add(OrivCommand(id: "forward", title: "Forward", icon: .symbol("chevron.forward"), shortcut: "⌘]") { tab.goForward() },
                when: tab.canGoForward)
            add(OrivCommand(id: "find", title: OrivStrings.findInPage, keywords: ["search page"],
                            icon: .symbol("text.magnifyingglass"), shortcut: "⌘F") { controller.findRequest += 1 })
            add(OrivCommand(id: "reader", title: "Read Page Text", keywords: ["reader", "article"],
                            icon: .symbol("doc.plaintext"), suggested: true) { controller.openReader() },
                when: !tab.isLoading && !controller.isPreparingReader)
            add(OrivCommand(id: "translate", title: tab.translator == nil ? "Translate Page" : OrivStrings.showOriginal,
                            subtitle: tab.translator == nil ? "Into \(PageTranslator.name(of: session.settings.translationTarget))" : nil,
                            keywords: ["translation", "language", "foreign"],
                            icon: .symbol("translate"), suggested: tab.foreignLanguage != nil) { controller.translatePage(tab) }, when: tab.canTranslate)
            add(OrivCommand(id: "summarize", title: tab.summary == nil ? "Summarize Page" : "Close Summary",
                            subtitle: tab.summary == nil ? "On this Mac, with Apple Intelligence" : nil,
                            keywords: ["summary", "summarise", "tldr", "key points", "short"],
                            icon: .symbol("text.line.3.summary")) { controller.summarizePage(tab) }, when: tab.canSummarize && PageSummary.isOffered)
            add(OrivCommand(id: "hide-part", title: OrivStrings.hidePart, subtitle: "Such as a banner, a panel or a sidebar",
                            keywords: ["remove", "block", "element", "banner", "distraction"],
                            icon: .symbol("eye.slash"), shortcut: "⌃⌘H") { controller.hidePartOfPage(tab) }, when: tab.canHideItems)
            let hiddenItems = session.settings.hiddenItems(for: tab.url, isPrivate: tab.isPrivate).count
            add(OrivCommand(id: "show-hidden", title: "Show Hidden Parts of This Site", subtitle: "\(hiddenItems) hidden",
                            keywords: ["restore", "bring back", "unhide"], icon: .symbol("eye")) {
                session.settings.showHiddenItems(for: tab.url, isPrivate: tab.isPrivate)
            }, when: hiddenItems > 0)
            add(OrivCommand(id: "page-picture", title: "Capture Whole Page…", subtitle: "As a picture or PDF", keywords: ["screenshot", "image", "png", "picture", "save", "full page"],
                            icon: .symbol("camera.viewfinder")) { controller.preview(tab, for: .capture) }, when: !tab.isLoading && !controller.isExportingPage)
            add(OrivCommand(id: "capture-area", title: "Capture Area…", keywords: ["screenshot", "image", "png", "picture", "select", "crop"],
                            icon: .symbol("rectangle.dashed"), shortcut: "⇧⌘S") { controller.captureArea(tab) }, when: !controller.isExportingPage)
            add(OrivCommand(id: "capture-visible", title: "Capture What’s Showing…", keywords: ["screenshot", "image", "png", "picture", "visible"],
                            icon: .symbol("macwindow")) { controller.captureVisible(tab) }, when: !controller.isExportingPage)
            add(OrivCommand(id: "save-pdf", title: "Save as PDF…", keywords: ["export", "document", "download"],
                            icon: .symbol("doc.richtext")) { controller.preview(tab, for: .savePDF) }, when: !tab.isLoading && !controller.isExportingPage)
            add(OrivCommand(id: "bookmark", title: session.isBookmarked(tab.url) ? OrivStrings.removeBookmark : OrivStrings.addBookmark,
                            keywords: ["save", "favorite", "bookmark this page"],
                            icon: .symbol(session.isBookmarked(tab.url) ? "bookmark.slash" : "bookmark"), shortcut: "⌘D") {
                controller.saveCurrentPage()
            }, when: !tab.isPrivate)
            if let url = tab.url, AddressResolver.isWebURL(url) {
                add(OrivCommand(id: "copy-link", title: OrivStrings.copyLink, subtitle: "Without tracking parameters",
                                keywords: ["url", "address", "share"], icon: .symbol("link")) { controller.copyLink(url) })
            }
            add(OrivCommand(id: "print", title: "Print…", icon: .symbol("printer"), shortcut: "⌘P") { controller.printPage() },
                when: !tab.isLoading)
            add(OrivCommand(id: "zoom-in", title: "Zoom In", keywords: ["bigger", "larger"],
                            icon: .symbol("plus.magnifyingglass"), shortcut: "⌘+") { tab.zoomIn() })
            add(OrivCommand(id: "zoom-out", title: "Zoom Out", keywords: ["smaller"],
                            icon: .symbol("minus.magnifyingglass"), shortcut: "⌘−") { tab.zoomOut() })
            add(OrivCommand(id: "actual-size", title: "Actual Size", keywords: ["reset zoom", "100%"],
                            icon: .symbol("1.magnifyingglass"), shortcut: "⌘0") { tab.resetZoom() })
            if session.settings.developerTools.allowsWebInspector {
                add(OrivCommand(id: "page-source", title: OrivStrings.showPageSource, keywords: ["html", "developer", "view source"],
                                icon: .symbol("chevron.left.forwardslash.chevron.right"), shortcut: "⌥⌘U") {
                    controller.showPageSource()
                })
            }
        }

        // Window and library
        add(OrivCommand(id: "sidebar", title: controller.sidebar.rail ? "Expand Sidebar" : "Collapse Sidebar",
                        keywords: ["toggle sidebar", "hide", "show"], icon: .symbol("sidebar.left"), shortcut: "⌥⌘S",
                        suggested: true) { controller.sidebarToggleRequest += 1 })
        add(OrivCommand(id: "history", title: "History", keywords: ["show history", "visited"],
                        icon: .symbol("clock.arrow.circlepath"), shortcut: "⌘Y", suggested: true) { controller.library = .history },
            when: !external)
        add(OrivCommand(id: "bookmarks", title: "Bookmarks", keywords: ["show bookmarks", "saved"],
                        icon: .symbol("bookmark"), shortcut: "⇧⌘B") { controller.library = .bookmarks }, when: !external)
        add(OrivCommand(id: "downloads", title: "Downloads", icon: .symbol("arrow.down.circle"), shortcut: "⌥⌘J") {
            controller.library = .downloads
        }, when: !external)
        add(OrivCommand(id: "archived-tabs", title: OrivStrings.archivedTabs, keywords: ["archive", "idle", "unused", "closed"],
                        icon: .symbol("archivebox")) { controller.library = .archived },
            when: !external)
        add(OrivCommand(id: "earlier-tabs", title: OrivStrings.earlierTabs, subtitle: "Tabs open at the end of recent days",
                        keywords: ["yesterday", "backup", "restore", "session", "lost"],
                        icon: .symbol("calendar")) { controller.library = .earlier },
            when: !external)
        add(OrivCommand(id: "devices", title: OrivStrings.otherDevices, keywords: ["continuity", "iphone", "sync"],
                        icon: .symbol("laptopcomputer.and.iphone")) { controller.library = .devices }, when: !external)
        add(OrivCommand(id: "settings", title: "Settings", keywords: ["preferences", "options"],
                        icon: .symbol("gearshape"), shortcut: "⌘,", suggested: true) { context.openSettings() })
        add(OrivCommand(id: "clear-data", title: "Clear Browsing Data…", keywords: ["history", "cookies", "cache", "delete"],
                        icon: .symbol("trash"), shortcut: "⇧⌘⌫") { controller.showClearBrowsingData = true })
        add(OrivCommand(id: "website-data", title: "Manage Website Data…", keywords: ["cookies", "storage"],
                        icon: .symbol("externaldrive")) { controller.showWebsiteData = true })
        add(OrivCommand(id: "passwords", title: OrivStrings.openApplePasswords, keywords: ["keychain", "logins", "manage passwords"],
                        icon: .symbol("key")) { ApplePasswords.open() })

        // Appearance: one command per choice, so "dark" finds it.
        if !external {
            for appearance in BrowserAppearance.allCases where appearance != controller.appearance {
                add(OrivCommand(id: "appearance-\(appearance.rawValue)", title: "Appearance: \(appearance.displayName)",
                                subtitle: "Current: \(controller.appearance.displayName)",
                                keywords: ["theme", "mode", appearance.displayName.lowercased()],
                                icon: .symbol(appearanceSymbol(appearance))) { controller.appearance = appearance })
            }
        }

        // Profiles
        if let profiles = context.profiles, !external {
            let canSwitch = profiles.canSwitchProfiles(from: controller)
            for (index, profile) in profiles.available.enumerated() where profile.id != profiles.active.id && canSwitch {
                add(OrivCommand(id: "profile-\(profile.id)", title: "Switch to \(profile.name)", subtitle: "Profile",
                                keywords: ["profile", "space"], icon: .profile(profile),
                                shortcut: index < 9 ? "⌃\(index + 1)" : nil) {
                    profiles.switchFromSidebar(profile.id, source: controller)
                })
            }
            add(OrivCommand(id: "manage-profiles", title: "Manage Profiles…", keywords: ["profile", "spaces"],
                            icon: .symbol("person.2")) { profiles.showManager = true },
                when: controller.profile != nil)
        }
        return list
    }

    private static func appearanceSymbol(_ appearance: BrowserAppearance) -> String {
        switch appearance {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        case .t3Code: "moon.fill"
        }
    }
}

/// A result in the command bar.
struct CommandBarRow: Identifiable {
    enum Group: String {
        case topHit = "Top hit", recentTabs = "Recent tabs", tabs = "Open tabs", commands = "Commands"
        case suggested = "Suggested commands", bookmarks = "Bookmarks", history = "History"
        case archived = "Archived tabs", search = "Search"
        /// Search rows sit under a divider without a header.
        var showsHeader: Bool { self != .search }
    }
    enum Kind {
        case open(URL)
        case tab(UUID, URL)
        case page(URL)
        case command(OrivCommand)
        case search(URL, provider: String, site: SiteSearch?)
        /// A tab auto-archive closed; choosing it reopens it.
        case archived(UUID, URL)
    }

    let id: String
    let group: Group
    let title: String
    var subtitle: String? = nil
    let kind: Kind

    /// The footer's verb for Return. It says whether Return opens a new tab or switches to one.
    var verb: String { verb(compact: false) }
    func verb(compact: Bool) -> String {
        switch kind {
        case .tab: compact ? "Switch" : "Switch to tab"
        case .command: "Run"
        case .search: "Search"
        case .archived: "Reopen"
        case .open, .page: compact ? "New tab" : "Open in new tab"
        }
    }
    /// Command-Return opens it in a background tab.
    var opensInBackground: Bool {
        switch kind {
        case .open, .page, .search, .archived: true
        case .tab, .command: false
        }
    }
    var url: URL? {
        switch kind {
        case .open(let url), .tab(_, let url), .page(let url), .search(let url, _, _), .archived(_, let url): url
        case .command: nil
        }
    }
}

/// What the command bar shows for the typed text. Commands and the typed address are found at once;
/// tabs, bookmarks and history come from the same on-device index as address suggestions.
@MainActor @Observable final class CommandBarModel {
    var query = ""
    /// The site being searched after Tab, shown as a pill.
    var scope: SiteSearch?
    private(set) var rows: [CommandBarRow] = []
    var selected = 0
    private var pageRows: [CommandBarRow] = []
    private var pageRowsQuery = ""
    private var generation = 0

    /// The site Tab would search for the typed text.
    var siteMatch: SiteSearch? { scope == nil ? SiteSearch.match(query) : nil }
    var selectedRow: CommandBarRow? { rows.indices.contains(selected) ? rows[selected] : nil }

    /// Clears the text, site and results for a fresh start.
    func reset() {
        generation += 1
        query = ""; scope = nil; rows = []; pageRows = []; pageRowsQuery = ""; selected = 0
    }

    func enterScope() -> Bool {
        guard let site = siteMatch else { return false }
        scope = site; query = ""
        return true
    }

    func leaveScope() { scope = nil }

    func move(_ offset: Int) {
        guard !rows.isEmpty else { return }
        selected = min(rows.count - 1, max(0, selected + offset))
    }

    func update(session: BrowserSession, commands: [OrivCommand], isPrivate: Bool) async {
        generation += 1; let generation = generation
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let engine = session.settings.searchEngine

        if let scope {
            pageRows = []
            rows = scope.url(for: text).map {
                [CommandBarRow(id: "search", group: .search, title: "Search \(scope.name) for ‘\(text)’",
                               kind: .search($0, provider: scope.name, site: scope))]
            } ?? []
            selected = 0
            return
        }

        if text.isEmpty {
            pageRows = []
            let recent = session.recentlySelectedTabs(isPrivate: isPrivate, excluding: session.selectedTabID,
                                                      limit: OrivMacV3.CommandBar.recentTabsLimit)
                .compactMap { tab -> CommandBarRow? in
                    guard let url = tab.url, AddressResolver.isWebURL(url) else { return nil }
                    return CommandBarRow(id: "recent-\(tab.id)", group: .recentTabs, title: tab.displayTitle,
                                         subtitle: Self.displayAddress(url), kind: .tab(tab.id, url))
                }
            rows = recent + commands.filter(\.suggested).map { Self.row($0, group: .suggested) }
            selected = 0
            return
        }

        // Found at once: the typed address, commands and the search row.
        var top: CommandBarRow?
        if let url = try? AddressResolver.resolve(text, searchEngine: engine), url != engine.searchURL(text),
           AddressResolver.isWebURL(url) {
            top = CommandBarRow(id: "open", group: .topHit, title: "Open \(Self.displayAddress(url))", kind: .open(url))
        }
        let scored = commands.compactMap { command -> (OrivCommand, Int)? in
            CommandMatcher.score(text, title: command.title, keywords: command.keywords).map { (command, $0) }
        }.sorted { $0.1 > $1.1 }
        var commandRows = scored.map { Self.row($0.0, group: .commands) }
        if top == nil, let best = scored.first, CommandMatcher.isStrong(best.1, query: text) {
            top = Self.row(best.0, group: .topHit)
            commandRows.removeFirst()
        }
        commandRows = Array(commandRows.prefix(OrivMacV3.CommandBar.commandLimit))
        let search = CommandBarRow(id: "search", group: .search, title: "Search \(engine.rawValue) for ‘\(text)’",
                                   kind: .search(engine.searchURL(text), provider: engine.rawValue, site: nil))

        // Keep the last page matches on screen while this query's arrive, so rows don't flicker.
        let stalePages = pageRowsQuery.isEmpty || !text.lowercased().hasPrefix(pageRowsQuery.lowercased()) ? [] : pageRows
        let archived = isPrivate ? [] : Self.archivedRows(session.archivedTabs, matching: text)
        rows = Self.assemble(top: top, commands: commandRows, pages: stalePages + archived, search: search)
        selected = 0

        let matches = await session.indexedSuggestions(for: text, isPrivate: isPrivate)
        guard !Task.isCancelled, generation == self.generation else { return }
        var pages: [CommandBarRow] = []
        func add(_ source: BrowserSuggestion.Source, group: CommandBarRow.Group, limit: Int, excluding: Set<URL> = []) {
            for match in matches.filter({ $0.source == source && !excluding.contains($0.url) }).prefix(limit) {
                let title = match.title.isEmpty ? (URLDisplay.site(match.url) ?? "Page") : match.title
                let kind: CommandBarRow.Kind = match.tabID.map { .tab($0, match.url) } ?? .page(match.url)
                pages.append(CommandBarRow(id: "\(group.rawValue)-\(match.tabID?.uuidString ?? match.url.absoluteString)",
                                           group: group, title: title, subtitle: Self.displayAddress(match.url), kind: kind))
            }
        }
        add(.tab, group: .tabs, limit: OrivMacV3.CommandBar.tabLimit)
        add(.bookmark, group: .bookmarks, limit: OrivMacV3.CommandBar.bookmarkLimit)
        // An archived page is also in history; offer it once, as the row that reopens it.
        let archivedURLs = Set(archived.compactMap(\.url))
        add(.history, group: .history, limit: OrivMacV3.CommandBar.historyLimit, excluding: archivedURLs)
        // A site whose host completes the typed text is what Return opens, in a new tab, as in the
        // address bar. Tabs already showing it follow, so you can still switch to one instead.
        // It replaces a literal reading of the text, so "chatgpt.c" opens chatgpt.com, not chatgpt.c.
        let literal = if case .open = top?.kind { true } else { false }
        if top == nil || literal, let completion = LocalSuggestionIndex.completion(for: text, matches: matches),
           let site = matches.first(where: { Self.host($0.url).hasPrefix(completion.lowercased()) }).flatMap({ Self.siteRoot($0.url) }) {
            top = CommandBarRow(id: "open", group: .topHit, title: "Open \(Self.displayAddress(site))", kind: .open(site))
            pages.removeAll { $0.group != .tabs && $0.url == site }
        }
        pageRows = pages; pageRowsQuery = text
        let previous = selectedRow?.id
        rows = Self.assemble(top: top, commands: commandRows, pages: pages + archived, search: search)
        // Keep a row picked with the arrow keys while results arrive; otherwise pick the first.
        selected = previous.flatMap { id in selected > 0 ? rows.firstIndex { $0.id == id } : nil } ?? 0
    }

    /// The best result first: a typed address, a strong command or a completed host. Without one,
    /// searching what was typed comes first, so Return never opens an unrelated page.
    private static func assemble(top: CommandBarRow?, commands: [CommandBarRow], pages: [CommandBarRow],
                                 search: CommandBarRow) -> [CommandBarRow] {
        let tabs = pages.filter { $0.group == .tabs }
        let rest = pages.filter { $0.group != .tabs }
        if let top { return [top] + tabs + commands + rest + [search] }
        return [search] + tabs + commands + rest
    }

    /// Archived tabs whose title or address contains the typed text, most recently archived first.
    /// Stops at the last row shown rather than matching the whole archive on every key.
    static func archivedRows(_ archived: [ArchivedTab], matching text: String) -> [CommandBarRow] {
        Array(archived.lazy.compactMap { item -> CommandBarRow? in
            guard let url = item.record.url,
                  item.record.title.localizedCaseInsensitiveContains(text) || url.absoluteString.localizedCaseInsensitiveContains(text)
            else { return nil }
            let title = item.record.title.isEmpty ? (URLDisplay.site(url) ?? "Page") : item.record.title
            return CommandBarRow(id: "archived-\(item.id)", group: .archived, title: title,
                                 subtitle: displayAddress(url), kind: .archived(item.id, url))
        }.prefix(OrivMacV3.CommandBar.archivedLimit))
    }

    private static func row(_ command: OrivCommand, group: CommandBarRow.Group) -> CommandBarRow {
        CommandBarRow(id: "command-\(command.id)", group: group, title: command.title, subtitle: command.subtitle,
                      kind: .command(command))
    }

    /// The site's home page, keeping its scheme and port.
    static func siteRoot(_ url: URL) -> URL? {
        guard let host = url.host, AddressResolver.isWebURL(url) else { return nil }
        var components = URLComponents()
        components.scheme = url.scheme; components.host = host; components.port = url.port; components.path = "/"
        return components.url
    }

    private static func host(_ url: URL?) -> String {
        guard var host = url?.host?.lowercased() else { return "" }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        if let url, let port = url.port, port != (url.scheme == "https" ? 443 : 80) { host += ":\(port)" }
        return host
    }

    static func displayAddress(_ url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.user = nil; components?.password = nil
        if components?.path == "/", components?.query == nil, components?.fragment == nil { components?.path = "" }
        let value = components?.string ?? url.absoluteString
        return value.replacingOccurrences(of: "^https?://", with: "", options: .regularExpression)
    }
}

extension BrowserController {
    /// Runs a command bar result. Pages open in a new tab, or behind the current one with ⌘Return.
    func runCommandBarRow(_ row: CommandBarRow, background: Bool) {
        switch row.kind {
        case .open(let url):
            openFromCommandBar(url, background: background, typed: true)
        case .page(let url), .search(let url, _, _):
            openFromCommandBar(url, background: background, typed: false)
        case .tab(let id, _):
            dismissCommandBar(restoreFocus: false)
            session.selectTab(id)
        case .archived(let id, _):
            dismissCommandBar(restoreFocus: background)
            session.reopenArchivedTab(id, select: !background)
        case .command(let command):
            dismissCommandBar()
            // After the bar closes, so a command that moves focus, such as Find, keeps it.
            let tab = session.selectedTab
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session.isProfileActive, self.session.selectedTab === tab else { return }
                command.run()
            }
        }
    }
}
