import BrowserCore
import BrowserEngine
import SwiftUI

struct BrowserCommands: Commands {
    let regularController: BrowserController
    @FocusedValue(\.browserController) private var focusedController
    private var controller: BrowserController { focusedController ?? regularController }
    var profiles: BrowserProfiles? = nil
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    /// A private window keeps no bookmarks, so the current profile takes what's imported from there.
    static func bookmarkImporter(front: BrowserController, regular: BrowserController) -> BrowserController {
        front.session.isExternalPrivate ? regular : front
    }

    /// The small window in front, if one is. Page commands act on its page.
    private var small: SmallWindow? { profiles?.smallWindows.key }
    private var front: BrowserTab? { small?.tab ?? controller.session.frontTab }

    /// Menus exist before any window. A link that launches Oriv keeps SwiftUI from opening the main one.
    private func offerMainWindow() {
        guard !BackgroundUIMode.isEnabled, let profiles, profiles.showRegularWindow == nil else { return }
        profiles.showRegularWindow = { [openWindow] in openWindow(id: "browser") }
    }

    var body: some Commands {
        let _ = offerMainWindow()
        CommandGroup(after: .help) {
            Button("Report a Crash…") {
                openWindow(id: "browser")
                profiles?.crashReports.show()
            }.disabled(profiles == nil)
        }
        CommandGroup(replacing: .newItem) {
            // ⌘T opens the command bar; a tab is made only when a result opens.
            Button("New Tab") { if !controller.session.isExternalPrivate { openWindow(id: "browser") }; controller.showCommandBar() }.keyboardShortcut("t")
            Button("New Private Window") {
                guard let profiles else { return }
                openWindow(id: "private-browser", value: profiles.createPrivateWindow())
            }.keyboardShortcut("n", modifiers: [.command, .shift, .option]).disabled(profiles == nil)
            Button("New Private Tab") {
                if !controller.session.isExternalPrivate { openWindow(id: "browser") }
                controller.newTab(isPrivate: true)
            }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Close") { if let small { small.requestClose() } else { controller.closeTabOrPanel() } }.keyboardShortcut("w")
            Button("Reopen Closed Tab") { controller.session.reopenClosedTab() }
                .keyboardShortcut("t", modifiers: [.command, .shift]).disabled(!controller.session.canReopenTab)
        }
        CommandGroup(after: .textEditing) {
            Button("AutoFill from Passwords") { if let small { small.fillPassword() } else { controller.passwordFillRequest += 1 } }
                .keyboardShortcut("p", modifiers: [.command, .option, .shift])
            Divider()
            Button(OrivStrings.findInPage) { if let small { small.find(); return }; if !controller.session.isExternalPrivate { openWindow(id: "browser") }; controller.findRequest += 1 }.keyboardShortcut("f")
                .disabled(front?.url == nil)
            Button("Find Next") { if let small { small.findNext(backwards: false); return }; controller.findBackwards = false; controller.findNextRequest += 1 }.keyboardShortcut("g")
            Button("Find Previous") { if let small { small.findNext(backwards: true); return }; controller.findBackwards = true; controller.findNextRequest += 1 }.keyboardShortcut("g", modifiers: [.command, .shift])
            Button("Use Selection for Find") { if let small { small.useSelectionForFind(); return }; controller.findSelectionRequest += 1 }.keyboardShortcut("e")
                .disabled(front?.url == nil)
        }
        CommandGroup(after: .undoRedo) {
            if controller.session.canUndoBookmarkImport {
                Button("Undo Import Bookmarks") { controller.undoBookmarkImport() }
            } else {
                Button("Undo Remove Bookmark") { controller.session.undoBookmarkRemoval() }.disabled(!controller.session.canUndoBookmarkRemoval)
            }
        }
        CommandGroup(replacing: .printItem) {
            Button("Print…") { controller.printPage(front) }.keyboardShortcut("p")
                .disabled(front?.url == nil || front?.isLoading == true || controller.isExportingPage)
            Button("Save as PDF…") { controller.preview(front, for: .savePDF) }
                .disabled(front?.url == nil || front?.isLoading == true || controller.isExportingPage)
            Button("Save Web Archive…") { controller.saveWebArchive(front) }.keyboardShortcut("s")
                .disabled(front?.url == nil || controller.isExportingPage)
            Divider()
            Button("Capture Area…") { controller.captureArea(front) }.keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(front?.url == nil || controller.isExportingPage)
            Button("Capture What’s Showing…") { controller.captureVisible(front) }
                .disabled(front?.url == nil || controller.isExportingPage)
            Button("Capture Whole Page…") { controller.preview(front, for: .capture) }
                .disabled(front?.url == nil || front?.isLoading == true || controller.isExportingPage)
        }
        CommandMenu("Navigate") {
            Button("Open Location…") { if !controller.session.isExternalPrivate { openWindow(id: "browser") }; controller.focusAddress() }.keyboardShortcut("l")
            Divider()
            Button("Open as Tab") { if let small { small.keep() } else { controller.keepPreview() } }.keyboardShortcut("o")
                .disabled(small == nil && controller.session.visiblePreview == nil)
            Divider()
            Button("Back") { front?.goBack() }.keyboardShortcut("[")
                .disabled(front?.canGoBack != true)
            Button("Forward") { front?.goForward() }.keyboardShortcut("]")
                .disabled(front?.canGoForward != true)
            Button(OrivStrings.reloadPage) { front?.reload() }.keyboardShortcut("r")
                .disabled(front?.url == nil)
            // ⌥⌘R does the same: BrowserKeyRouter and small windows answer to it.
            Button(OrivStrings.reloadWithoutCache) { front?.reloadFromOrigin() }.keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(front?.url == nil)
            Button(OrivStrings.stopLoading) { front?.stop() }.keyboardShortcut(".")
            Button("Stop AI Agents") { AgentServer.shared.stopAllAgents() }.keyboardShortcut(".", modifiers: [.command, .option])
                .disabled(!AgentServer.shared.hasWorkingAgents)
            Button(front?.isAudioMuted == true ? "Unmute Tab" : "Mute Tab") {
                front?.toggleAudioMute()
            }
            .keyboardShortcut("m", modifiers: [.command, .control])
            .disabled(front?.url == nil)
            Divider()
            Button("Next Tab") { controller.session.selectRelativeTab(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Tab") { controller.session.selectRelativeTab(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
            ForEach(1...9, id: \.self) { number in
                Button(number == 9 ? "Select Last Tab" : "Select Tab \(number)") { controller.session.selectNumberedTab(number) }
                    .keyboardShortcut(KeyEquivalent(Character(String(number))))
            }
            Divider()
            Menu("Sort Tabs") {
                ForEach(TabSort.allCases) { sort in Button(sort.label) { controller.sortTabs(by: sort) } }
            }
            // Always enabled: counting duplicates here would rebuild the menus on every page load.
            Button("Close Duplicate Tabs") { controller.closeDuplicateTabs() }
        }
        CommandMenu("Profiles") {
            if let profiles {
                let canSwitch = profiles.canSwitchProfiles(from: controller)
                ForEach(Array(profiles.available.enumerated()), id: \.element.id) { index, profile in
                    Button(profile.name + (profile.id == profiles.active.id ? " ✓" : "")) {
                        profiles.switchFromSidebar(profile.id, source: controller)
                    }
                    .keyboardShortcut(index < 9 ? KeyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .control) : nil)
                    .disabled(!canSwitch)
                }
                Divider()
                Button("Previous Profile") {
                    if let target = profiles.relativeProfile(-1, wrapping: true) {
                        profiles.switchFromSidebar(target.id, source: controller, direction: -1)
                    }
                }.keyboardShortcut(.leftArrow, modifiers: [.option, .command]).disabled(!canSwitch)
                Button("Next Profile") {
                    if let target = profiles.relativeProfile(1, wrapping: true) {
                        profiles.switchFromSidebar(target.id, source: controller, direction: 1)
                    }
                }.keyboardShortcut(.rightArrow, modifiers: [.option, .command]).disabled(!canSwitch)
                Divider()
                Button("Manage Profiles…") { openWindow(id: "browser"); profiles.showManager = true }
                    .disabled(controller.profile == nil || controller.session.isExternalPrivate)
            }
        }
        CommandGroup(after: .toolbar) {
            Divider()
            Button(controller.sidebar.rail ? "Expand Sidebar" : "Collapse Sidebar") { controller.sidebarToggleRequest += 1 }
                .keyboardShortcut("s", modifiers: [.command, .option])
            Button("Search Tabs…") { controller.searchTabs() }.keyboardShortcut("a", modifiers: [.command, .shift])
            Button(controller.assistantVisible ? "Close Assistant" : "Ask about This Page") {
                controller.toggleAssistant { openSettings() }
            }
            .keyboardShortcut("a", modifiers: [.command, .control])
            .disabled(!controller.canAsk || small != nil)
            Button("Read Page Text") { controller.openReader() }
                .disabled(front?.url == nil || front?.isLoading == true || controller.isPreparingReader || small != nil)
            Button(front?.translator == nil ? "Translate Page" : OrivStrings.showOriginal) { controller.translatePage(front) }
                .disabled(front?.canTranslate != true)
            if PageSummary.isOffered {
                Button(front?.summary == nil ? "Summarize Page" : "Close Summary") { controller.summarizePage(front) }
                    .disabled(front?.canSummarize != true)
            }
            Button(OrivStrings.hidePart) { controller.hidePartOfPage(front) }.keyboardShortcut("h", modifiers: [.command, .control])
                .disabled(front?.canHideItems != true)
            Divider()
            SplitViewMenuItems(controller: controller)
            Divider()
            Button("Zoom In") { front?.zoomIn() }.keyboardShortcut("+")
            Button("Zoom Out") { front?.zoomOut() }.keyboardShortcut("-")
            Button("Actual Size") { front?.resetZoom() }.keyboardShortcut("0")
        }
        if controller.session.settings.developerTools.allowsWebInspector {
            CommandMenu("Develop") { DevelopMenu(controller: controller, small: small) }
        }
        CommandMenu("Library") {
            let session = (small?.controller ?? controller).session
            Button(session.isBookmarked(front?.url) ? OrivStrings.removeBookmark : OrivStrings.addBookmark) { session.toggleBookmark(front) }.keyboardShortcut("d")
                .disabled(front?.url == nil || front?.isPrivate == true)
            Button(OrivStrings.bookmarks) { if !controller.session.isExternalPrivate { openWindow(id: "browser") }; controller.library = .bookmarks }.keyboardShortcut("b", modifiers: [.command, .shift])
            Button(OrivStrings.history) { if !controller.session.isExternalPrivate { openWindow(id: "browser") }; controller.library = .history }.keyboardShortcut("y")
            Button(OrivStrings.downloads) { if !controller.session.isExternalPrivate { openWindow(id: "browser") }; controller.library = .downloads }.keyboardShortcut("j", modifiers: [.command, .option])
            Button(OrivStrings.earlierTabs) { if !controller.session.isExternalPrivate { openWindow(id: "browser") }; controller.library = .earlier }
                .disabled(controller.session.isExternalPrivate)
            Button(OrivStrings.otherDevices) { controller.library = .devices }
            Divider()
            Button("Import Bookmarks…") {
                openWindow(id: "browser")
                Self.bookmarkImporter(front: controller, regular: regularController).importBookmarks()
            }
            Button("Export Bookmarks…") { controller.exportBookmarks() }.disabled(controller.savedBookmarks.isEmpty)
            Divider()
            Button(OrivStrings.openPasswords) { PasswordsWindowPresenter.shared.show() }
            Button("Password AutoFill Help…") { if !controller.session.isExternalPrivate { openWindow(id: "browser") }; controller.passwordsGuideRequest += 1 }
            Button(OrivStrings.openApplePasswords) { ApplePasswords.open() }
            Divider()
            Button("Manage Website Data…") { controller.showWebsiteData = true }
            Button("Clear Browsing Data…") { controller.showClearBrowsingData = true }.keyboardShortcut(.delete, modifiers: [.command, .shift])
        }
    }
}

/// Shown only while Allow Web Inspector is on, as Safari shows its Develop menu.
/// Every change here applies to the selected tab alone and lasts until it closes.
private struct DevelopMenu: View {
    let controller: BrowserController
    let small: SmallWindow?
    private var tab: BrowserTab? { small?.tab ?? controller.session.frontTab }

