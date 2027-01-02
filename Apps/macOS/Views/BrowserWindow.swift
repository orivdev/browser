import BrowserCore
import BrowserEngine
import SwiftUI
import WebKit

struct BrowserWindow: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.displayScale) private var displayScale
    @Environment(\.sidebarContrast) private var contrast
    @Environment(\.browserReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.chromeReduceTransparencyOverride) private var captureReduceTransparency
    @Bindable var controller: BrowserController
    var profiles: BrowserProfiles? = nil
    // Standalone private windows only need profiles for the tab menu.
    var sidebarProfiles: BrowserProfiles? = nil
    @State private var windowWidth: CGFloat = 1250
    @State private var sidebarClipWidth: CGFloat = MacBrowserLayout.sidebarWidth
    @State private var peekReturnFocus: NSResponder?
    /// The half of the page a sidebar tab is being dragged over.
    @State private var splitDrop: SplitDropHover?
    @State private var windowSidebarWidth: CGFloat?
    @State private var fullscreen = false
    @State private var windowActive = true
    @State private var windowContext = MacBrowserWindowContext()
    @State private var sidebarTabs = SidebarListHandle()
    @FocusState private var sidebarHeaderToggleFocused: Bool
    @State private var sidebarContainsKeyboardFocus = false
    @State private var addressFocused = false
    @State private var addressHovered = false
    @State private var inlineCompletionActive = false
    @State private var startAddressSlot: CGRect? = nil
    @State private var addressMorphOpacity: Double = 1
    @State private var addressMorphFadeTask: Task<Void, Never>?
    @State private var passwordGuideFallback = false
    @State private var requestingPassword = false
    @FocusState private var findFocused: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openWindow) private var openWindow

    private var ui: BrowserProfileUI { controller.profileUI }
    private var pageChrome: PageChrome { ui.pageChrome }
    private var session: BrowserSession { controller.session }
    private var tab: BrowserTab? { session.selectedTab }
    private var showsExternalPrivateBar: Bool { tab?.privateLink != nil }
    private var isPrivateWindow: Bool { session.isExternalPrivate || controller.profile == nil }
    private var isPrivateTab: Bool { tab?.isPrivate == true }
    private var v3Mode: OrivMacV3.AppearanceMode {
        OrivMacV3.AppearanceMode.resolve(theme: theme, colorScheme: colorScheme, isPrivateWindow: isPrivateWindow)
    }
    /// In split view the address stays in the toolbar, so neither pane takes the start-page look.
    private var isStartPage: Bool { tab?.url == nil && tab?.hasLoaded != true && displayedSplit == nil }
    /// The page a notice is over: the other pane's when it is about that one, else the selected tab's.
    private var noticePage: UUID? {
        if let partner = displayedSplit?.partner.id, controller.pageNotice?.page?.id == partner { return partner }
        return tab?.id
    }
    /// The split on screen and the tab beside the selected one, while both panes fit the window.
    private var displayedSplit: (split: TabSplit, partner: BrowserTab)? {
        guard let split = session.visibleSplit, let partner = session.splitPartner else { return nil }
        let pageWidth = pageCardWidth
        guard OrivMacV3.SplitView.fraction(split.fraction, width: pageWidth) != nil else { return nil }
        return (split, partner)
    }
    private var assistantLayout: AssistantLayout? {
        guard controller.assistantVisible else { return nil }
        return AssistantLayout(available: windowWidth - controller.sidebar.reservation - cardInset,
                               requested: controller.assistantPreferences.width, split: session.visibleSplit != nil)
    }
    private var pageCardWidth: CGFloat {
        windowWidth - controller.sidebar.reservation - cardInset - (assistantLayout?.reservation ?? 0)
    }
    private var startPageMode: OrivMacV3.AppearanceMode { isPrivateTab ? .private : v3Mode }
    private var effectiveAddressMode: OrivMacV3.AppearanceMode { (isStartPage && isPrivateTab) ? .private : v3Mode }
    private var usesEmbeddedPrivateStartCard: Bool { isStartPage && isPrivateTab && !isPrivateWindow }
    private var increasedContrast: Bool { contrast == .increased }
    private var usesReducedBackdrop: Bool { reduceTransparency || captureReduceTransparency || increasedContrast || theme.isT3Code }
    private var usesOpaqueToolbar: Bool {
        OrivMacV3.usesOpaqueSurface(theme: theme, reduceTransparency: reduceTransparency,
                                    captureReduceTransparency: captureReduceTransparency, contrast: contrast)
    }
    private var requiresSolidScrollEdge: Bool {
        reduceTransparency || captureReduceTransparency || increasedContrast || v3Mode == .black || theme.isT3Code
    }
    private var siteProtectionsActive: Bool {
        guard let tab, let url = tab.url else { return false }
        return session.adBlocker.isEnabled(for: url, isPrivate: tab.isPrivate)
            || PrivacyLayer.allCases.contains { session.settings.privacy.isEnabled($0, for: url, isPrivate: tab.isPrivate) }
    }
    private var toolbarInk: Color { OrivMacV3.Ink.primary(v3Mode) }
    private var toolbarSecondaryInk: Color { OrivMacV3.Ink.secondary(v3Mode, increasedContrast: increasedContrast) }
    private var activeProfileColor: ProfileColor { controller.sidebarProfileColor(in: profiles) ?? .mulberry }
    private var webpageFullscreen: Bool { controller.sidebar.webpageFullscreen }
    private var cardInset: CGFloat { webpageFullscreen ? OrivMacV3.Frame.webpageFullscreenInset : MacBrowserLayout.windowInset }
    private static let pageCardSpace = "browserPageCard"
    private var showsCrashNotice: Bool {
        !webpageFullscreen && profiles?.crashReports.showsNotice(in: controller) == true
    }
    /// The Library has a banner of its own, and Undo gets its full time where the person is looking.
    private var showsBookmarkUndo: Bool { session.bookmarkUndoOffer != nil && controller.library == nil }
    private var hasPageTopBars: Bool {
        showsExternalPrivateBar
            || showsCrashNotice
            || showsBookmarkUndo
            || profiles?.continuity.notice != nil
            || controller.browserNotice != nil
            || session.persistenceNotice != nil
    }
    private var compact: Bool { controller.sidebar.rail }
    private var pageRail: Bool { controller.sidebar.reservesRail }
    /// Stays for a moment after the last download finishes, to show it was saved.
    private var showsToolbarDownloads: Bool { controller.downloads.indicator != .idle }
    private var showsExpandedToolbarActions: Bool { (pageRail && assistantLayout == nil) || pageCardWidth >= 728 }
    private var canFillPassword: Bool {
        controller.canAutoFillPassword && !addressFocused && !findFocused && !sidebarContainsKeyboardFocus
    }
    private var reservesToolbarPasswordKey: Bool {
        controller.canAutoFillPassword && session.frontTab?.passwordFields.showsGlyph == false
    }
    private var trailingToolbarButtonCount: Int {
        2 + (reservesToolbarPasswordKey ? 1 : 0) + (toolbarExtensions != nil ? 1 : 0) + (displayedSplit != nil ? 1 : 0)
            + (showsExpandedToolbarActions && tab?.url != nil ? 1 : 0)
            + (showsExpandedToolbarActions && showsToolbarDownloads ? 1 : 0)
    }
    /// This profile's extensions, when it has any and the page in front isn't private.
    private var toolbarExtensions: BrowserExtensions? {
        guard let extensions = session.extensions, !extensions.active.isEmpty, tab?.isPrivate != true else { return nil }
        return extensions
    }
    private var toolbarSideWidth: CGFloat {
        let count = max(2, trailingToolbarButtonCount)
        let buttons = CGFloat(count) * OrivMacV3.ToolbarLayout.buttonSize
        let dividers = CGFloat(count - 1) * (OrivMacV3.ToolbarLayout.dividerSize.width + 2 * OrivMacV3.ToolbarLayout.dividerMarginHorizontal)
        let gaps = CGFloat(max(0, count * 2 - 2)) * OrivMacV3.ToolbarLayout.groupGap
        // Match the trailing action group on the leading side so the address
        // and the start-page column share the center of the page viewport.
        return ceil(buttons + dividers + gaps + 2 * OrivMacV3.ToolbarLayout.groupPadding)
    }
    private var showsAddressSuggestions: Bool {
        addressFocused && controller.addressProblem == nil && ui.hasAddressText
    }
    private var addressWidth: CGFloat {
        let cardWidth = max(0, pageCardWidth)
        let reserved = 2 * (OrivMacV3.ToolbarLayout.paddingHorizontal + toolbarSideWidth + OrivSpacing.small)
        let ideal = addressFocused ? OrivMacV3.ToolbarLayout.addressFocusWidth : OrivMacV3.ToolbarLayout.addressRestWidth
        return min(ideal, max(OrivMacV3.ToolbarLayout.addressMinWidth, cardWidth - reserved))
    }
    private var addressHeight: CGFloat {
        addressFocused ? OrivMacV3.ToolbarLayout.addressFocusHeight : OrivMacV3.ToolbarLayout.addressRestHeight
    }
    private var compactAddress: String? { tab?.url.flatMap(URLDisplay.site) }
    private var compactAddressWidth: CGFloat? {
        guard !addressFocused, let compactAddress else { return nil }
        let width = (compactAddress as NSString).size(withAttributes: [.font: AddressField.restFont]).width
        return ceil(width) + OrivSpacing.xs
    }
    private var emptyPageColor: ChromeColor {
        PageChrome.resolveCanvas(OrivMacV3.Card.fill(v3Mode), scheme: isPrivateWindow ? .dark : colorScheme)
    }
    private var contentUnderChrome: Bool { pageChrome.showsContentUnderChrome && !reduceTransparency && !captureReduceTransparency && contrast != .increased }
    /// Glass looks can let the blurred desktop show through the window backdrop, unless
    /// accessibility settings, Black or a private window call for an opaque window.
    private var showsDesktopThrough: Bool {
        usesWindowMaterial && !usesReducedBackdrop && !isPrivateWindow
    }
    private var usesWindowMaterial: Bool {
        !fullscreen && !theme.isT3Code && !reduceTransparency && !captureReduceTransparency
            && contrast != .increased && !BackgroundUIMode.isEnabled
    }


    private var sceneContent: some View {
        routedContent.typeBoundary()
            .background(BrowserKeyRouter(session: session, fillPassword: fillPassword, controller: controller,
                                         controlTabOrder: profiles?.controlTabOrder ?? .recent))
            .environment(\.siteIcons, session.siteIcons)
            .focusedSceneValue(\.browserController, controller)
    }

    private var windowLifecycle: some View {
        sceneContent.typeBoundary()
            .onAppear(perform: prepareWindow)
            .background { AddressSuggestionUpdates(controller: controller, isEditing: addressFocused) }
            .onChange(of: controller.sidebarDragID) { _, _ in
                addressFocused = false
                findFocused = false
                sidebarHeaderToggleFocused = false
                sidebarContainsKeyboardFocus = false
                peekReturnFocus = nil
                session.activateSelectedTab()
                syncAddress()
            }
            .onChange(of: controller.scoped(session.selectedTabID)) { old, new in
                guard old.owner == new.owner else { return }
                // Leave focus without the focus spring: the capsule is already moving home in
                // this switch, and a second, later resize read as a stutter.
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) { addressFocused = false; endAddressEditing() }
                syncAddress()
                controller.addressProblem = nil
                // The find bar belongs to the page it searched; leave no match selected there.
                if let previous = old.value { session.tabs.first { $0.id == previous }?.clearFind() }
                ui.showFind = false; ui.showSiteInfo = false; ui.showProtection = false
                moveKeysToFocusedPane(from: old.value)
            }
            .onChange(of: controller.scoped(session.visiblePreview?.id)) { old, new in
                guard old.owner == new.owner else { return }
                previewChanged()
            }
            .onChange(of: displayedSplit != nil, initial: true) { _, shown in controller.splitPanesShown = shown }
            .onChange(of: controller.sidebar.dragging) { _, dragging in if !dragging { splitDrop = nil } }
            .onChange(of: controller.scoped(controller.addressFocusDismissRequest)) { old, new in
                guard old.owner == new.owner else { return }
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) { addressFocused = false; endAddressEditing() }
                syncAddress()
            }
            .onChange(of: controller.scoped(tab?.url)) { old, new in
                if old.owner == new.owner, !addressFocused { syncAddress() }
            }
            .onChange(of: isStartPage) { _, _ in
                // The capsule moves home in the same frame as the page content, then fades in.
                // A travelling morph is driven frame by frame on the main thread, which a tab
                // switch keeps busy (web view mount, sidebar, start page), so it stuttered and
                // its glass drifted away from the text. The last measured slot is kept, so a
                // return to a start page lands exactly in its first frame.
                addressMorphFadeTask?.cancel()
                addressMorphFadeTask = nil
                guard !BackgroundUIMode.isEnabled else { addressMorphOpacity = 1; return }
                var instant = Transaction()
                instant.animation = nil
                withTransaction(instant) { addressMorphOpacity = OrivMacV3.Motion.addressSwitchStartOpacity }
                addressMorphFadeTask = Task { @MainActor in
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    withAnimation(OrivMacV3.Motion.addressSwitchFade(reduceMotion: reduceMotion)) {
                        addressMorphOpacity = 1
                    }
                }
            }
            .onChange(of: addressFocused) { _, focused in
                ui.editingAddress = focused
                if !focused { inlineCompletionActive = false; controller.addressProblem = nil }
            }
    }

    #if DEBUG
    /// How often any window's whole body ran, for tests.
    static var bodyRuns = 0
    #endif

    var body: some View {
        #if DEBUG
        let _ = Self.bodyRuns += 1
        #endif
        windowLifecycle.typeBoundary()
            .onChange(of: controller.scoped(controller.findRequest)) { old, new in
                guard old.owner == new.owner else { return }
                // Reopening shows the last query's matches again, as other browsers do. Focusing
                // the field selects its text, so typing replaces the query.
                if !ui.showFind, !ui.findText.isEmpty { searchPage() }
                ui.showFind = true
                if findFocused, let editor = windowContext.window?.firstResponder as? NSTextView, editor.isFieldEditor {
                    editor.selectAll(nil)
                }
                findFocused = true
            }
            .onChange(of: controller.scoped(controller.findSelectionRequest)) { old, new in
                guard old.owner == new.owner else { return }
                controller.useSelectionForFind()
            }
            .onChange(of: controller.scoped(controller.findNextRequest)) { old, new in
                guard old.owner == new.owner else { return }

                ui.showFind = true
                if ui.findText.isEmpty { findFocused = true }
                else { session.frontTab?.find(ui.findText, backwards: controller.findBackwards, caseSensitive: ui.findCaseSensitive) }
            }
            .onChange(of: controller.scoped(controller.passwordsGuideRequest)) { old, new in
                guard old.owner == new.owner else { return }
                showPasswordHelp()
            }
            .onChange(of: controller.scoped(controller.passwordFillRequest)) { old, new in
                guard old.owner == new.owner else { return }
                fillPassword()
            }
            .onChange(of: glyphRequest) { old, new in
                guard old?.tabID == new?.tabID, old?.count != new?.count else { return }
                fillPassword()
            }
            .onChange(of: scenePhase) { _, phase in if phase != .active { session.saveNow() } }
            .task(id: controller.scoped(selectedPage)) { observeSelectedPage() }
            .onChange(of: controller.scoped(emptyPageColor), initial: true) { _, color in pageChrome.setEmptyPageColor(color.value) }
            .onChange(of: colorScheme) { _, _ in pageChrome.requestSample() }
            .onDisappear {
                controller.dismissKeyboardPanels()
                addressMorphFadeTask?.cancel()
                addressMorphFadeTask = nil
                pageChrome.observe(nil)
            }
    }

    private struct GlyphRequest: Equatable {
        let tabID: UUID
        let count: Int
    }

    private var glyphRequest: GlyphRequest? {
        tab.map { GlyphRequest(tabID: $0.id, count: $0.passwordFields.glyphRequest) }
    }

    private func showPasswordHelp(fallback: Bool = false) {
        passwordGuideFallback = fallback
        ui.showPasswords = true
    }

    private func fillPassword() {
        guard !requestingPassword else { return }
        // Oriv Passwords first when it has logins for this field; Apple Passwords otherwise.
        if let tab = session.frontTab, canFillPassword, PasswordAssistant.shared.requestSuggestions(in: tab) { return }
        guard canFillPassword, let tab = session.frontTab, let window = windowContext.window else {
            showPasswordHelp(fallback: true)
            return
        }
        requestingPassword = true
        Task { @MainActor in
            defer { requestingPassword = false }
            let requested = await ApplePasswords.requestFill(in: tab, window: window, picker: AppKitPasswordPicker()) {
                session.frontTab === tab
            }
            if !requested, session.frontTab === tab { showPasswordHelp(fallback: true) }
        }
    }

    private func prepareWindow() {
        session.activateSelectedTab()
        syncAddress()
        if controller.addressFocusRequestAtProfileSwitch == nil,
           tab?.url == nil, tab?.hasLoaded != true {
            controller.focusAddress()
        }
        if !session.isExternalPrivate {
            profiles?.showPrivateWindow = { openWindow(id: "private-browser", value: $0) }
            if !BackgroundUIMode.isEnabled { profiles?.showRegularWindow = { openWindow(id: "browser") } }
            profiles?.smallWindows.bringForward()
        }
    }

    private var profileSwitchFocus: (() -> Bool)? {
        guard controller.addressFocusRequestAtProfileSwitch != nil else { return nil }
        return { controller.session.isProfileActive && controller.activeAddressFocusRequest == 0 }
    }

    private var selectedPage: String {
        let id = tab?.id.uuidString ?? "none"
        let hasPage = tab?.url != nil || tab?.hasLoaded == true
        return "\(id)-\(hasPage)"
    }

    private func observeSelectedPage() {
        let selected = tab
        let isPrivate = selected?.isPrivate == true
        if let selected, selected.url != nil || selected.hasLoaded {
            pageChrome.observe(selected.webView, isPrivate: isPrivate)
        } else {
            pageChrome.observe(nil, isPrivate: isPrivate)
        }
    }

    private var displayedSidebarWidth: CGFloat {
        controller.sidebar.isResizing ? controller.sidebar.width : sidebarClipWidth
    }

    private var shell: some View {
        let cardRadius = webpageFullscreen ? .zero : OrivMacV3.Radius.pageCard
        let cardShape = RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
        return ZStack(alignment: .topLeading) {
            if !webpageFullscreen {
                // The start page draws its text on the backdrop, so it keeps most of it.
                let backdropOpacity = !showsDesktopThrough ? 1 : isStartPage
                    ? max(controller.sidebarLook.backdropOpacity, SidebarLook.startPageMinimumBackdropOpacity)
                    : controller.sidebarLook.backdropOpacity
                if backdropOpacity < 1 {
                    WindowBackdropMaterial(material: .underWindowBackground)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                OrivMacV3.Backdrop.BackdropView(
                    mode: v3Mode,
                    startPage: isStartPage && !usesEmbeddedPrivateStartCard,
                    profileColor: activeProfileColor,
                    reduced: usesReducedBackdrop,
                    tint: isPrivateWindow ? nil : controller.sidebarLook.backdropTint(
                        profile: controller.sidebarProfileColor(in: profiles), dark: v3Mode == .dark)
                )
                .opacity(backdropOpacity)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            ZStack(alignment: .top) {
                page.typeBoundary()
                if showsAddressSuggestions && !webpageFullscreen {
                    addressSuggestionsScrim
                        .zIndex(0.5)
                        .transition(.opacity)
                }
                mainTopBar.typeBoundary().zIndex(1)
                    .opacity(webpageFullscreen ? 0 : 1)
                    .allowsHitTesting(!webpageFullscreen)
                    .accessibilityHidden(webpageFullscreen)
                splitFocusBars.typeBoundary().zIndex(2)
                splitDropLayer.typeBoundary().zIndex(3)
            }
            // The start page reports its address slot in this space, which is the
            // overlay's own origin, so top bars above the start page are included.
            .coordinateSpace(name: Self.pageCardSpace)
            .overlay {
                GeometryReader { cardProxy in
                    let startRect = startAddressSlot
                    let useStartSlot = isStartPage && !webpageFullscreen
                    let targetWidth: CGFloat = {
                        if useStartSlot {
                            if let startRect, startRect.width > 0 { return startRect.width }
                            return OrivMacV3.StartLayout.columnWidth(for: cardProxy.size.width)
                        }
                        return addressWidth
                    }()
                    let targetHeight: CGFloat = useStartSlot
                        ? OrivMacV3.StartLayout.bigFieldSize.height
                        : addressHeight
                    let leading: CGFloat = {
                        if useStartSlot, let startRect, startRect.width > 0 {
                            return layoutDirection == .rightToLeft ? cardProxy.size.width - startRect.maxX : startRect.minX
                        }
                        return (cardProxy.size.width - targetWidth) / 2
                    }()
                    let top: CGFloat = {
                        if useStartSlot, let startRect, startRect.width > 0 {
                            return startRect.minY
                        }
                        if useStartSlot {
                            return OrivMacV3.StartLayout.bigFieldTop(for: cardProxy.size, hasTopBars: hasPageTopBars)
                        }
                        return (MacBrowserLayout.headerHeight - targetHeight) / 2
                    }()
                    addressCapsule(isBigField: useStartSlot, width: targetWidth, height: targetHeight).typeBoundary()
                        .padding(.leading, max(0, leading))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .offset(y: top)
                        .opacity(webpageFullscreen ? 0 : addressMorphOpacity)
                        .allowsHitTesting(!webpageFullscreen)
                        .accessibilityHidden(webpageFullscreen)
                        // A start/page switch never animates geometry, even when focus changes in
                        // the same update (closing a focused new tab); focus alone still springs.
                        .transaction(value: isStartPage) { $0.animation = nil }
                        .animation(OrivMacV3.Motion.addressFocus(reduceMotion: reduceMotion), value: addressFocused)
                }
            }
            .animation(OrivMacV3.Motion.standard(reduceMotion: reduceMotion), value: showsAddressSuggestions)
            .background {
                if !isStartPage {
                    OrivMacV3.Card.fill(v3Mode)
                } else if usesEmbeddedPrivateStartCard {
                    OrivMacV3.Backdrop.BackdropView(mode: .private, startPage: true, reduced: usesReducedBackdrop)
                } else {
                    OrivMacV3.Card.fillStartPage
                }
            }
            .clipShape(cardShape)
            .overlay {
                if !webpageFullscreen {
                    cardShape.strokeBorder(
                        OrivMacV3.Card.rim(usesEmbeddedPrivateStartCard ? .private : v3Mode, increasedContrast: contrast == .increased),
                        lineWidth: contrast == .increased ? OrivOutline.enhanced : OrivOutline.hairline
                    )
                    .allowsHitTesting(false)
                    if let tab, tab.agent != nil, displayedSplit == nil {
                        AgentTabEdge(tab: tab, server: .shared, radius: cardRadius, increasedContrast: increasedContrast)
                    }
                }
            }
            .browserGeometryMarker("browserPageCardGeometry")
            .orivV3Shadow(webpageFullscreen || (isStartPage && !usesEmbeddedPrivateStartCard) ? .none : OrivMacV3.Card.elevation(v3Mode))
            .padding(.leading, controller.sidebar.reservation)
            .padding(.trailing, cardInset + (assistantLayout?.reservation ?? 0))
            .padding(.vertical, cardInset)
            // The page receives one final viewport update, never interpolated widths.
            .transaction(value: controller.sidebar.reservation) { $0.animation = nil; $0.disablesAnimations = true }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let layout = assistantLayout, let tab, let conversation = controller.conversation(for: tab) {
                HStack(spacing: .zero) {
                    SidebarResizeGrip(width: layout.width, direction: layoutDirection == .leftToRight ? .rightToLeft : .leftToRight,
                                      label: "Assistant width", resetWidth: AssistantLayout.preferred) { width, dragging in
                        let preferences = controller.assistantPreferences
                        preferences.width = min(layout.maximum, max(AssistantLayout.range.lowerBound, width))
                        if !dragging { preferences.rememberWidth() }
                    }
                    .frame(width: MacBrowserLayout.sidebarResizeGripWidth)
                    AssistantPanel(controller: controller, conversation: conversation)
                        .id(conversation.id)
                        .frame(width: layout.width)
                        .browserGeometryMarker("assistantGeometry")
                        .background(theme.surface)
                        .clipShape(cardShape)
                        .overlay { cardShape.strokeBorder(OrivMacV3.Card.rim(v3Mode, increasedContrast: increasedContrast),
                                                         lineWidth: increasedContrast ? OrivOutline.enhanced : OrivOutline.hairline) }
                        .orivV3Shadow(OrivMacV3.Card.elevation(v3Mode))
                }
                .padding([.trailing, .vertical], cardInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .transition(.opacity)
            }
            HStack(spacing: .zero) {
                sidebarPanel.typeBoundary()
                if !railHeader {
                    SidebarResizeGrip(width: controller.sidebar.expandedWidth, direction: layoutDirection,
                                      resize: resizeSidebar)
                        .frame(width: MacBrowserLayout.sidebarResizeGripWidth)
                        .padding(.vertical, OrivSpacing.xl)
                }
            }
            .padding(.leading, MacBrowserLayout.windowInset)
            .opacity(webpageFullscreen ? 0 : 1)
            .allowsHitTesting(!webpageFullscreen)
            .accessibilityHidden(webpageFullscreen)
        }
        .typeBoundary()
        .environment(\.colorScheme, isPrivateWindow ? .dark : colorScheme)
        .environment(\.v3AppearanceMode, v3Mode)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Browser")
        .ignoresSafeArea(.container, edges: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            windowWidth = $0
        }
        .onAppear {
            windowSidebarWidth = controller.sidebar.expandedWidth
            sidebarClipWidth = controller.sidebar.width
        }
        .onChange(of: controller.sidebarDragID) { _, _ in
            if let windowSidebarWidth { controller.sidebar.setExpandedWidth(windowSidebarWidth) }
        }
        .onChange(of: controller.scoped(controller.sidebar.transition)) { previous, next in
            let sidebarAnimation: Animation? = controller.sidebar.isResizing || previous.owner != next.owner
                ? nil
                : (previous.value.peeking || next.value.peeking
                   ? OrivMacV3.Motion.quick(reduceMotion: reduceMotion)
                   : OrivMacV3.Motion.standardGeometry(reduceMotion: reduceMotion))
            withAnimation(sidebarAnimation) {
                sidebarClipWidth = next.value.width
            }
        }
        .onChange(of: controller.scoped(controller.sidebar.peeking)) { old, new in
            guard old.owner == new.owner else { return }
            let open = new.value
            if open { peekReturnFocus = windowContext.window?.firstResponder }
            else if sidebarContainsKeyboardFocus {
                if let peekReturnFocus { windowContext.window?.makeFirstResponder(peekReturnFocus) }
                peekReturnFocus = nil
            }
        }
        .onChange(of: controller.scoped(controller.sidebarToggleRequest)) { old, new in
            guard old.owner == new.owner else { return }
            toggleSidebar()
        }
        .onChange(of: controller.scoped(controller.tabSearchPanel)) { old, new in
            guard old.owner == new.owner else { return }
            let open = new.value
            if !open { restoreSearchFocus() }
        }
        .typeBoundary()
        .onDisappear { controller.sidebar.cancel(); controller.tabHoverCard.dismiss() }
        .background(SidebarWindowEvents(controller: controller, profiles: controller === profiles?.controller ? profiles : nil, tabList: sidebarTabs, layoutDirection: layoutDirection, dismiss: dismissSidebarOverlay))
        .navigationTitle(session.isExternalPrivate ? "Oriv — Private" : profiles.map { "\(AppIdentity.name) — \($0.active.name)" } ?? AppIdentity.name)
        .background(BrowserWindowChrome(windowContext: windowContext, compact: controller.sidebar.reservesRail, sidebarWidth: controller.sidebar.width,
            backdrop: OrivMacV3.Backdrop.reduced(v3Mode), usesWindowMaterial: usesWindowMaterial,
            darkWindowControls: isPrivateWindow,
            initialContentFocus: tab?.url != nil || tab?.hasLoaded == true ? tab?.webView : nil,
            shouldApplyProfileSwitchFocus: profileSwitchFocus, profileEpoch: controller.sidebarDragID,
            stateChanged: { fullscreen = $0; windowActive = $1 },
            contentWidthChanged: { controller.sidebar.resize(availableWidth: $0) }))
        .overlay { TabHoverCardOverlay(controller: controller, tabs: sidebarTabs) }
        .overlay(alignment: .topLeading) {
            if controller.tabSearchPanel {
                SidebarSearchPanel(controller: controller, profileColor: controller.sidebarProfileColor(in: profiles), dismiss: { controller.dismissTabSearch() })
                    .frame(width: min(360, windowWidth - 16), height: min(420, (windowContext.window?.contentView?.bounds.height ?? 600) - 32))
                    .padding(.leading, min(MacBrowserLayout.railReservation, max(MacBrowserLayout.windowInset, windowWidth - 376)))
                    .padding(.top, MacBrowserLayout.windowInset + MacBrowserLayout.sidebarTitlebarHeight + OrivSpacing.large)
                    .transition(.opacity)
            }
        }
        .animation(OrivMacV3.Motion.popover(reduceMotion: reduceMotion), value: controller.tabSearchPanel)
        .overlay {
            if controller.commandBarPresented {
                GeometryReader { geometry in
                    let top = OrivMacV3.CommandBar.topOffset(window: geometry.size.height)
                    // A private tab's bar wears private chrome, even in a regular window.
                    let barMode: OrivMacV3.AppearanceMode = controller.commandBarIsPrivate ? .private : v3Mode
                    ZStack(alignment: .top) {
                        OrivMacV3.CommandBar.scrim(barMode, increasedContrast: increasedContrast)
                            .overlay { AddressScrimHitArea { controller.dismissCommandBar() } }
                            .transition(.opacity.animation(OrivMacV3.Motion.quick))
                        CommandBarPanel(controller: controller, profiles: profiles, mode: barMode,
                                        width: OrivMacV3.CommandBar.width(window: geometry.size.width),
                                        maxHeight: min(OrivMacV3.CommandBar.maxHeight,
                                                       geometry.size.height - top - OrivMacV3.CommandBar.bottomMargin))
                            .environment(\.colorScheme, barMode.isDark ? .dark : colorScheme)
                            .browserGeometryMarker("commandBarGeometry")
                            .padding(.top, top)
                            .transition(reduceMotion ? .opacity
                                        : .asymmetric(insertion: .opacity.combined(with: .scale(scale: OrivMacV3.CommandBar.openScale, anchor: .top))
                                                        .combined(with: .offset(y: OrivMacV3.CommandBar.openOffsetY)),
                                                      removal: .opacity))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .ignoresSafeArea()
            }
        }
        .animation(OrivMacV3.Motion.popover(reduceMotion: reduceMotion), value: controller.commandBarPresented)
        .overlay { tabSwitcherOverlay.typeBoundary() }
        .typeBoundary()
        .overlayPreferenceValue(MacAddressBounds.self) { anchor in
            GeometryReader { geometry in
                if let anchor, showsAddressSuggestions {
                    let rect = geometry[anchor]
                    let leading = layoutDirection == .rightToLeft ? geometry.size.width - rect.maxX : rect.minX
                    addressSuggestions.frame(width: rect.width)
                        .environment(\.v3AppearanceMode, effectiveAddressMode)
                        .environment(\.colorScheme, effectiveAddressMode.isDark ? .dark : colorScheme)
                        .browserGeometryMarker("browserAddressSuggestionsGeometry")
                        .padding(.leading, max(0, leading))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .offset(y: rect.maxY + OrivMacV3.ToolbarLayout.suggestionsTopGap)
                        .transition(.opacity)
                }
                if let anchor, let problem = controller.addressProblem, !webpageFullscreen {
                    let rect = geometry[anchor]
                    let leading = layoutDirection == .rightToLeft ? geometry.size.width - rect.maxX : rect.minX
                    AddressProblemView(problem: problem, mode: effectiveAddressMode, increasedContrast: increasedContrast) {
                        controller.searchForAddressProblem()
                        dismissAddressEditing()
                    }
                    .frame(width: rect.width)
                    .environment(\.v3AppearanceMode, effectiveAddressMode)
                    .environment(\.colorScheme, effectiveAddressMode.isDark ? .dark : colorScheme)
                    .browserGeometryMarker("browserAddressProblemGeometry")
                    .padding(.leading, max(0, leading))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .offset(y: rect.maxY + OrivMacV3.ToolbarLayout.suggestionsTopGap)
                    .transition(.opacity)
                }
            }
            .animation(OrivMacV3.Motion.popover(reduceMotion: reduceMotion), value: showsAddressSuggestions)
            .animation(OrivMacV3.Motion.popover(reduceMotion: reduceMotion), value: controller.addressProblem)
        }
    }

    /// The ⌃Tab switcher, centred over the window while Control is held.
    private var tabSwitcherOverlay: some View {
        // Like the command bar, a private tab's switcher wears private chrome.
        let switcherMode: OrivMacV3.AppearanceMode = isPrivateTab || isPrivateWindow ? .private : v3Mode
        let opening: AnyTransition = reduceMotion ? .opacity
            : .opacity.combined(with: .scale(scale: OrivMacV3.TabSwitcher.openScale, anchor: .center))
        return GeometryReader { geometry in
            if controller.tabSwitcher.isPresented {
                ZStack {
                    // No visible scrim: the page stays readable during a short hold. A click outside cancels.
                    AddressScrimHitArea { controller.tabSwitcher.cancel() }
                    TabSwitcherPanel(controller: controller, mode: switcherMode,
                                     width: OrivMacV3.TabSwitcher.width(window: geometry.size.width),
                                     maxHeight: OrivMacV3.TabSwitcher.height(window: geometry.size.height))
                        .environment(\.colorScheme, switcherMode.isDark ? .dark : colorScheme)
                        .browserGeometryMarker("tabSwitcherGeometry")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.asymmetric(insertion: opening, removal: .opacity))
            }
        }
        .ignoresSafeArea()
        .animation(controller.tabSwitcher.isPresented ? OrivMacV3.Motion.quick : OrivMacV3.TabSwitcher.close,
                   value: controller.tabSwitcher.isPresented)
    }

    private var sidebarPanel: some View {
        VStack(spacing: 0) {
            sidebarHeader
            BrowserSidebar(controller: controller, profiles: profiles ?? sidebarProfiles, tabList: sidebarTabs,
                           profileTrailingInset: fullscreen && !railHeader ? MacBrowserLayout.fullscreenProfileTrailingInset : 0)
                .onPreferenceChange(SidebarKeyboardFocusKey.self) {
                    sidebarContainsKeyboardFocus = $0; controller.sidebar.focusInside = $0 || sidebarHeaderToggleFocused
                }

        }
        .frame(width: controller.sidebar.width).frame(maxHeight: .infinity)
        // One surviving toggle preserves focus across rail/fullscreen changes.
        // In fullscreen it shares the profile line instead of reserving a band.
        .overlay(alignment: .topLeading) {
            sidebarToggle
                .background {
                    if let profiles, fullscreen {
                        ProfileSidebarSwipeRegion(switcher: profiles.sidebarSwitch, controller: controller, kind: .titlebarControl)
                    }
                }
                .padding(.leading, railHeader ? MacBrowserLayout.railInset : controller.sidebar.width - MacBrowserLayout.sidebarInset - MacBrowserLayout.sidebarToggleSize)
                .padding(.top, railHeader ? (fullscreen ? MacBrowserLayout.railFullscreenTopInset : MacBrowserLayout.sidebarTitlebarHeight)
                                          : (fullscreen ? OrivSpacing.xs : MacBrowserLayout.sidebarToggleTopInset))
                .opacity(windowActive ? 1 : 0.75)
        }
        .browserGeometryMarker("browserSidebarGeometry")
        .frame(width: displayedSidebarWidth, alignment: .leading)
        .background {
            Color.clear.accessibilityHidden(true).browserGeometryMarker("sidebarSurfaceGeometry")
        }
        .modifier(OrivMaterial.navigation(look: controller.sidebarLook,
                                          profileColor: controller.sidebarProfileColor(in: profiles),
                                          isPrivateWindow: isPrivateWindow))
        .onHover { inside in controller.sidebar.panelInside = inside }
        .onChange(of: sidebarHeaderToggleFocused) { _, focused in controller.sidebar.focusInside = focused || sidebarContainsKeyboardFocus }
        .padding(.vertical, MacBrowserLayout.windowInset)
    }

    private func resizeSidebar(to width: CGFloat, dragging: Bool) {
        controller.sidebar.setExpandedWidth(width, resizing: dragging)
        sidebarClipWidth = controller.sidebar.width
        windowSidebarWidth = controller.sidebar.expandedWidth
        if !dragging, !controller.testing {
            UserDefaults.standard.set(Double(controller.sidebar.expandedWidth), forKey: SidebarPresentation.widthPreferenceKey)
        }
    }

    private func restoreSearchFocus() {
        guard let target = controller.tabSearchReturnFocus else { return }
        controller.tabSearchReturnFocus = nil
        let window = windowContext.window
        DispatchQueue.main.async {
            guard controller.session.isProfileActive, !controller.tabSearchPanel else { return }
            window?.makeFirstResponder(target)
        }
    }
    private func dismissSidebarOverlay() {
        controller.tabHoverCard.dismiss()
        controller.dismissTabSearch(); controller.sidebar.dismissOverlay()
        if let peekReturnFocus { windowContext.window?.makeFirstResponder(peekReturnFocus) }
        peekReturnFocus = nil
        restoreSearchFocus()
    }

    private var railHeader: Bool { compact || controller.sidebar.peeking }
    private var sidebarHeader: some View {
        Color.clear
            .frame(height: railHeader
                   ? (fullscreen ? MacBrowserLayout.railItemHeight + MacBrowserLayout.railFullscreenTopInset : MacBrowserLayout.sidebarTitlebarHeight + MacBrowserLayout.railItemHeight)
                   : (fullscreen ? 0 : MacBrowserLayout.sidebarTitlebarHeight))
            .background(BrowserDragRegion())
            .browserGeometryMarker("sidebarTitlebarGeometry")
            .accessibilityHidden(true)
    }

    private var sidebarToggle: some View {
        Button(action: toggleSidebar) {
            Image(systemName: layoutDirection == .rightToLeft ? "sidebar.right" : "sidebar.left").font(OrivIcon.toolbarFont).frame(width: railHeader ? MacBrowserLayout.railItemWidth : MacBrowserLayout.sidebarToggleSize, height: railHeader ? MacBrowserLayout.railItemHeight : MacBrowserLayout.sidebarToggleSize).contentShape(Rectangle())
        }
        .buttonStyle(SidebarToneButtonStyle()).focusable().focused($sidebarHeaderToggleFocused)
        .keyboardShortcut("s", modifiers: [.command, .option])
        .help(controller.sidebar.peeking ? "Keep Sidebar Expanded (⌥⌘S)" : railHeader ? "Expand Sidebar (⌥⌘S)" : "Collapse to Icon Rail (⌥⌘S)")
        .accessibilityLabel(controller.sidebar.peeking ? "Keep Sidebar Expanded" : railHeader ? "Expand Sidebar" : "Collapse Sidebar")
        .accessibilityValue(railHeader ? "Icon rail" : "Expanded")
        .accessibilityHint("Toggle sidebar with Option-Command-S")
        .accessibilityIdentifier("sidebarToggle")
        .browserGeometryMarker("sidebarToggleGeometry")
        .browserGeometryMarker("sidebarToggleKeyboardFocus", when: sidebarHeaderToggleFocused)
        .onKeyPress(.downArrow) {
            sidebarTabs.focus(session.selectedTabID)
            return .handled
        }
        .accessibilitySortPriority(2)
        .foregroundStyle(isPrivateWindow ? OrivMacV3.Ink.secondary(v3Mode, increasedContrast: increasedContrast) : theme.text)
    }

    private func toggleSidebar() {
        let returnFocus = sidebarHeaderToggleFocused || sidebarContainsKeyboardFocus || windowContext.sidebarContainsFocus
        if returnFocus { windowContext.window?.makeFirstResponder(nil) }
        controller.toggleSidebar()
        if returnFocus {
            DispatchQueue.main.async {
                guard controller.session.isProfileActive else { return }
                sidebarHeaderToggleFocused = true
            }
        }
    }

    private var mainTopBar: some View {
        HStack(spacing: OrivSpacing.small) {
            GlassEffectContainer(spacing: OrivMacV3.ToolbarLayout.groupGap) {
                navigationControls
            }
            .frame(width: toolbarSideWidth, alignment: .leading)
            Spacer(minLength: .zero)
            OrivMacV3.Card.fillStartPage
                .frame(minWidth: OrivMacV3.ToolbarLayout.addressMinWidth, idealWidth: addressWidth, maxWidth: addressWidth, maxHeight: OrivOutline.hairline)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            Spacer(minLength: .zero)
            GlassEffectContainer(spacing: OrivMacV3.ToolbarLayout.groupGap) {
                trailingControls
            }
            .frame(width: toolbarSideWidth, alignment: .trailing)
        }
        .padding(.horizontal, OrivMacV3.ToolbarLayout.paddingHorizontal)
        .frame(height: MacBrowserLayout.headerHeight)
        .background(alignment: .top) { toolbarScrollEdge }
        .background(BrowserDragRegion())
        .accessibilityIdentifier("mainTopBar")
        .browserGeometryMarker("browserTopBarGeometry")
    }

    @ViewBuilder private var toolbarScrollEdge: some View {
        if !isStartPage {
            if requiresSolidScrollEdge {
                Rectangle()
                    .fill(OrivMacV3.Toolbar.scrollEdge(v3Mode, tint: v3Mode == .black || isPrivateWindow ? nil : pageChrome.color, solid: true))
                    .frame(height: MacBrowserLayout.headerHeight)
                    .allowsHitTesting(false)
                    .browserGeometryMarker("browserSolidScrollEdgeGeometry")
            } else if pageChrome.sampledTop != nil && !hasPageTopBars {
                // A header pinned to the top edge (fixed, sticky, or an app shell's) continues
                // under the toolbar whether or not the page has scrolled. Otherwise WebKit
                // shows the page canvas there, which can differ from the header entirely.
                Rectangle()
                    .fill(OrivMacV3.Toolbar.scrollEdge(v3Mode, tint: isPrivateWindow ? nil : pageChrome.color, solid: true))
                    .frame(height: MacBrowserLayout.headerHeight)
                    .allowsHitTesting(false)
                    .browserGeometryMarker("browserPinnedEdgeGeometry")
            } else if pageChrome.hasScrolled && !hasPageTopBars {
                Rectangle()
                    .fill(OrivMacV3.Toolbar.scrollEdge(v3Mode, tint: isPrivateWindow ? nil : pageChrome.color, solid: false))
                    .frame(height: MacBrowserLayout.headerHeight + OrivMacV3.Toolbar.scrollEdgeFadeExtension)
                    .allowsHitTesting(false)
                    .browserGeometryMarker("browserSoftScrollEdgeGeometry")
            }
        }
    }

    private var toolbarGroupDivider: some View {
        Rectangle()
            .fill(OrivMacV3.Toolbar.divider(v3Mode, increasedContrast: increasedContrast))
            .frame(width: OrivMacV3.ToolbarLayout.dividerSize.width, height: OrivMacV3.ToolbarLayout.dividerSize.height)
            .padding(.horizontal, OrivMacV3.ToolbarLayout.dividerMarginHorizontal)
            .accessibilityHidden(true)
    }

    private var navigationControls: some View {
        HStack(spacing: OrivMacV3.ToolbarLayout.groupGap) {
            ToolbarButton(label: "Back", symbol: "chevron.backward", help: "Back (⌘[)", identifier: "backButton") { tab?.goBack() }
                .disabled(tab?.canGoBack != true)
            toolbarGroupDivider
            ToolbarButton(label: "Forward", symbol: "chevron.forward", help: "Forward (⌘])", identifier: "forwardButton") { tab?.goForward() }
                .disabled(tab?.canGoForward != true)
        }
        .padding(OrivMacV3.ToolbarLayout.groupPadding)
        .frame(height: OrivMacV3.ToolbarLayout.groupHeight)
        .modifier(OptionalForegroundStyle(color: usesOpaqueToolbar ? toolbarInk : nil))
        .orivV3Glass(OrivMacV3.Toolbar.groupTint(v3Mode), in: Capsule())
        .orivV3Shadow(OrivMacV3.Toolbar.groupShadow(v3Mode))
        .browserGeometryMarker("browserNavGroupGeometry")
    }

    /// The focus state alone does not stop AppKit's field editor: without this, a tab
    /// switch leaves the toolbar showing the full URL with a live selection.
    private func endAddressEditing() {
        guard let window = windowContext.window,
              let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
              editor.delegate is FocusAwareAddressField else { return }
        window.makeFirstResponder(nil)
    }

    private func addressCapsule(isBigField: Bool, width: CGFloat, height: CGFloat) -> some View {
        let mode = effectiveAddressMode
        let placeholder = isPrivateTab ? OrivStrings.privateSearch : OrivStrings.addressPlaceholder
        let recipe: OrivMacV3.GlassRecipe = isBigField
            ? OrivMacV3.StartPage.bigFieldFill(mode, focused: addressFocused)
            : (addressFocused
               ? OrivMacV3.Address.focusFill(mode)
               : (addressHovered ? OrivMacV3.Address.hoverFill(mode) : OrivMacV3.Address.restFill(mode)))
        let leadingPadding = isBigField
            ? OrivMacV3.StartLayout.bigFieldLeadingPadding
            : (addressFocused ? OrivMacV3.ToolbarLayout.addressFocusLeadingPadding : OrivMacV3.ToolbarLayout.addressRestPaddingHorizontal)
        let trailingPadding = isBigField
            ? OrivMacV3.StartLayout.bigFieldTrailingPadding
            : (addressFocused ? OrivMacV3.ToolbarLayout.addressFocusTrailingPadding : OrivMacV3.ToolbarLayout.addressRestPaddingHorizontal)
        let layoutSpacing = isBigField
            ? OrivMacV3.StartLayout.bigFieldGap
            : (addressFocused ? OrivMacV3.ToolbarLayout.addressFocusGap : OrivSpacing.xs)
        let fieldHeight = isBigField ? OrivMacV3.StartLayout.bigFieldTextHeight : OrivMacV3.ToolbarLayout.addressInlineIconSize
        let explicitInk: Color? = (usesOpaqueToolbar || (isBigField && isPrivateTab)) ? OrivMacV3.Ink.primary(mode) : nil
        let placeholderFont = isBigField
            ? OrivMacV3.Typography.startBigField
            : (addressFocused ? OrivMacV3.Typography.addressFocused : OrivType.body)
        let placeholderInk = isBigField
            ? OrivMacV3.StartPage.bigFieldPlaceholderInk(mode, increasedContrast: increasedContrast)
            : OrivMacV3.Ink.secondary(mode, increasedContrast: increasedContrast)
        let focusRingColor = isBigField
            ? OrivMacV3.StartPage.bigFieldFocusBorder(mode, increasedContrast: true)
            : OrivMacV3.Focus.addressRing(mode, increasedContrast: true)
        let focusHaloColor = isBigField
            ? OrivMacV3.StartPage.bigFieldFocusHalo(mode)
            : OrivMacV3.Address.focusHalo(mode)
        let shadow = isBigField
            ? OrivMacV3.StartPage.bigFieldShadow(mode)
            : (addressFocused ? OrivMacV3.Address.focusShadow(mode) : OrivMacV3.Address.restShadow(mode))
        return AddressBarLayout(centered: !isBigField && !addressFocused && compactAddress != nil, spacing: layoutSpacing) {
            addressLeadingControls(isBigField: isBigField, mode: mode)
            AddressEditor(controller: controller, isEditing: $addressFocused, placeholder: placeholder,
                          placeholderFont: placeholderFont, placeholderInk: placeholderInk, compactAddress: compactAddress,
                          compactWidth: compactAddressWidth, height: fieldHeight, foreground: explicitInk, isBigField: isBigField,
                          choose: chooseSuggestion, cancel: syncAddress,
                          onInlineCompletionChange: { inlineCompletionActive = $0 })
            addressTrailingControls(isBigField: isBigField, mode: mode)
        }
        .padding(.leading, leadingPadding)
        .padding(.trailing, trailingPadding)
        .frame(width: width, height: height)
        .background { AddressCapsuleHitArea { controller.focusAddress() } }
        .modifier(OptionalForegroundStyle(color: explicitInk))
        .orivV3Glass(recipe, in: Capsule())
        .overlay(alignment: .bottomLeading) {
            AddressProgressBar(
                tab: isBigField ? nil : tab,
                mode: mode,
                solid: requiresSolidScrollEdge,
                reduceMotion: reduceMotion
            )
            .clipShape(Capsule())
        }
        .overlay {
            if addressFocused {
                if increasedContrast {
                    OrivMacV3.CapsuleBorder(
                        color: focusRingColor,
                        lineWidth: OrivMacV3.Focus.addressRingWidth(increasedContrast: true)
                    )
                } else {
                    OrivMacV3.CapsuleBorder(
                        color: focusHaloColor,
                        lineWidth: OrivMacV3.Focus.addressHaloWidth,
                        inset: -OrivMacV3.Focus.addressHaloWidth
                    )
                }
            }
        }
        .orivV3Shadow(shadow)
        .environment(\.v3AppearanceMode, mode)
        .environment(\.colorScheme, mode.isDark ? .dark : colorScheme)
        .onHover { addressHovered = $0 }
        .anchorPreference(key: MacAddressBounds.self, value: .bounds) { $0 }
        .browserGeometryMarker("browserAddressGeometry")
        .browserGeometryMarker("browserAddressFocusedGeometry", when: addressFocused)
    }

    private func addressLeadingControls(isBigField: Bool, mode: OrivMacV3.AppearanceMode) -> some View {
        @Bindable var ui = self.ui
        return HStack(spacing: OrivSpacing.xs) {
            if isPrivateTab {
                let pill = OrivMacV3.Address.privatePillStyle(mode: mode, solid: requiresSolidScrollEdge, increasedContrast: increasedContrast)
                HStack(spacing: OrivMacV3.ToolbarLayout.privatePillGap) {
                    Image(systemName: "eyeglasses")
                    Text("Private")
                }
                .font(OrivMacV3.Typography.sectionLabel)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, OrivMacV3.ToolbarLayout.privatePillPaddingHorizontal)
                .frame(height: OrivMacV3.ToolbarLayout.privatePillHeight)
                .foregroundStyle(pill.ink)
                .background(pill.fill, in: Capsule())
                .overlay { OrivMacV3.CapsuleBorder(color: pill.border, lineWidth: pill.borderWidth) }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Private browsing")
                .browserGeometryMarker("privateAddressPillGeometry")
            }
            if isBigField {
                if !isPrivateTab {
                    Image(systemName: "magnifyingglass").font(OrivMacV3.Typography.startBigFieldSearchIcon)
                        .foregroundStyle(OrivMacV3.Ink.secondary(mode, increasedContrast: increasedContrast))
                        .frame(width: OrivMacV3.StartLayout.privateCardIconSize, height: OrivTarget.macCompact.height)
                        .accessibilityHidden(true).allowsHitTesting(false)
                        .browserGeometryMarker("browserAddressSearchIconGeometry")
                }
            } else if addressFocused {
                Image(systemName: "magnifyingglass").font(OrivMacV3.Typography.addressFocusSearchIcon)
                    .foregroundStyle(OrivMacV3.Address.focusSearchIconInk(mode, increasedContrast: increasedContrast))
                    .frame(width: OrivMacV3.ToolbarLayout.addressFocusIconWidth, height: OrivTarget.macCompact.height)
                    .accessibilityHidden(true).allowsHitTesting(false)
                    .browserGeometryMarker("browserAddressSearchIconGeometry")
            } else if let tab, tab.url != nil {
                let cue = ConnectionCue(tab)
                let cueColor: Color? = (usesOpaqueToolbar || cue == .notSecure || cue == .recording) ? cue.color(theme) : nil
                Button { ui.showSiteInfo.toggle() } label: {
                    HStack(spacing: OrivSpacing.xs) {
                        Image(systemName: cue.symbol).font(OrivIcon.toolbarFont)
                            .frame(width: OrivTarget.macCompact.width)
                        if cue == .notSecure { Text(cue.label).font(OrivType.detail.weight(.medium)).fixedSize() }
                    }
                    .frame(height: OrivTarget.macCompact.height)
                    .contentShape(Rectangle())
                }
                .toolbarTarget(active: ui.showSiteInfo)
                .modifier(OptionalForegroundStyle(color: cueColor))
                .accessibilityLabel("\(cue.label). Site information and permissions")
                .help("Site information and permissions")
                .browserGeometryMarker("browserSiteInformationGeometry")
                .background {
                    BrowserPopover(isPresented: $ui.showSiteInfo) {
                        SiteInformationView(session: session, tab: tab).environment(\.colorScheme, colorScheme)
                    }
                }
            } else {
                Image(systemName: "magnifyingglass").font(OrivIcon.toolbarFont)
                    .frame(width: OrivTarget.macCompact.width, height: OrivTarget.macCompact.height)
                    .modifier(OptionalForegroundStyle(color: usesOpaqueToolbar ? toolbarSecondaryInk : nil))
                    .accessibilityHidden(true).allowsHitTesting(false)
                    .browserGeometryMarker("browserAddressSearchIconGeometry")
            }
        }
    }

    private func addressTrailingControls(isBigField: Bool, mode: OrivMacV3.AppearanceMode) -> some View {
        HStack(spacing: OrivSpacing.xs) {
            if addressFocused {
                if inlineCompletionActive {
                    let chipShape = RoundedRectangle(cornerRadius: OrivMacV3.Radius.tabHint, style: .continuous)
                    Text("Tab")
                        .font(OrivMacV3.Typography.shortcutHintBold)
                        .foregroundStyle(OrivMacV3.Address.tabHintInk(mode, increasedContrast: increasedContrast))
                        .padding(.horizontal, OrivMacV3.ToolbarLayout.addressTabHintPaddingHorizontal)
                        .padding(.vertical, OrivMacV3.ToolbarLayout.addressTabHintPaddingVertical)
                        .background(OrivMacV3.Address.tabHintFill(mode, solid: requiresSolidScrollEdge), in: chipShape)
                        .overlay {
                            chipShape.strokeBorder(
                                OrivMacV3.Address.tabHintBorder(mode, increasedContrast: increasedContrast),
                                lineWidth: increasedContrast ? OrivOutline.enhanced : OrivOutline.hairline
                            )
                        }
                        .fixedSize()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .browserGeometryMarker("browserAddressTabHintGeometry")
                }
                AddressClearButton(ui: ui, ink: OrivMacV3.Address.clearIconInk(mode, increasedContrast: increasedContrast)) {
                    ui.address = ""
                    inlineCompletionActive = false
                    controller.focusAddress()
                } whenEmpty: {
                    if isBigField { startPageEngineChip(mode: mode) }
                }
            } else if isBigField {
                startPageEngineChip(mode: mode)
            } else if let tab, tab.url != nil {
                if !tab.usesDefaultZoom {
                    Button { tab.resetToDefaultZoom() } label: {
                        Text("\(tab.zoomPercent)%").font(OrivType.caption.monospacedDigit())
                            .padding(.horizontal, OrivSpacing.xs)
                            .frame(minWidth: OrivTarget.macCompact.width, minHeight: OrivTarget.macCompact.height)
                    }
                    .toolbarTarget()
                    .modifier(OptionalForegroundStyle(color: usesOpaqueToolbar ? toolbarSecondaryInk : nil))
                    .accessibilityLabel("Reset Page Zoom")
                    .accessibilityValue("\(tab.zoomPercent) percent")
                    .accessibilityIdentifier("resetZoomButton")
                    .help("Reset Page Zoom")
                    .browserGeometryMarker("browserZoomGeometry")
                }
                if tab.translator != nil || tab.foreignLanguage != nil { translateButton(tab) }
                Button { tab.isLoading ? tab.stop() : tab.reload() } label: {
                    Image(systemName: tab.isLoading ? "xmark" : "arrow.clockwise").font(OrivIcon.toolbarFont)
                        .frame(width: OrivTarget.macCompact.width, height: OrivTarget.macCompact.height)
                }
                .toolbarTarget()
                .modifier(OptionalForegroundStyle(color: usesOpaqueToolbar ? toolbarSecondaryInk : nil))
                .accessibilityLabel(tab.isLoading ? OrivStrings.stop : OrivStrings.reload)
                .accessibilityIdentifier("reloadButton")
                .help(tab.isLoading ? "\(OrivStrings.stop) (⌘.)" : "\(OrivStrings.reload) (⌘R)")
                .browserGeometryMarker("browserReloadGeometry")
            } else {
                Spacer(minLength: .zero).frame(width: OrivTarget.macCompact.width).accessibilityHidden(true)
            }
        }
    }

    /// Offers to translate a page in another language, then opens and closes the translation's controls.
    private func translateButton(_ tab: BrowserTab) -> some View {
        let label = tab.translator != nil ? "Translation controls"
            : "Translate from \(tab.foreignLanguage.map(PageTranslator.name) ?? "another language")"
        return Button {
            if let translator = tab.translator { translator.showsBar.toggle() } else { tab.translatePage() }
        } label: {
            Image(systemName: "translate").font(OrivIcon.toolbarFont)
                .frame(width: OrivTarget.macCompact.width, height: OrivTarget.macCompact.height)
        }
        .toolbarTarget(active: tab.translator != nil)
        .modifier(OptionalForegroundStyle(color: usesOpaqueToolbar ? toolbarSecondaryInk : nil))
        .accessibilityLabel(label)
        .accessibilityIdentifier("translateButton")
        .help(tab.translator != nil ? "Translation Controls" : label)
        .browserGeometryMarker("browserTranslateGeometry")
    }

    private func startPageEngineChip(mode: OrivMacV3.AppearanceMode) -> some View {
        HStack(spacing: OrivMacV3.StartLayout.engineChipGap) {
            Image(systemName: "magnifyingglass")
                .font(OrivMacV3.Typography.detail)
            Text(session.settings.searchEngine.rawValue)
                .font(OrivMacV3.Typography.detail)
        }
        .foregroundStyle(OrivMacV3.Ink.secondary(mode, increasedContrast: increasedContrast))
        .padding(.horizontal, OrivMacV3.StartLayout.engineChipPaddingHorizontal)
        .frame(height: OrivMacV3.StartLayout.engineChipHeight)
        .background(OrivMacV3.StartPage.engineChipFill(mode, solid: usesOpaqueToolbar), in: OrivMacV3.Radius.capsule)
        .fixedSize()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .browserGeometryMarker("startPageEngineChipGeometry")
    }

    private var addressSuggestionsScrim: some View {
        OrivMacV3.Suggestions.scrim(effectiveAddressMode, increasedContrast: increasedContrast)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay { AddressScrimHitArea { dismissAddressEditing() } }
            .accessibilityHidden(true)
            .browserGeometryMarker("browserAddressScrimGeometry", when: !increasedContrast)
    }

    private func dismissAddressEditing() {
        addressFocused = false
        inlineCompletionActive = false
        windowContext.window?.makeFirstResponder(nil)
        syncAddress()
    }

    // Site privacy, share, and browser actions share one trailing glass capsule.
    private var trailingControls: some View {
        @Bindable var ui = self.ui
        return HStack(spacing: OrivMacV3.ToolbarLayout.groupGap) {
            if reservesToolbarPasswordKey {
                ToolbarButton(label: "AutoFill from Passwords", symbol: "key.fill", identifier: "fillPasswordButton", action: fillPassword)
                    .opacity(canFillPassword ? 1 : 0)
                    .disabled(!canFillPassword)
                    .allowsHitTesting(canFillPassword)
                    .accessibilityHidden(!canFillPassword)
                    .browserGeometryMarker("browserPasswordGeometry")
                if canFillPassword { toolbarGroupDivider }
            }
            if showsToolbarDownloads && showsExpandedToolbarActions {
                ToolbarDownloadsButton(indicator: controller.downloads.indicator) { controller.library = .downloads }
                toolbarGroupDivider
            }
            if let toolbarExtensions {
                ExtensionsButton(extensions: toolbarExtensions) { [weak windowContext] in windowContext?.window }
                toolbarGroupDivider
            }
            ToolbarButton(label: OrivStrings.sitePrivacy, symbol: "shield.lefthalf.filled", active: ui.showProtection, identifier: "sitePrivacyButton") {
                ui.showProtection.toggle()
            }
            .overlay(alignment: .topTrailing) {
                if siteProtectionsActive {
                    Circle()
                        .fill(OrivMacV3.Toolbar.shieldDot(v3Mode))
                        .frame(width: OrivMacV3.ToolbarLayout.shieldDotSize, height: OrivMacV3.ToolbarLayout.shieldDotSize)
                        .background {
                            Circle()
                                .fill(OrivMacV3.Toolbar.shieldDotRing(v3Mode))
                                .padding(-OrivMacV3.Toolbar.shieldDotRingWidth)
                        }
                        .padding(.top, OrivMacV3.ToolbarLayout.shieldDotInset)
                        .padding(.trailing, OrivMacV3.ToolbarLayout.shieldDotInset)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .browserGeometryMarker("browserPrivacyActiveDotGeometry")
                }
            }
            .accessibilityIdentifier("sitePrivacyButton")
            .browserGeometryMarker("browserPrivacyGeometry")
            .background {
                BrowserPopover(isPresented: $ui.showProtection) {
                    AdBlockingPopover(session: session)
                        .environment(\.colorScheme, colorScheme)
                }
            }
            if showsExpandedToolbarActions, let url = tab?.url {
                toolbarGroupDivider
                ShareLink(item: URLCleaner.clean(url)) {
                    Image(systemName: "square.and.arrow.up").font(OrivIcon.toolbarFont)
                        .frame(width: OrivTarget.macToolbar.width, height: OrivTarget.macToolbar.height)
                }
                .buttonStyle(ToolbarButtonStyle()).help("Share Page").accessibilityLabel("Share Page").accessibilityIdentifier("shareButton")
                .browserGeometryMarker("browserShareGeometry")
            }
            toolbarGroupDivider
            if let split = displayedSplit?.split {
                splitMenu(split)
                toolbarGroupDivider
            }
            toolbarMenu
        }
        .padding(OrivMacV3.ToolbarLayout.groupPadding)
        .frame(height: OrivMacV3.ToolbarLayout.groupHeight)
        .modifier(OptionalForegroundStyle(color: usesOpaqueToolbar ? toolbarInk : nil))
        .orivV3Glass(OrivMacV3.Toolbar.groupTint(v3Mode), in: Capsule())
        .orivV3Shadow(OrivMacV3.Toolbar.groupShadow(v3Mode))
        .browserGeometryMarker("browserActionsGroupGeometry")
    }

    /// Split view actions, shown only while a split is on screen.
    private func splitMenu(_ split: TabSplit) -> some View {
        Menu {
            Button("Swap Panes") { controller.swapSplit() }
            Button("Equalize Panes") { controller.equalizeSplit() }
                .disabled(abs(split.fraction - TabSplit.defaultFraction) < 0.01)
            Divider()
            Button("Separate Split View") { controller.separateSplit() }
            Button("Close Left Pane") { controller.closeSplitPane(leading: true) }
            Button("Close Right Pane") { controller.closeSplitPane(leading: false) }
        } label: {
            Image(systemName: "rectangle.split.2x1").font(OrivIcon.toolbarFont)
                .frame(width: MacBrowserLayout.pageMenuTarget.width, height: MacBrowserLayout.pageMenuTarget.height)
        }
        .menuStyle(.button).menuIndicator(.hidden).menuOrder(.fixed)
        .buttonStyle(ToolbarButtonStyle())
        .help("Split View").accessibilityLabel("Split View").accessibilityHint("Shows Split View actions")
        .accessibilityIdentifier("splitViewMenu")
    }

    private var toolbarMenu: some View {
        @Bindable var ui = self.ui
        let fillAction: (() -> Void)? = canFillPassword ? { fillPassword() } : nil
        let menu = MacPageMenu(active: ui.showPasswords) {
            MacPageActions(controller: controller, profiles: profiles,
                findOnPage: { ui.showFind = true; findFocused = true },
                showSitePrivacy: { ui.showProtection = true },
                fillPassword: fillAction, showPasswordsGuide: { showPasswordHelp() },
                requestSiteForget: { ui.siteToForget = $0 })
        } label: {
            Image(systemName: "ellipsis").font(OrivIcon.toolbarFont)
                .frame(width: MacBrowserLayout.pageMenuTarget.width, height: MacBrowserLayout.pageMenuTarget.height)
        }
        return menu
        .help("Browser Actions").accessibilityLabel("Browser Actions")
        .accessibilityIdentifier("browserPageMenu")
        .browserGeometryMarker("browserPageMenuGeometry")
        .background {
            BrowserPopover(isPresented: $ui.showPasswords) {
                PasswordsGuide(compact: true, showsFillHint: canFillPassword && !passwordGuideFallback)
                    .environment(\.colorScheme, colorScheme)
            }
        }
    }

    private var panels: some View {
        @Bindable var ui = self.ui
        return shell.typeBoundary()
        .sheet(item: $controller.library) { section in
            LibraryView(controller: controller, profiles: profiles, section: section)
        }
        .sheet(isPresented: Binding(get: { profiles?.showManager == true }, set: { profiles?.showManager = $0 }), onDismiss: { profiles?.finishProfileSheet() }) {
            if let profiles { ProfilesSheet(profiles: profiles) }
        }
        .alert(OrivStrings.couldNot("change the profile"), isPresented: Binding(get: { profiles?.error != nil }, set: { if !$0 { profiles?.error = nil } })) {
            Button("OK") { profiles?.error = nil }
        } message: { Text(profiles?.error ?? "") }
        .sheet(item: $controller.readerCapture) { capture in ReaderTextView(capture: capture) }
        .sheet(item: $controller.pageSource) { source in PageSourceView(source: source) }
        .sheet(isPresented: $controller.showWebsiteData) { WebsiteDataView(manager: session.websiteData) }
        .sheet(isPresented: $controller.showClearBrowsingData) { ClearBrowsingDataView(session: session) }
        .alert(controller.browserError?.title ?? "", isPresented: Binding(
            get: { controller.browserError != nil }, set: { if !$0 { controller.browserError = nil } }
        ), presenting: controller.browserError) { _ in
            Button("OK") { controller.browserError = nil }
        } message: { Text($0.message) }
        .forgetSiteAlert($ui.siteToForget, session: session) {
            controller.browserError = BrowserActionError(title: OrivStrings.couldNot("forget site"), message: $0)
        }
    }

    private var routedContent: some View {
        panels
    }

    private var page: some View {
        @Bindable var ui = self.ui
        let topInset = webpageFullscreen ? 0 : MacBrowserLayout.headerHeight
        return VStack(spacing: 0) {
                VStack(spacing: .zero) {
                    if let tab, let link = tab.privateLink, let profiles {
                        ExternalPrivateBar(sourceName: link.sourceName, profiles: profiles.available,
                            selection: Binding(get: { tab.privateLink?.destination ?? link.destination }, set: { tab.privateLink?.destination = $0 }),
                            canMove: ExternalLinkRouting.movableURL(tab.url) != nil,
                            move: { profiles.perform { try profiles.movePrivateTab(tab, from: controller, to: link.destination) } },
                            dismiss: { tab.privateLink = nil })
                            .transition(.opacity)
                    }
                    if showsCrashNotice, let profiles { CrashNotice(reports: profiles.crashReports) }
                    if showsBookmarkUndo { BookmarkUndoBanner(session: session) }
                    if let notice = profiles?.continuity.notice { ContinuityNotice(text: notice) }
                    if let notice = controller.browserNotice {
                        OrivBanner(message: notice, tone: .success, dismiss: { controller.browserNotice = nil }) {
                            if controller.noticeOffersImportUndo, session.canUndoBookmarkImport {
                                Button(OrivStrings.undo) { controller.undoBookmarkImport() }.orivButton(.link)
                            }
                        }
                        .browserGeometryMarker("browserNoticeBanner")
                    }
                    if let notice = session.persistenceNotice {
                        OrivBanner(notice, tone: .warning, symbol: "externaldrive.badge.exclamationmark",
                                   dismiss: session.canPersist ? { session.dismissNotice() } : nil)
                    }
                }
                .padding(.top, hasPageTopBars ? topInset : .zero)
                .animation(OrivMacV3.Motion.popover(reduceMotion: reduceMotion), value: showsExternalPrivateBar)
                ZStack(alignment: .top) {
                    if let tab {
                        if let displayed = displayedSplit {
                            splitPanes(displayed.split, focused: tab, partner: displayed.partner, topInset: topInset)
                        } else {
                            pane(tab, focused: true, topInset: topInset)
                        }
                    }
                    linkPreview(topInset: hasPageTopBars ? 0 : topInset)
                }
                .orivNotice($controller.pageNotice, over: noticePage)
                .animation(OrivMacV3.Motion.standard(reduceMotion: reduceMotion), value: session.visiblePreview?.id)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isStartPage ? OrivMacV3.Card.fillStartPage : OrivMacV3.Card.fill(v3Mode), ignoresSafeAreaEdges: [])
    }

    private var findBar: some View {
        @Bindable var ui = self.ui
        return FindBar(page: session.frontTab, text: $ui.findText, caseSensitive: $ui.findCaseSensitive, isShown: ui.showFind,
                       focused: $findFocused, mode: v3Mode, search: { searchPage(backwards: $0) }, close: closeFindBar)
    }

    private func searchPage(backwards: Bool = false) {
        session.frontTab?.find(ui.findText, backwards: backwards, caseSensitive: ui.findCaseSensitive)
    }

    /// Closes the bar and removes its highlights. Keys go back to the page when they were in
    /// the bar, as in other browsers; focus elsewhere, such as the address bar, stays put.
    private func closeFindBar() {
        let refocusPage = findFocused
        ui.showFind = false
        findFocused = false
        session.frontTab?.clearFind()
        guard refocusPage, let page = session.frontTab?.webViewIfLoaded, let window = page.window else { return }
        window.makeFirstResponder(page)
    }

    /// Escape the page didn't use closes what floats over it, the top one first, so it works after
    /// clicking into the page.
    private func pageEscape() -> Bool {
        guard let page = session.frontTab else { return false }
        guard page.itemPicker == nil, ui.showFind else { return page.closePageBar() }
        closeFindBar()
        return true
    }

    /// The page a link was opened over keeps its place underneath; the preview covers both panes of a split.
    @ViewBuilder private func linkPreview(topInset: CGFloat) -> some View {
        if let preview = session.visiblePreview {
            LinkPreviewPanel(tab: preview, controller: controller, mode: preview.isPrivate ? .private : v3Mode,
                             increasedContrast: increasedContrast, topInset: topInset,
                             canSplit: displayedSplit == nil && splitFits,
                             onEscape: {
                                 if !pageEscape() { controller.requestClosePreview() }
                                 return true
                             }) {
                if ui.showFind { findBar.padding(OrivSpacing.small) }
            }
            .environment(\.colorScheme, preview.isPrivate || v3Mode.isDark ? .dark : colorScheme)
            .id(preview.id)
        }
    }

    /// The find bar belongs to the page it searched. Once a preview is gone, keys go back to the page
    /// it was over, unless they are already somewhere else.
    private func previewChanged() {
        if ui.showFind { ui.showFind = false; tab?.clearFind() }
        guard session.visiblePreview == nil, let window = windowContext.window,
              window.firstResponder == nil || window.firstResponder === window || window.firstResponder is WKWebView,
              let page = tab?.webViewIfLoaded, page.window === window else { return }
        window.makeFirstResponder(page)
    }

    /// Moving between the two panes of a split takes the keyboard along when it was in the page
    /// left behind, so typing never goes to the pane the toolbar no longer acts on.
    private func moveKeysToFocusedPane(from previous: UUID?) {
        guard let previous, let window = windowContext.window, let tab,
              session.split(containing: tab.id)?.contains(previous) == true,
              let left = session.tabs.first(where: { $0.id == previous })?.webViewIfLoaded,
              let responder = window.firstResponder as? NSView,
              responder === left || responder.isDescendant(of: left) else { return }
        if let page = tab.webViewIfLoaded, page.window === window { window.makeFirstResponder(page) }
        else { window.makeFirstResponder(nil) }
    }

    /// One tab's page with its error states. The find bar sits over the focused pane.
    private func pane(_ tab: BrowserTab, focused: Bool, inSplit: Bool = false, topInset: CGFloat) -> some View {
        ZStack(alignment: .top) {
            tabContent(tab, focused: focused, inSplit: inSplit)
            if tab.httpWarningURL != nil {
                HTTPFallbackView(tab: tab)
                    .padding(.top, hasPageTopBars ? 0 : topInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.canvas)
            }
            if let error = tab.errorMessage {
                PageErrorState(message: error, host: tab.url?.host, retry: tab.reload)
                    .padding(.top, hasPageTopBars ? 0 : topInset)
            }
        }
        .overlay {
            if tab.agent != nil, !webpageFullscreen {
                if inSplit {
                    AgentTabEdge(tab: tab, server: .shared, radius: OrivMacV3.Radius.pageCard, increasedContrast: increasedContrast)
                }
                AgentTabFrame(tab: tab, server: .shared, mode: v3Mode)
            }
        }
        // The find bar floats over the page, so opening and closing it never
        // resizes the web view or moves the page under the reader.
        .overlay {
            if tab.url != nil, !webpageFullscreen {
                LinkAddressView(tab: tab, mode: tab.isPrivate ? .private : v3Mode, increasedContrast: increasedContrast)
            }
        }
        .overlay(alignment: .topTrailing) {
            VStack(alignment: .trailing, spacing: .zero) {
            if let picker = tab.itemPicker {
                PageItemPickerBar(tab: tab, picker: picker, mode: tab.isPrivate ? .private : v3Mode)
                    .padding(.top, (hasPageTopBars ? 0 : topInset) + OrivSpacing.small)
                    .padding(.horizontal, OrivSpacing.medium)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
            } else if focused && ui.showFind && session.visiblePreview == nil {
                findBar
                    .padding(.top, (hasPageTopBars ? 0 : topInset) + OrivSpacing.small)
                    .padding(.horizontal, OrivSpacing.medium)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
            } else if let translator = tab.translator, translator.showsBar {
                PageTranslationBar(tab: tab, translator: translator, mode: tab.isPrivate ? .private : v3Mode)
                    .padding(.top, (hasPageTopBars ? 0 : topInset) + OrivSpacing.small)
                    .padding(.horizontal, OrivSpacing.medium)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
            }
            if let summary = tab.summary {
                // Under whichever bar is open.
                let isFirst = tab.itemPicker == nil && !(focused && ui.showFind && session.visiblePreview == nil) && tab.translator?.showsBar != true
                PageSummaryCard(tab: tab, summary: summary, mode: tab.isPrivate ? .private : v3Mode)
                    .padding(.top, (isFirst && !hasPageTopBars ? topInset : 0) + OrivSpacing.small)
                    .padding(.horizontal, OrivSpacing.medium)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
            }
            }
        }
        .animation(OrivMacV3.Motion.standard(reduceMotion: reduceMotion), value: ui.showFind)
        .animation(OrivMacV3.Motion.standard(reduceMotion: reduceMotion), value: tab.itemPicker == nil)
        .animation(OrivMacV3.Motion.standard(reduceMotion: reduceMotion), value: tab.translator?.showsBar)
        .animation(OrivMacV3.Motion.standard(reduceMotion: reduceMotion), value: tab.summary == nil)
    }

    /// Two panes in the page card. Widths change in one update, never interpolated, so each
    /// page reflows once. Panes are keyed by tab, so swapping sides moves each page with its
    /// host instead of re-hosting both.
    private func splitPanes(_ split: TabSplit, focused: BrowserTab, partner: BrowserTab, topInset: CGFloat) -> some View {
        let barTop = hasPageTopBars ? 0 : topInset
        let ordered = split.leading == focused.id ? [focused, partner] : [partner, focused]
        return GeometryReader { proxy in
            let width = proxy.size.width
            let fraction = OrivMacV3.SplitView.fraction(split.fraction, width: width) ?? split.fraction
            let leadingWidth = (width * fraction).rounded()
            HStack(spacing: .zero) {
                ForEach(Array(ordered.enumerated()), id: \.element.id) { index, paneTab in
                    splitPane(paneTab, focused: paneTab === focused, leading: index == 0, topInset: topInset)
                        .frame(width: index == 0 ? leadingWidth : max(0, width - leadingWidth))
                }
            }
            .overlay(alignment: .topLeading) {
                SplitDivider(fraction: fraction, width: width, topInset: barTop, increasedContrast: increasedContrast) { value in
                    var instant = Transaction(); instant.animation = nil
                    let clamped = OrivMacV3.SplitView.fraction(value, width: width) ?? value
                    withTransaction(instant) { session.setSplitFraction(clamped, containing: focused.id) }
                }
                .offset(x: leadingWidth - OrivMacV3.SplitView.dividerHitWidth / 2)
            }
            // The panes keep left and right in every language; each pane's content follows the window.
            .environment(\.layoutDirection, .leftToRight)
            .transaction(value: leadingWidth) { $0.animation = nil }
        }
    }

    private func splitPane(_ tab: BrowserTab, focused: Bool, leading: Bool, topInset: CGFloat) -> some View {
        let isStart = !(tab.url != nil || tab.hasLoaded)
        return pane(tab, focused: focused, inSplit: true, topInset: topInset)
            .environment(\.layoutDirection, layoutDirection)
            // Nothing drawn for one pane, such as the find bar, can reach into the other.
            .clipped()
            .background {
                // A web page reports its own clicks; a start page needs a watcher.
                SplitPaneClickFocus(isActive: isStart && !focused && !splitOverlayShown,
                                    topInset: hasPageTopBars ? 0 : topInset) {
                    session.selectTab(tab.id)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(leading ? "Left" : "Right") pane, \(tab.displayTitle)")
            .accessibilityValue(focused ? "Focused" : "")
    }

    /// A short bar on the card's top edge over the pane the toolbar acts on. It's drawn above the
    /// toolbar band so a scrolled page's edge fade never dims it, and fades between panes.
    @ViewBuilder private var splitFocusBars: some View {
        if let displayed = displayedSplit, let tab, !webpageFullscreen {
            GeometryReader { proxy in
                let width = proxy.size.width
                let split = displayed.split
                let fraction = OrivMacV3.SplitView.fraction(split.fraction, width: width) ?? split.fraction
                let leadingWidth = (width * fraction).rounded()
                let outer = OrivMacV3.SplitView.focusBarOuterInset, inner = OrivMacV3.SplitView.focusBarInnerInset
                ForEach([true, false], id: \.self) { leading in
                    let paneID = leading ? split.leading : split.trailing
                    let paneTab = paneID == tab.id ? tab : displayed.partner
                    let paneWidth = leading ? leadingWidth : width - leadingWidth
                    Capsule()
                        .fill(OrivMacV3.SplitView.focusBar(paneTab.isPrivate ? .private : v3Mode, increasedContrast: increasedContrast))
                        .frame(width: max(0, paneWidth - outer - inner),
                               height: OrivMacV3.SplitView.focusBarHeight(increasedContrast: increasedContrast))
                        .offset(x: leading ? outer : leadingWidth + inner)
                        .opacity(paneID == tab.id ? 1 : 0)
                }
            }
            .environment(\.layoutDirection, .leftToRight)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .animation(OrivMacV3.Motion.quick(reduceMotion: reduceMotion), value: tab.id)
            .browserGeometryMarker("splitFocusBarGeometry")
        }
    }

    /// Dragging a tab from the sidebar over the page opens it in the half it's dropped on.
    @ViewBuilder private var splitDropLayer: some View {
        if controller.sidebar.dragging, tab != nil, !webpageFullscreen, session.isProfileActive {
            let boundary = displayedSplit?.split.fraction ?? TabSplit.defaultFraction
            let topInset = hasPageTopBars ? 0 : MacBrowserLayout.headerHeight
            let outcome = splitDrop.flatMap(splitDropOutcome)
            ZStack {
                if let outcome {
                    SplitDropPreview(outcome: outcome, boundary: boundary, topInset: topInset,
                                     mode: splitDropMode(outcome),
                                     solid: usesReducedBackdrop, increasedContrast: increasedContrast)
                        .transition(reduceMotion ? .opacity
                                    : .opacity.combined(with: .scale(scale: OrivMacV3.SplitView.dropPreviewHiddenScale)))
                }
                SplitDropZone(owner: controller.sidebarDragID, topInset: topInset, boundary: boundary,
                              allows: { if case .open = splitDropOutcome($0) { true } else { false } },
                              hover: { splitDrop = $0 },
                              drop: { [weak controller] in controller?.scheduleSplitDrop($0) })
            }
            .animation(OrivMacV3.Motion.splitDropAppear(reduceMotion: reduceMotion), value: outcome == nil)
            .animation(OrivMacV3.Motion.splitDropSwitch(reduceMotion: reduceMotion), value: outcome)
            .browserGeometryMarker("splitDropGeometry")
        }
    }

    /// A private tab's drop shows in private colours; a refused drop matches the page under it.
    private func splitDropMode(_ outcome: SplitDropOutcome) -> OrivMacV3.AppearanceMode {
        guard case .open = outcome, let drop = splitDrop,
              session.tabs.first(where: { $0.id == drop.tab })?.isPrivate == true else { return v3Mode }
        return .private
    }

    /// Whether the page is wide enough for two panes.
    private var splitFits: Bool {
        OrivMacV3.SplitView.fraction(TabSplit.defaultFraction,
                                     width: pageCardWidth) != nil
    }

    /// What dropping a sidebar tab on one half would do, or nil when it would change nothing.
    private func splitDropOutcome(_ drop: SplitDropHover) -> SplitDropOutcome? {
        guard let dragged = session.tabs.first(where: { $0.id == drop.tab }) else { return nil }
        let shown = session.visibleSplit.map { drop.leading ? $0.trailing : $0.leading } ?? session.selectedTabID
        guard let kept = session.splitDropPartner(for: drop.tab, leading: drop.leading) else {
            guard let shown, shown != drop.tab, let other = session.tabs.first(where: { $0.id == shown }),
                  other.isPrivate != dragged.isPrivate else { return nil }
            return .blocked("Can’t split private and regular tabs")
        }
        guard splitFits else {
            return .blocked("Widen window for Split View")
        }
        if kept == drop.tab { return .open(leading: drop.leading, label: "Swap Panes") }
        if displayedSplit != nil { return .open(leading: drop.leading, label: drop.leading ? "Replace Left Pane" : "Replace Right Pane") }
        return .open(leading: drop.leading, label: "Open in Split View")
    }

    /// Panels that float across both panes: a click on them belongs to the focused tab.
    private var splitOverlayShown: Bool {
        showsAddressSuggestions || controller.commandBarPresented || controller.tabSwitcher.isPresented
            || controller.sidebar.peeking || controller.tabSearchPanel
    }

    /// A click into the unfocused split pane moves the toolbar there before the page sees it.
    private func focusOnClick(_ tab: BrowserTab, focused: Bool, inSplit: Bool) -> (() -> Void)? {
        guard inSplit, !focused else { return nil }
        return { [weak session, weak tab] in if let tab { session?.selectTab(tab.id) } }
    }

    @ViewBuilder private func tabContent(_ tab: BrowserTab, focused: Bool = true, inSplit: Bool = false) -> some View {
        let webHeaderInset = (webpageFullscreen || hasPageTopBars) ? 0 : MacBrowserLayout.headerHeight
        let chrome: PageChrome? = focused ? pageChrome : nil
        let escape: (() -> Bool)? = focused ? { pageEscape() } : nil
        if tab.isResettingSiteData {
            Color.clear
        } else if tab.url != nil || tab.hasLoaded {
            WebPageView(tab: tab, chrome: chrome, contentUnderChrome: contentUnderChrome, headerInset: webHeaderInset, profileTransition: profiles?.sidebarSwitch.isPresenting(controller.profile?.id) == true, profileEpoch: controller.sidebarDragID, fullscreenChanged: { controller.sidebar.fullscreen($0) }, onEscape: escape, onPageClick: focusOnClick(tab, focused: focused, inSplit: inSplit), isCovered: session.visiblePreview != nil)
                .scrollEdgeEffectStyle(.soft, for: .top)
                .overlay(alignment: .topTrailing) {
                    if let prompt = OrivPasswords.shared.prompt(for: tab.id) {
                        PasswordSavePromptView(prompt: prompt, passwords: .shared)
                            .padding(.top, webHeaderInset + OrivSpacing.small)
                            .padding(.trailing, OrivSpacing.small)
                            .transition(.opacity)
                    }
                }
        }
        else if inSplit {
            // Opening a site from a pane's start page opens it in that pane, however it was chosen.
            StartPage(session: session, isPrivate: tab.isPrivate, profile: profiles?.active ?? controller.profile, hasTopBars: hasPageTopBars,
                      reservesAddressSlot: false, willOpen: { session.selectTab(tab.id) }, notice: $controller.pageNotice, openLibrary: { controller.library = $0 })
                .background {
                    // A private start page draws light text on its own backdrop, even in a light window.
                    if tab.isPrivate && !isPrivateWindow {
                        OrivMacV3.Backdrop.BackdropView(mode: .private, startPage: true, reduced: usesReducedBackdrop)
                    }
                }
        }
        else {
            StartPage(session: session, isPrivate: tab.isPrivate, profile: profiles?.active ?? controller.profile, hasTopBars: hasPageTopBars, notice: $controller.pageNotice, openLibrary: { controller.library = $0 }, onAddressSlotChange: { rect in
                guard startAddressSlot != rect else { return }
                var instant = Transaction()
                instant.animation = nil
                withTransaction(instant) { startAddressSlot = rect }
            }, addressSlotSpace: Self.pageCardSpace)
                .overlay {
                    HomeProfileFade(epoch: controller.sidebarDragID,
                                    color: OrivMacV3.Card.fillStartPageSolid(startPageMode),
                                    startsOnMount: profiles?.sidebarSwitch.isPresenting(controller.profile?.id) == true,
                                    reduceMotion: reduceMotion)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                // Fade in with the capsule; leave at once so no half-faded start page lingers
                // over a web page that is still drawing.
                .transition(.asymmetric(insertion: .opacity.animation(OrivMacV3.Motion.addressSwitchFade(reduceMotion: reduceMotion)),
                                        removal: .identity))
        }
    }

    private var addressSuggestions: some View {
        AddressSuggestionsPanel(controller: controller, choose: chooseSuggestion) {
            controller.navigate(ui.address)
            if controller.addressProblem == nil { addressFocused = false; NSApp.keyWindow?.makeFirstResponder(nil) }
        }
    }
    private func chooseSuggestion(_ match: BrowserSuggestion) {
        addressFocused = false
        NSApp.keyWindow?.makeFirstResponder(nil)
        if let id = match.tabID { session.selectTab(id) } else { controller.navigate(match.url.absoluteString) }
        syncAddress()
    }
    private func syncAddress() { ui.setAddress(of: tab) }


}

// The views below read the address and its suggestions, so typing runs them and not the whole window.

/// Finds suggestions for what is typed, and clears the message about an address once it is corrected.
private struct AddressSuggestionUpdates: View {
    let controller: BrowserController
    let isEditing: Bool

    var body: some View {
        let ui = controller.profileUI, session = controller.session
        Color.clear
            .frame(width: .zero, height: .zero)
            .accessibilityHidden(true)
            .task(id: controller.scoped("\(ui.address)-\(isEditing)-\(session.selectedTabID?.uuidString ?? "")-\(session.forgottenSiteRevision)")) {
                await ui.addressMatches.update(isEditing ? ui.address : "", session: session,
                                               isPrivate: session.selectedTab?.isPrivate == true)
            }
            .onChange(of: ui.address) { _, _ in
                if controller.addressProblem != nil { controller.addressProblem = nil }
            }
    }
}

private struct AddressEditor: View {
    let controller: BrowserController
    @Binding var isEditing: Bool
    let placeholder: String
    let placeholderFont: Font
    let placeholderInk: Color
    let compactAddress: String?
    let compactWidth: CGFloat?
    let height: CGFloat
    let foreground: Color?
    let isBigField: Bool
    let choose: (BrowserSuggestion) -> Void
    let cancel: () -> Void
    let onInlineCompletionChange: (Bool) -> Void

    var body: some View {
        @Bindable var ui = controller.profileUI
        let matches = ui.addressMatches
        AddressField(text: $ui.address, isEditing: $isEditing,
                     placeholder: placeholder, displayText: isBigField ? nil : compactAddress,
                     foreground: foreground, isBigField: isBigField, showsNativePlaceholder: false,
                     focusRequest: controller.activeAddressFocusRequest,
                     profileEpoch: controller.sidebarDragID,
                     focusStillValid: { controller.session.isProfileActive && controller.activeAddressFocusRequest > 0 }, submit: {
            if matches.query == ui.address, let index = matches.selected, matches.rows.indices.contains(index) {
                choose(matches.rows[index])
                return true
            }
            controller.navigate(ui.address)
            return controller.addressProblem == nil
        }, cancel: cancel, completion: matches.completion,
                     hasSelectedSuggestion: matches.selected != nil && matches.query == ui.address,
                     moveSelection: { matches.move($0) },
                     onInlineCompletionChange: onInlineCompletionChange)
            .frame(idealWidth: isBigField ? nil : compactWidth, maxWidth: isBigField ? .infinity : (compactWidth ?? .infinity))
            .frame(height: height)
            .overlay(alignment: .leading) {
                if ui.address.isEmpty && (isEditing || isBigField || compactAddress == nil) {
                    Text(placeholder).font(placeholderFont).foregroundStyle(placeholderInk)
                        .lineLimit(1).truncationMode(.tail)
                        .browserGeometryMarker("browserAddressPlaceholderGeometry")
                        .padding(.leading, OrivSpacing.xxs)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }
}

private struct AddressClearButton<Empty: View>: View {
    let ui: BrowserProfileUI
    let ink: Color
    let clear: () -> Void
    @ViewBuilder let whenEmpty: () -> Empty

    var body: some View {
        if ui.address.isEmpty {
            whenEmpty()
        } else {
            Button(action: clear) {
                Image(systemName: "xmark.circle.fill").font(OrivIcon.toolbarFont)
                    .foregroundStyle(ink)
                    .frame(width: OrivTarget.macCompact.width, height: OrivTarget.macCompact.height)
            }
            .toolbarTarget()
            .accessibilityLabel("Clear address")
            .help("Clear Address")
            .browserGeometryMarker("browserAddressClearGeometry")
        }
    }
}

private struct AddressSuggestionsPanel: View {
    let controller: BrowserController
    let choose: (BrowserSuggestion) -> Void
    let submit: () -> Void

    var body: some View {
        let ui = controller.profileUI, session = controller.session
        AddressSuggestionList(suggestions: ui.addressMatches.rows, selectedIndex: ui.addressMatches.selected, address: ui.address,
                              engine: session.settings.searchEngine, isPrivate: session.selectedTab?.isPrivate == true,
                              choose: choose, submit: submit)
    }
}

private struct MacAddressBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = nextValue() ?? value }
}

private struct OptionalForegroundStyle: ViewModifier {
    let color: Color?

    @ViewBuilder func body(content: Content) -> some View {
        if let color { content.foregroundStyle(color) }
        else { content }
    }
}

/// Keeps the compact host optically centered in the capsule even when leading
/// ("Not secure", Private pill) and trailing (zoom, reload) controls differ in
/// width, while clamping cleanly on narrow windows and filling during editing.
private struct AddressBarLayout: Layout {
    let centered: Bool
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? OrivMacV3.ToolbarLayout.addressRestHeight
        return CGSize(width: proposal.width ?? OrivMacV3.ToolbarLayout.addressRestWidth, height: proposal.height ?? height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let leadingSize = subviews[0].sizeThatFits(.unspecified)
        let trailingSize = subviews[2].sizeThatFits(.unspecified)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(width: leadingSize.width, height: bounds.height))
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing,
                          proposal: ProposedViewSize(width: trailingSize.width, height: bounds.height))
        let minFieldX = bounds.minX + leadingSize.width + spacing
        let maxFieldRight = bounds.maxX - trailingSize.width - spacing
        let available = max(0, maxFieldRight - minFieldX)
        if centered {
            let fieldSize = subviews[1].sizeThatFits(ProposedViewSize(width: available, height: bounds.height))
            let width = min(fieldSize.width, available)
            let idealX = bounds.midX - width / 2
            let clampedX = min(max(idealX, minFieldX), max(minFieldX, maxFieldRight - width))
            subviews[1].place(at: CGPoint(x: clampedX, y: bounds.midY), anchor: .leading,
                              proposal: ProposedViewSize(width: width, height: fieldSize.height))
        } else {
            let fieldSize = subviews[1].sizeThatFits(ProposedViewSize(width: available, height: bounds.height))
            subviews[1].place(at: CGPoint(x: minFieldX, y: bounds.midY), anchor: .leading,
                              proposal: ProposedViewSize(width: available, height: fieldSize.height))
        }
    }
}

/// Integrated 2 pt loading progress line tucked along the inside bottom edge of
/// the address capsule. It reads the tab's progress itself, so a step redraws only the line.
private struct AddressProgressBar: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    let tab: BrowserTab?
    let mode: OrivMacV3.AppearanceMode
    let solid: Bool
    let reduceMotion: Bool

    var body: some View {
        let isLoading = tab?.isLoading == true
        let progress = tab?.progress ?? 0
        ProgressLine(page: tab?.id, loading: isLoading, progress: progress,
                     stops: solid ? [.init(color: theme.accent, location: 0), .init(color: theme.accent, location: 1)]
                         : OrivMacV3.Address.progressStops(mode),
                     glow: solid || contrast == .increased ? nil : OrivMacV3.Address.progressGlow(mode).primary,
                     reduceMotion: reduceMotion)
            .browserGeometryMarker("browserAddressProgressGeometry", when: isLoading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading page")
            .accessibilityValue("\(Int(max(0, min(1, progress)) * 100)) percent")
            .accessibilityHidden(!isLoading)
            .allowsHitTesting(false)
    }
}

/// The address field's floating Liquid Glass suggestion popover.
struct AddressSuggestionList: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.v3AppearanceMode) private var inheritedMode
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.chromeContrastOverride) private var captureContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.chromeReduceTransparencyOverride) private var captureReduceTransparency
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var hoveredID: URL?

    let suggestions: [BrowserSuggestion]
    let selectedIndex: Int?
    let address: String
    let engine: SearchEngine
    let isPrivate: Bool
    let choose: (BrowserSuggestion) -> Void
    let submit: () -> Void

    private var mode: OrivMacV3.AppearanceMode {
        if inheritedMode == .private { return .private }
        return OrivMacV3.AppearanceMode.resolve(theme: theme, colorScheme: colorScheme, isPrivateWindow: false)
    }

    private var contrast: ColorSchemeContrast { captureContrast ?? systemContrast }
    private var increasedContrast: Bool { contrast == .increased }
    private var usesSolid: Bool {
        OrivMacV3.usesOpaqueSurface(theme: theme, reduceTransparency: reduceTransparency,
                                    captureReduceTransparency: captureReduceTransparency, contrast: contrast)
    }

    private var displayedRows: [(index: Int?, match: BrowserSuggestion)] {
        var rows: [(Int?, BrowserSuggestion)] = suggestions.enumerated().map { ($0.offset, $0.element) }
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, !suggestions.contains(where: { $0.source == .search }) {
            rows.append((nil, BrowserSuggestion(title: "Search for ‘\(trimmed)’", url: engine.searchURL(trimmed), source: .search)))
        }
        return rows
    }

    var body: some View {
        let rows = displayedRows
        let popoverShape = RoundedRectangle(cornerRadius: OrivMacV3.Radius.sidebar, style: .continuous)
        return VStack(alignment: .leading, spacing: .zero) {
            ForEach(Array(rows.enumerated()), id: \.element.match.id) { position, item in
                let match = item.match
                let isSelected = item.index != nil && selectedIndex == item.index
                let isHovered = hoveredID == match.id
                let startsGroup = position == 0 || rows[position - 1].match.source != match.source

                if position > 0 && startsGroup {
                    Rectangle()
                        .fill(OrivMacV3.Suggestions.divider(mode, increasedContrast: increasedContrast))
                        .frame(height: increasedContrast ? OrivOutline.enhanced : OrivOutline.hairline)
                        .padding(.horizontal, OrivMacV3.ToolbarLayout.suggestionRowPaddingHorizontal)
                        .padding(.vertical, OrivMacV3.ToolbarLayout.suggestionDividerPaddingVertical)
                        .accessibilityHidden(true)
                }

                if startsGroup && match.source != .search {
                    Text(match.source.rawValue)
                        .font(OrivMacV3.Typography.sectionLabel)
                        .tracking(OrivMacV3.Typography.labelTracking)
                        .foregroundStyle(OrivMacV3.Suggestions.headerInk(mode, increasedContrast: increasedContrast))
                        .padding(.top, OrivMacV3.ToolbarLayout.suggestionGroupPaddingTop)
                        .padding(.bottom, OrivMacV3.ToolbarLayout.suggestionGroupPaddingBottom)
                        .padding(.horizontal, OrivMacV3.ToolbarLayout.suggestionRowPaddingHorizontal)
                        .accessibilityAddTraits(.isHeader)
                }

                Button { choose(match) } label: {
                    rowContent(for: match, selected: isSelected, hovered: isHovered)
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hoveredID = match.id }
                    else if hoveredID == match.id { hoveredID = nil }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                .modifier(SuggestionAddressAccessibility(url: match.source == .search ? nil : match.url))
            }
        }
        .padding(OrivMacV3.ToolbarLayout.suggestionsPadding)
        .orivV3Glass(OrivMacV3.Popover.glassFill(mode), in: popoverShape)
        .orivV3Shadow(OrivMacV3.Popover.elevation(mode))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Address suggestions")
    }

    @ViewBuilder
    private func rowContent(for match: BrowserSuggestion, selected: Bool, hovered: Bool) -> some View {
        let isSearch = match.source == .search
        let rowRadius = isSearch ? OrivMacV3.Radius.sidebarSearch : OrivMacV3.Radius.row
        let targetHeight = isSearch ? OrivMacV3.ToolbarLayout.suggestionSearchRowHeight : OrivMacV3.ToolbarLayout.suggestionRowHeight
        Group {
            if isSearch {
                searchRowBody(match, selected: selected)
            } else {
                matchRowBody(match, selected: selected)
            }
        }
        .padding(.horizontal, OrivMacV3.ToolbarLayout.suggestionRowPaddingHorizontal)
        .frame(minHeight: targetHeight, maxHeight: typeSize.isAccessibilitySize ? nil : targetHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SuggestionRowBackground(mode: mode, selected: selected, hovered: hovered, solid: usesSolid,
                                          increasedContrast: increasedContrast, radius: rowRadius))
    }

    private func matchRowBody(_ match: BrowserSuggestion, selected: Bool) -> some View {
        let title = match.title.isEmpty ? (URLDisplay.site(match.url) ?? "Page") : match.title
        let titleInk = selected ? OrivMacV3.Suggestions.selectedTitleInk(mode) : OrivMacV3.Ink.primary(mode)
        let urlInk = selected ? OrivMacV3.Suggestions.selectedURLInk(mode) : OrivMacV3.Ink.secondary(mode, increasedContrast: increasedContrast)
        return HStack(spacing: OrivMacV3.ToolbarLayout.suggestionRowGap) {
            SiteIdentity(url: match.url, size: OrivMacV3.ToolbarLayout.suggestionIconSize, isPrivate: isPrivate, isSelected: selected)
            VStack(alignment: .leading, spacing: OrivMacV3.ToolbarLayout.suggestionTextGap) {
                suggestionText(title, query: address)
                    .font(OrivMacV3.Typography.sidebarRow)
                    .foregroundStyle(titleInk)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                suggestionText(displayAddress(for: match.url), query: address)
                    .font(OrivMacV3.Typography.suggestionURL)
                    .foregroundStyle(urlInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: OrivMacV3.ToolbarLayout.suggestionChipGap) {
                if match.tabID != nil {
                    alreadyOpenPill
                }
                if selected {
                    returnKeyChip
                }
            }
        }
    }

    private func searchRowBody(_ match: BrowserSuggestion, selected: Bool) -> some View {
        let titleInk = selected ? OrivMacV3.Suggestions.selectedTitleInk(mode) : OrivMacV3.Ink.primary(mode)
        let engineInk = selected ? OrivMacV3.Suggestions.selectedURLInk(mode) : OrivMacV3.Suggestions.enginePillInk(mode, increasedContrast: increasedContrast)
        return HStack(spacing: OrivMacV3.ToolbarLayout.suggestionRowGap) {
            SuggestionSymbolTile(symbol: "magnifyingglass", mode: mode, selected: selected, increasedContrast: increasedContrast)

            suggestionText(match.title, query: address)
                .font(OrivMacV3.Typography.sidebarRow)
                .foregroundStyle(titleInk)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: OrivMacV3.ToolbarLayout.suggestionChipGap) {
                Text(engine.rawValue)
                    .font(OrivMacV3.Typography.suggestionEnginePill)
                    .foregroundStyle(engineInk)
                    .padding(.horizontal, OrivMacV3.ToolbarLayout.suggestionEnginePillPaddingHorizontal)
                    .padding(.vertical, OrivMacV3.ToolbarLayout.suggestionEnginePillPaddingVertical)
                    .background(OrivMacV3.Suggestions.enginePillFill(mode, selected: selected, solid: usesSolid), in: Capsule())
                    .fixedSize()
                if selected {
                    returnKeyChip
                }
            }
        }
    }

    private var alreadyOpenPill: some View {
        SuggestionAlreadyOpenPill(mode: mode, solid: usesSolid, increasedContrast: increasedContrast)
    }

    private var returnKeyChip: some View {
        SuggestionReturnKeyChip(mode: mode, solid: usesSolid, increasedContrast: increasedContrast)
    }

    private func displayAddress(for url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.user = nil
        components?.password = nil
        let value = components?.string ?? url.absoluteString
        return value.replacingOccurrences(of: "^https?://", with: "", options: .regularExpression)
    }
}

