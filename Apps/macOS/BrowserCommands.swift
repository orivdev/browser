import BrowserCore
import BrowserEngine
import SwiftUI

struct BrowserCommands: Commands {
    let regularController: BrowserController
    @FocusedValue(\.browserController) private var focusedController
    private var controller: BrowserController { focusedController ?? regularController }
    var profiles: BrowserProfiles? = nil
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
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
            Button("Close") { controller.closeTabOrPanel() }.keyboardShortcut("w")
            Button("Reopen Closed Tab") { controller.session.reopenClosedTab() }
                .keyboardShortcut("t", modifiers: [.command, .shift]).disabled(!controller.session.canReopenTab)
        }
        CommandGroup(after: .textEditing) {
            Button("AutoFill Password…") { controller.passwordFillRequest += 1 }
                .keyboardShortcut("p", modifiers: [.command, .option, .shift])
            Divider()
            Button("Find in Page…") { if !controller.session.isExternalPrivate { openWindow(id: "browser") }; controller.findRequest += 1 }.keyboardShortcut("f")
                .disabled(controller.session.frontTab?.url == nil)
            Button("Find Next") { controller.findBackwards = false; controller.findNextRequest += 1 }.keyboardShortcut("g")
            Button("Find Previous") { controller.findBackwards = true; controller.findNextRequest += 1 }.keyboardShortcut("g", modifiers: [.command, .shift])
            Button("Use Selection for Find") { controller.findSelectionRequest += 1 }.keyboardShortcut("e")
                .disabled(controller.session.frontTab?.url == nil)
        }
        CommandGroup(after: .undoRedo) {
            Button("Undo Remove Bookmark") { controller.session.undoBookmarkRemoval() }.disabled(!controller.session.canUndoBookmarkRemoval)
        }
        CommandGroup(replacing: .printItem) {
            Button("Print…") { controller.printPage() }.keyboardShortcut("p")
                .disabled(controller.session.frontTab?.url == nil || controller.session.frontTab?.isLoading == true)
            Button("Export as PDF…") { controller.exportPage(asPDF: true) }.disabled(controller.session.frontTab?.url == nil || controller.isExportingPage)
            Button("Save Web Archive…") { controller.exportPage(asPDF: false) }.keyboardShortcut("s")
                .disabled(controller.session.frontTab?.url == nil || controller.isExportingPage)
        }
        CommandMenu("Navigate") {
            Button("Open Location…") { if !controller.session.isExternalPrivate { openWindow(id: "browser") }; controller.focusAddress() }.keyboardShortcut("l")
            Divider()
            Button("Open Preview as Tab") { controller.keepPreview() }.keyboardShortcut("o")
                .disabled(controller.session.visiblePreview == nil)
            Divider()
            Button("Back") { controller.session.frontTab?.goBack() }.keyboardShortcut("[")
                .disabled(controller.session.frontTab?.canGoBack != true)
            Button("Forward") { controller.session.frontTab?.goForward() }.keyboardShortcut("]")
                .disabled(controller.session.frontTab?.canGoForward != true)
            Button("Reload Page") { controller.session.frontTab?.reload() }.keyboardShortcut("r")
                .disabled(controller.session.frontTab?.url == nil)
            Button("Reload Page From Origin") { controller.session.frontTab?.reloadFromOrigin() }.keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(controller.session.frontTab?.url == nil)
            Button("Stop Loading") { controller.session.frontTab?.stop() }.keyboardShortcut(".")
            Button(controller.session.frontTab?.isAudioMuted == true ? "Unmute Tab" : "Mute Tab") {
                controller.session.frontTab?.toggleAudioMute()
            }
            .keyboardShortcut("m", modifiers: [.command, .control])
            .disabled(controller.session.frontTab?.url == nil)
            Button("Reload Without Cache") { controller.session.frontTab?.reloadFromOrigin() }.keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(controller.session.frontTab?.url == nil)
            Divider()
            Button("Next Tab") { controller.session.selectRelativeTab(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Tab") { controller.session.selectRelativeTab(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
            ForEach(1...9, id: \.self) { number in
                Button(number == 9 ? "Select Last Tab" : "Select Tab \(number)") { controller.session.selectNumberedTab(number) }
                    .keyboardShortcut(KeyEquivalent(Character(String(number))))
            }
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
            Button("Read Page Text") { controller.openReader() }
                .disabled(controller.session.frontTab?.url == nil || controller.session.frontTab?.isLoading == true || controller.isPreparingReader)
            Divider()
            SplitViewMenuItems(controller: controller)
            Divider()
            Button("Zoom In") { controller.session.frontTab?.zoomIn() }.keyboardShortcut("+")
            Button("Zoom Out") { controller.session.frontTab?.zoomOut() }.keyboardShortcut("-")
            Button("Actual Size") { controller.session.frontTab?.resetZoom() }.keyboardShortcut("0")
        }
        if controller.session.settings.developerTools.allowsWebInspector {
            CommandMenu("Develop") { DevelopMenu(controller: controller) }
        }
        CommandMenu("Library") {
            Button("Toggle Bookmark") { controller.session.toggleBookmark(controller.session.frontTab) }.keyboardShortcut("d")
                .disabled(controller.session.frontTab?.url == nil || controller.session.frontTab?.isPrivate == true)
            Button("Bookmarks") { if !controller.session.isExternalPrivate { openWindow(id: "browser") }; controller.library = .bookmarks }.keyboardShortcut("b", modifiers: [.command, .shift])
            Button("History") { if !controller.session.isExternalPrivate { openWindow(id: "browser") }; controller.library = .history }.keyboardShortcut("y")
            Button("Downloads") { if !controller.session.isExternalPrivate { openWindow(id: "browser") }; controller.library = .downloads }.keyboardShortcut("j", modifiers: [.command, .option])
            Button(OrivStrings.otherDevices) { controller.library = .devices }
            Divider()
            Button("Import Bookmarks…") { controller.importBookmarks() }
            Button("Export Bookmarks…") { controller.exportBookmarks() }.disabled(controller.savedBookmarks.isEmpty)
            Divider()
            Button("Passwords…") { PasswordsWindowPresenter.shared.show() }
            Button("Password AutoFill Help…") { if !controller.session.isExternalPrivate { openWindow(id: "browser") }; controller.passwordsGuideRequest += 1 }
            Button("Open Apple Passwords…") { ApplePasswords.open() }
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
    private var tab: BrowserTab? { controller.session.frontTab }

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
        Button("Show Page Source") { controller.showPageSource() }
            .keyboardShortcut("u", modifiers: [.command, .option])
            .disabled(tab?.url == nil || tab?.isLoading == true || controller.isPreparingSource)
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