    var body: some View {
        // Hidden when this version of macOS no longer has WebKit's private inspector.
        if WebInspector.isAvailable {
            Button("Show Web Inspector") { tab?.showWebInspector() }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(tab?.canUseWebInspector != true)
            Button("Show JavaScript Console") { tab?.showJavaScriptConsole() }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(tab?.canUseWebInspector != true)
            Button("Start Element Selection") { tab?.toggleElementSelection() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(tab?.canUseWebInspector != true)
            Divider()
        }
        Button(OrivStrings.showPageSource) { controller.showPageSource() }
            .keyboardShortcut("u", modifiers: [.command, .option])
            .disabled(tab?.url == nil || tab?.isLoading == true || controller.isPreparingSource || small != nil)
        Divider()
        Button("Empty Caches") { controller.emptyCaches() }
            .keyboardShortcut("e", modifiers: [.command, .option])
        Divider()
        Toggle("Disable JavaScript", isOn: Binding(
            get: { tab?.allowsJavaScript == false },
            set: { tab?.setAllowsJavaScript(!$0) }
        )).disabled(tab == nil)
        Picker("User Agent", selection: Binding(
            get: { tab?.userAgent ?? .standard },
            set: { tab?.setUserAgent($0) }
        )) {
            ForEach(DeveloperUserAgent.allCases) { agent in
                Text(agent.title).tag(agent)
                if agent == .standard { Divider() }
            }
        }.disabled(tab == nil)
    }
}

private struct BrowserControllerFocusKey: FocusedValueKey { typealias Value = BrowserController }
extension FocusedValues {
    var browserController: BrowserController? {
        get { self[BrowserControllerFocusKey.self] }
        set { self[BrowserControllerFocusKey.self] = newValue }
    }
}

/// View menu items for split view. ⌥⌘\ opens a split with a new tab, or separates the split on screen.
struct SplitViewMenuItems: View {
    let controller: BrowserController

    var body: some View {
        if let split = controller.session.visibleSplit {
            Button("Separate Split View") { controller.separateSplit() }.keyboardShortcut("\\", modifiers: [.command, .option])
            Button("Swap Split Panes") { controller.swapSplit() }.disabled(!controller.splitPanesShown)
            Button("Equalize Split Panes") { controller.equalizeSplit() }
                .disabled(!controller.splitPanesShown || abs(split.fraction - TabSplit.defaultFraction) < 0.01)
            Button("Focus Other Split Pane") { controller.focusSplitPartner() }
        } else {
            Button("Split View with New Tab") { controller.splitWithNewTab() }
                .keyboardShortcut("\\", modifiers: [.command, .option])
                .disabled(controller.session.selectedTab == nil)
        }
    }
}