private struct SuggestionAddressAccessibility: ViewModifier {
    let url: URL?
    @ViewBuilder func body(content: Content) -> some View {
        if let url { content.accessibilityCustomContent(Text("Address"), Text(verbatim: url.absoluteString)) }
        else { content }
    }
}

/// Hosts an anchored popover in its own key window, preserving the browser's
/// first responder across both mouse and accessibility activation.
private struct BrowserPopover<Content: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    @ViewBuilder let content: () -> Content

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ anchor: Anchor, context: Context) {
        anchor.isPresented = $isPresented
        anchor.reduceMotion = context.environment.browserReduceMotion
        let root = AnyView(content().environment(\.self, context.environment))
        anchor.update(root)
    }

    static func dismantleNSView(_ anchor: Anchor, coordinator: ()) { anchor.close() }

    final class Anchor: NSView, NSPopoverDelegate {
        var isPresented: Binding<Bool> = .constant(false)
        var reduceMotion = false {
            didSet { popover?.animates = !BackgroundUIMode.isEnabled && !reduceMotion }
        }
        private var root: AnyView?
        private var host: NSHostingController<AnyView>?
        private var popover: NSPopover?
        private weak var returnWindow: NSWindow?
        private weak var returnResponder: NSResponder?
        private var keyMonitor: Any?
        private var pendingPresentation = false
        private var finishingDismissal = false
        private var restoreResponderOnClose = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func update(_ content: AnyView) {
            guard !finishingDismissal else { return }
            guard isPresented.wrappedValue else { close(restoreResponder: true); return }
            if let host {
                host.rootView = content
            } else {
                root = content
                presentWhenReady()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { close() }
            else { presentWhenReady() }
        }

        override func layout() {
            super.layout()
            presentWhenReady()
        }

        private func presentWhenReady() {
            guard root != nil, window != nil, !bounds.isEmpty, !pendingPresentation else { return }
            pendingPresentation = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                pendingPresentation = false
                guard isPresented.wrappedValue, popover == nil, let window,
                      let root, !bounds.isEmpty else { return }
                self.root = nil
                let responder = window.firstResponder
                let editor = responder as? NSTextView
                returnWindow = window
                // The shared field editor can end editing when its window
                // resigns key. The field can start editing again on return.
                returnResponder = editor?.isFieldEditor == true ? (editor?.delegate as? NSResponder ?? responder) : responder
                let host = NSHostingController(rootView: root)
                host.sizingOptions.insert(.preferredContentSize)
                let popover = NSPopover()
                popover.behavior = .transient
                popover.appearance = window.effectiveAppearance
                popover.animates = !BackgroundUIMode.isEnabled && !reduceMotion
                popover.contentViewController = host
                popover.delegate = self
                self.host = host
                self.popover = popover
                popover.show(relativeTo: bounds, of: self, preferredEdge: .minY)
                focusPopover()
            }
        }

        func popoverDidShow(_ notification: Notification) { focusPopover() }

        private func focusPopover() {
            guard let view = host?.view, let window = view.window else { return }
            if !window.isKeyWindow { window.makeKey() }
            if window.firstResponder == nil || window.firstResponder === window {
                window.makeFirstResponder(view)
            }
            guard keyMonitor == nil else { return }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
                let handled = MainActor.assumeIsolated {
                    guard let self, let window, event.window === window, window.attachedSheet == nil else { return false }
                    if event.keyCode == 53 {
                        self.close(restoreResponder: true)
                        return true
                    }
                    let modifiers = event.modifierFlags.intersection([.shift, .command, .option, .control])
                    guard event.keyCode == 48, modifiers.isSubset(of: .shift) else { return false }
                    if modifiers.contains(.shift) { window.selectPreviousKeyView(nil) }
                    else { window.selectNextKeyView(nil) }
                    return true
                }
                return handled ? nil : event
            }
            BackgroundUIMode.checkFrontmost()
        }

        func popoverDidClose(_ notification: Notification) {
            finishingDismissal = true
            let closedWindow = host?.view.window
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
            popover = nil
            host = nil
            let window = returnWindow
            let responder = restoreResponderOnClose ? returnResponder : nil
            restoreResponderOnClose = false
            returnWindow = nil
            returnResponder = nil
            let presentation = isPresented
            // Let AppKit finish its own window and field-editor handoff before
            // restoring the invoking responder or updating SwiftUI's binding.
            DispatchQueue.main.async { [weak self, weak window, weak responder, weak closedWindow] in
                if presentation.wrappedValue { presentation.wrappedValue = false }
                self?.finishingDismissal = false
                guard let window, window.isVisible,
                      NSApp.keyWindow == nil || NSApp.keyWindow === window || NSApp.keyWindow === closedWindow else { return }
                if !window.isKeyWindow { window.makeKey() }
                if let responder { window.makeFirstResponder(responder) }
            }
        }

        func close(restoreResponder: Bool = false) {
            root = nil
            guard let popover else { return }
            restoreResponderOnClose = restoreResponder
            popover.close()
        }
    }
}

extension View {
    /// Ends the view's Swift type here. Every modifier otherwise wraps the type of everything
    /// before it, and at launch Swift has to resolve each of those types by name, one by one.
    /// Only for parts that always exist: the hidden type never changes, so state is kept.
    func typeBoundary() -> AnyView { AnyView(self) }
}
