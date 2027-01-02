import SwiftUI
import BrowserCore
import BrowserEngine
import WebKit

struct MobileBrowserView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.browserTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var controller: MobileController
    let profiles: MobileProfiles
    @State private var address = ""
    @State private var editingAddress = false
    @State private var addressMatches = AddressSuggestions()
    @State private var nativeFinding = false
    @State private var keyboardOverlap:CGFloat = 0
    @State private var consumedFocusRequest = 0
    @State private var gestures = MobileChromeGestureState()
    private var pageChrome: PageChrome { controller.chrome(for: tab) }
    @State private var minimized = false
    @State private var barHeight: CGFloat = 64
    @State private var pageSystemScheme: ColorScheme = .light
    @State private var transitionGeneration = 0
    @State private var gridOrigin: MobileGridRestingState?
    @State private var restoringGridState = false
    @State private var gridPrepared = false
    @State private var swipeHandoff:UUID?
    @State private var fallbackDestinationID:UUID?
    @State private var fallbackPreparation:UUID?
    @State private var fallbackReady = false
    @State private var fallbackPaintRevision:Int?
    @State private var keyboardUp = false
    private var passwordAssistant: MobilePasswordAssistant { controller.passwordAssistant }
    /// Oriv Passwords' strip takes the address bar's place while a login field is focused.
    private var showsPasswordStrip: Bool {
        !editingAddress && !nativeFinding && controller.sheet == nil && passwordAssistant.isShowing(in: tab)
    }
    /// The save prompt waits while the keyboard is up, for example on a verification code page.
    private var savePrompt: OrivPasswords.SavePrompt? {
        guard let tab, !editingAddress, !nativeFinding, !keyboardUp, controller.sheet == nil,
              gestures.gridProgress == 0, !gestures.gridClosing else { return nil }
        return OrivPasswords.shared.prompt(for: tab.id)
    }
    private var swipe:MobileTabSwipe { controller.tabSwipe }
    private var liveTabs:[BrowserTab] {
        controller.session.tabs.filter {
            ($0.id == controller.session.selectedTabID || $0.id == swipe.destinationID || $0.id == fallbackDestinationID) &&
                $0.isInstantiated && $0.url != nil && $0.errorMessage == nil && $0.httpWarningURL == nil
        }
    }
    private var solidChrome: Bool { reduceTransparency || contrast == .increased }
    private var extendsTopColor: Bool { tab?.isPrivate == true || solidChrome || !pageChrome.showsContentUnderChrome }
    private var displayDomain: String { tab?.url.flatMap(URLDisplay.site) ?? OrivStrings.search }
    private var bottomForeground: Color { .primary }
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    var reduceMotionOverride:Bool? = nil
    private var reduceMotion:Bool { reduceMotionOverride ?? systemReduceMotion }
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var bookmarksAdded = 0
    private var tab: BrowserTab? { controller.session.selectedTab }
    private var showsExternalPrivateBar: Bool { tab?.privateLink != nil }
    private var profileName: String { profiles.profiles.first { $0.id == controller.profileID }?.name ?? BrowserProfile.personal.name }

    private var presentation: MobileTabPresentation { controller.tabPresentation }
    private var bottomOcclusion:CGFloat { max(windowInsets.bottom,keyboardOverlap) }
    private var hasLivePage: Bool { tab?.url != nil && tab?.errorMessage == nil && tab?.httpWarningURL == nil }
    private var homeColor: ChromeColor {
        let systemScheme = tab?.url == nil ? colorScheme : pageSystemScheme
        return PageChrome.resolveCanvas(theme.canvas, scheme: controller.appearance.colorScheme ?? systemScheme)
    }
    /// Oriv's own appearance for its start and error pages. A Dark profile stays dark on a light iPhone.
    private var ownScheme: ColorScheme { controller.appearance.colorScheme ?? colorScheme }
    private var statusScheme:ColorScheme? {
        if tab?.url == nil { return controller.appearance.colorScheme }
        let dark = controller.topChrome.isDark
        // Seed the first hosting pass from known paint, before the native fill
        // attaches. Avoid an artificial dark-to-light trait change at mounting.
        if !controller.topChrome.hasRendered {
            return editingAddress ? controller.appearance.colorScheme : (topColor(for: tab).whiteForeground ? .dark : .light)
        }
        return dark ? .dark : .light
    }

    private var windowInsets: UIEdgeInsets {
        if let tab, tab.isInstantiated, let window = tab.webView.window { return window.safeAreaInsets }
        return (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.safeAreaInsets ?? .zero
    }
    private var barContentVersion:[AnyHashable]? {
        // Geometry and WebKit progress must not rebuild the bar's separate
        // SwiftUI graph. Native history/address providers read current state
        // when opened; document revisions refresh the remaining menu content.
        guard !editingAddress else { return nil }
        return [AnyHashable(tab?.id),AnyHashable(tab?.url),AnyHashable(tab?.isPrivate),
            AnyHashable(tab?.documentRevision),AnyHashable(tab?.title),AnyHashable(tab?.isPinned),AnyHashable(tab?.httpWarningURL),
            AnyHashable(tab?.isLoading),AnyHashable(tab?.isSecure),AnyHashable(tab?.errorMessage),
            AnyHashable(tab?.canGoBack),AnyHashable(tab?.canGoForward),AnyHashable(tab?.pageZoom),
            AnyHashable(controller.session.tabs.count),AnyHashable(controller.session.tabsInSelectedMode.count),
            AnyHashable(controller.session.isBookmarked(tab?.url)),AnyHashable(controller.session.canReopenTab),
            AnyHashable(controller.activeDownloads),AnyHashable(tab?.isCapturingCamera),AnyHashable(tab?.isCapturingMicrophone),
            AnyHashable(profiles.continuity.state.enabled),AnyHashable(profiles.continuity.canSendPage),AnyHashable(profiles.continuity.otherDevices.map(\.name)),AnyHashable(minimized),
            AnyHashable(pageChrome.isDark),AnyHashable(pageSystemScheme == .dark),AnyHashable(solidChrome),
            AnyHashable(reduceMotion),AnyHashable(String(describing:typeSize)),AnyHashable(controller.appearance.rawValue),
            AnyHashable(showsExternalPrivateBar),AnyHashable(tab?.privateLink?.destination),
            AnyHashable(profiles.profiles.map(\.id)),AnyHashable(profiles.profiles.map(\.name)),
            AnyHashable(profiles.profiles.map { $0.displayIcon.rawValue }),
            AnyHashable(profiles.profiles.map { $0.archivedAt != nil }),AnyHashable(showsPasswordStrip),AnyHashable(tab?.itemPicker != nil),
            AnyHashable(tab?.foreignLanguage),AnyHashable(tab?.translator?.showsBar),AnyHashable(String(describing:tab?.translator?.state)),AnyHashable(tab?.translator?.isPartial),
            AnyHashable(tab?.summary.map(ObjectIdentifier.init)),AnyHashable(String(describing:tab?.summary?.state)),AnyHashable(tab?.summary?.progress.read),AnyHashable(tab?.summary?.points.count)]
    }
    var body: some View {
        GeometryReader { geometry in
            let full = CGRect(origin:.zero,size:geometry.size)
            let id = presentation.activeID
            let isLive = !reduceMotion && id != nil && id == tab?.id && presentation.pendingNewTab == nil && tab?.url != nil && tab?.isInstantiated == true && tab?.isRestoringWebView != true
            let global = id.flatMap { presentation.cardFrames[$0] } ?? (presentation.pendingNewTab != nil
                ? CGRect(x:24,y:geometry.size.height-78,width:44,height:44)
                : CGRect(x:16,y:geometry.safeAreaInsets.top+60,width:(geometry.size.width-48)/2,height:geometry.size.height*0.35))
            let origin = geometry.frame(in:.global).origin
            let card = global.offsetBy(dx:-origin.x,dy:-origin.y)
            ZStack {
                theme.canvas.ignoresSafeArea()
                ForEach(liveTabs) { surface in
                    livePage(surface, top:geometry.safeAreaInsets.top, bottom:geometry.safeAreaInsets.bottom,
                             card:card, progress:isLive && surface.id == tab?.id ? gestures.gridProgress : 0)
                        .onChange(of:surface.documentRevision) { _,_ in
                            if surface.id == fallbackDestinationID {
                                fallbackPreparation = UUID(); fallbackReady = false; fallbackPaintRevision = nil
                            }
                        }
                        .opacity(editingAddress ? 0 : (reduceMotion ? 1-gestures.gridProgress : (isLive || gestures.gridProgress == 0 ? 1 : 0)))
                        .offset(x:reduceMotion ? 0 : gestures.translation)
                        .allowsHitTesting(surface.id == tab?.id && !swipe.isActive && !editingAddress && gestures.gridProgress == 0 && controller.sheet == nil)
                        .zIndex(isLive && presentation.liveReady ? 2 : (swipe.isActive && surface.id == swipe.sourceID ? 1 : 0))
                }
                if swipe.isActive {
                    MobileSwipeBacking(swipe:swipe,background:UIColor(controller.chrome(for:controller.session.tabs.first { $0.id == swipe.destinationID }).color))
                        .allowsHitTesting(false).accessibilityHidden(true).zIndex(3)
                }
                browser
                    .opacity(hasLivePage ? 1-gestures.gridProgress : (reduceMotion || id == nil ? 1 : 0))
                    .offset(x:reduceMotion ? 0 : geometry.size.width*presentation.insertionProgress)
                    .opacity(reduceMotion ? 1-presentation.insertionProgress : 1)
                    .allowsHitTesting(gestures.source != nil || (controller.sheet != .tabs && !gestures.gridClosing))
                    .accessibilityHidden(gestures.gridProgress > 0 || controller.sheet == .tabs)
                    .zIndex(hasLivePage ? 4 : 0)
                if gridPrepared || gestures.gridProgress > 0 || controller.sheet == .tabs || id != nil {
                    MobileTabsView(controller:controller,profiles:profiles,dismissGrid:closeGrid,onPull:pullGrid,onPinch:pinchGrid,presented:controller.sheet == .tabs && !gestures.gridClosing,visible:controller.sheet == .tabs || gestures.gridProgress > 0 || gestures.gridClosing || id != nil,reduceMotionOverride:reduceMotionOverride)
                        .browserAppearance(controller.appearance,followsPage:true)
                        .environment(\.colorScheme,gestures.gridProgress > 0 || controller.sheet == .tabs ? (controller.appearance.colorScheme ?? pageSystemScheme) : (pageChrome.isDark ? .dark : .light))
                        .opacity(gestures.gridProgress)
                        .allowsHitTesting(controller.sheet == .tabs && !gestures.gridClosing)
                        .accessibilityHidden(controller.sheet != .tabs || gestures.gridClosing)
                }
                if !reduceMotion, let id, !isLive {
                    MobilePageMorph(image:presentation.images[id],full:full,card:card,progress:gestures.gridProgress,reduceMotion:false,background:theme.canvas)
                        .allowsHitTesting(false).accessibilityHidden(true).zIndex(3)
                }
                if isLive && gestures.gridProgress == 1 {
                    // The real page remains in its card until its one final
                    // thumbnail is ready. Keep the grid's close affordance visible.
                    GridCloseGlyph()
                        .position(x: card.maxX - OrivTarget.touch.width / 2, y: card.minY + OrivTarget.touch.height / 2)
                        .allowsHitTesting(false).accessibilityHidden(true).zIndex(4)
                }
            }
            .onChange(of:geometry.size) { old, new in if old != new { cancelTransition() } }
        }.ignoresSafeArea()
            .background { MobileGridProgressView(morph:controller.gridMorph).frame(width:1,height:1).allowsHitTesting(false).accessibilityHidden(true) }
            .background {
                if profiles.isDownloading, liveTabs.isEmpty, scenePhase != .background {
                    MobileDownloadKeeper().frame(width: 1, height: 1).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .onChange(of: homeColor, initial: true) { _, color in
                controller.setHomeColor(color)
            }
            // With no page open this is the iPhone's own appearance, which the first page starts from.
            .onChange(of: colorScheme, initial: true) { _, scheme in if tab?.url == nil { pageSystemScheme = scheme } }
            .preferredColorScheme(statusScheme)
    }
    private var browserSurface: some View {
        GeometryReader { geometry in
            ZStack {
                pageChrome.color.opacity(hasLivePage && !editingAddress ? 0 : 1).ignoresSafeArea().allowsHitTesting(false)
                    .animation(reduceMotion || !pageChrome.animatesColor ? nil : OrivMotion.standard, value: pageChrome.color)
                if editingAddress {
                    theme.canvas.ignoresSafeArea().environment(\.colorScheme, ownScheme)
                    // Sites to go to until something is typed. The start page stays in place under the field.
                    if tab?.isPrivate != true || tab?.url == nil, address.isEmpty || address == tab?.url?.absoluteString {
                        startPage(top: max(geometry.safeAreaInsets.top, windowInsets.top),
                                  bottom: max(geometry.safeAreaInsets.bottom, windowInsets.bottom, keyboardOverlap) + barHeight)
                            .scrollDismissesKeyboard(.never)
                            .ignoresSafeArea()
                            .environment(\.colorScheme, ownScheme)
                    }
                } else {
                    page(top: max(geometry.safeAreaInsets.top, windowInsets.top), bottom: max(geometry.safeAreaInsets.bottom, windowInsets.bottom) + (nativeFinding ? 0 : barHeight))
                        .environment(\.colorScheme, ownScheme)
                        .opacity(reduceMotion ? 1-min(abs(gestures.translation)/max(geometry.size.width,1),1) : 1)
                        .overlay { swipePreview(width: geometry.size.width) }
                        .offset(x: reduceMotion ? 0 : gestures.translation)
                        .ignoresSafeArea(.container, edges: [.top, .bottom])
                        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                        .scrollEdgeEffectHidden(reduceTransparency, for: [.top, .bottom])
                        .overlay(alignment: .top) {
                            VStack(spacing: 0) { notices }.padding(.leading,windowInsets.left).padding(.trailing,windowInsets.right)
                        }
                }
            }
            .overlay(alignment:.top) {
                topBar(width:geometry.size.width)
                    .frame(height:max(geometry.safeAreaInsets.top,windowInsets.top))
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    private var keyboardBar: some View {
        MobileKeyboardBar(content:{ AnyView(barContent) },
            suggestions: editingAddress ? (addressMatches.query == address && !addressMatches.rows.isEmpty ? AnyView(suggestions) : nil)
                : aboveBar,
            contentVersion:barContentVersion,handoff:swipeHandoff,reduceMotion:reduceMotion,
            hidden:nativeFinding || (controller.sheet == .tabs && presentation.activeID == nil && gestures.gridProgress == 1),
            interactive:!gestures.finishingSwipe && (gestures.source != nil || (controller.sheet == nil && !gestures.gridClosing && gestures.gridProgress == 0)),
            accessibilityHidden:gestures.gridProgress > 0 || controller.sheet == .tabs || gestures.gridClosing) { height,occlusion in
                controller.viewportLayout.update(barHeight:height,keyboardOverlap:occlusion,
                    resting:!editingAddress && !minimized && occlusion <= windowInsets.bottom+1)
                if !hasLivePage || editingAddress { barHeight = height; keyboardOverlap = occlusion }
            }
    }

    /// The save prompt and short notices float over the page, so neither moves it.
    private var aboveBar: AnyView? {
        let prompt = savePrompt, showsNotice = controller.sheet == nil && controller.hasFloatingNotice
        guard prompt != nil || showsNotice else { return nil }
        return AnyView(VStack(spacing: .zero) {
            if showsNotice { MobileFloatingNotices(controller: controller) }
            if let prompt { MobilePasswordSavePrompt(prompt: prompt, passwords: .shared).padding(.bottom, OrivSpacing.small) }
        })
    }

    private var browserLifecycle: some View {
        browserSurface.overlay { keyboardBar }
            .toolbar(.hidden, for: .navigationBar)
            .onDisappear { cancelTransition(); presentation.discard() }
            .task(id:tab?.isLoading) {
                guard tab?.isLoading != true else { return }
                try? await Task.sleep(for:.milliseconds(250))
                if !Task.isCancelled { gridPrepared = true }
            }
            .onAppear { controller.session.activateSelectedTab() }
            .task(id: controller.addressFocusRequest) {
                await Task.yield()
                consumeFocusRequest()
            }
            .onChange(of:controller.session.tabs.map(\.id)) { old, ids in
                // The presentation model can clear activeID before this
                // callback runs. The moving image still owns its identity.
                let removedDuringTransition = gridOrigin != nil && old.contains { !ids.contains($0) }
                let removedSnapshot = controller.gridMorph.tabID.map { !ids.contains($0) } ?? false
                if removedDuringTransition || removedSnapshot { cancelTransition() }
            }
            .onChange(of: tab?.id) { _, _ in
                if gestures.source != nil { cancelTransition() }
                editingAddress = false; nativeFinding = false
                if swipeHandoff != tab?.id { minimized = false }
                swipeHandoff = nil
                controller.trimBackgroundTabs()
                if presentation.inserting && gestures.gridProgress == 0 {
                    presentation.insertionProgress = 1
                    withAnimation(reduceMotion ? OrivMotion.fade : .spring(response:0.4,dampingFraction:0.9),completionCriteria:.removed) {
                        presentation.insertionProgress = 0
                    } completion: { presentation.inserting = false; consumeFocusRequest() }
                }
            }
            .onChange(of:tab?.isLoading) { _, loading in
                if loading == false, let tab { presentation.refreshAfterScrolling(tab) }
            }
    }

    private var browserInteractions: some View {
        browserLifecycle
            .onChange(of:scenePhase) { _, phase in if phase != .active { cancelTransition() } }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.willResignActiveNotification)) { _ in cancelTransition() }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in cancelTransition() }
            .onChange(of:swipe.isActive) { wasActive, active in
                if wasActive && !active && gestures.source != nil { cancelTransition() }
            }
            .environment(\.siteIcons, controller.session.siteIcons)
            .task(id: "\(address)-\(editingAddress)-\(tab?.id.uuidString ?? "")-\(controller.session.forgottenSiteRevision)") {
                await addressMatches.update(editingAddress ? address : "", session: controller.session, isPrivate: tab?.isPrivate == true)
            }
            .onReceive(NotificationCenter.default.publisher(for:UIResponder.keyboardWillChangeFrameNotification)) { _ in
                if gestures.source != nil || presentation.activeID != nil || gestures.gridClosing { cancelTransition() }
            }
            .onReceive(NotificationCenter.default.publisher(for:UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
            .onReceive(NotificationCenter.default.publisher(for:UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
            .onChange(of: passwordAssistant.picker?.id) { _, _ in
                guard let picker = passwordAssistant.picker else { return }
                // Its page can have closed, or belong to another profile's screen.
                guard controller.session.isProfileActive, controller.isOpen(picker.tabID) else { return }
                // An editor lost with an earlier screen may not have said so.
                passwordAssistant.isEditing = false
                controller.sheet = .passwords; controller.sheetTab = picker.tabID
            }
    }

    private var browser: some View {
        browserInteractions
            .onChange(of: controller.sheet, initial: true, sheetChanged)
            .sheet(item: Binding(get: { controller.sheet == .tabs ? nil : controller.sheet }, set: { controller.sheet = $0 }), onDismiss: consumeFocusRequest) { sheet in
                Group {
                    switch sheet {
                    case .tabs: EmptyView()
                    case .library: MobileLibraryView(controller: controller, profiles: profiles)
                    case .bookmarks, .history: NavigationStack { MobileSavedPages(controller: controller, history: sheet == .history) }
                    case .downloads: NavigationStack { MobileDownloadsView(downloads: controller.downloads) }
                    case .profiles: NavigationStack { MobileProfileChooser(controller: controller, profiles: profiles) }
                    case .sync: NavigationStack { ContinuitySettingsView(continuity: profiles.continuity).modifier(MobileSheetDone()) }
                    case .images: NavigationStack { MobilePageImages(list: controller.pageImages, isOpen: controller.isOpen) }
                    case .settings: NavigationStack { MobileSettingsView(controller: controller, profiles: profiles) }
                    case .site: if let tab = controller.sheetPage { NavigationStack { MobileSiteSettings(session: controller.session, tab: tab) } }
                    case .share: if let url = controller.sharedAddress { MobilePageShare(url: url) }
                    case .source: NavigationStack { MobilePageSource(source: controller.pageSource, isOpen: controller.isOpen) }
                    case .passwords:
                        NavigationStack {
                            MobilePasswordsView(passwords: passwordAssistant.passwords, picker: passwordAssistant.picker, fill: { entry in
                                guard let picker = passwordAssistant.picker else { return false }
                                return await passwordAssistant.fill(entry, from: picker, in: controller.session.tabs)
                            }, page: passwordAssistant.picker?.page, editing: { passwordAssistant.isEditing = $0 }, open: { controller.route($0) })
                        }
                    }
                }.browserAppearance(controller.appearance)
                    .environment(\.siteIcons, controller.session.siteIcons)
                    .environment(\.closeSheet) { controller.sheet = nil }
            }
            .alert(controller.failure?.title ?? "", isPresented: Binding(get: { controller.failure != nil }, set: { if !$0 { controller.failure = nil } }),
                   presenting: controller.failure) { failure in
                if failure.opensSettings, let settings = URL(string: UIApplication.openSettingsURLString) {
                    Button("Cancel", role: .cancel) {}
                    Button("Open Settings") { UIApplication.shared.open(settings) }
                } else {
                    Button("OK") {}
                }
            } message: { Text($0.message) }
            .modifier(OrivNoticeFeedback(notice: controller.sheet == nil ? controller.notice : nil, page: controller.pageOnScreen))
            .modifier(MobileUndoAnnouncement(offer: controller.sheet == nil ? controller.bookmarkUndo : nil))
            // Counted here, so a bookmark that arrives by Sync isn't felt.
            .sensoryFeedback(.impact(weight: .light), trigger: bookmarksAdded)
            .sensoryFeedback(trigger: controller.finishedDownloads) { old, new in new > old ? .success : nil }
    }

    private func sheetChanged(from oldSheet: MobileSheet?, to sheet: MobileSheet?) {
        if sheet != .passwords { passwordAssistant.picker = nil }
        gestures.gridPresented = sheet == .tabs
        if restoringGridState {
            restoringGridState = false; gestures.gridProgress = sheet == .tabs ? 1 : 0
            return
        }
        if oldSheet == sheet, sheet == .tabs { gestures.gridProgress = 1; return }
        if sheet == .tabs {
            transitionGeneration += 1; gestures.gridClosing = false
            if gridOrigin == nil { gridOrigin = .page }
            let progress = gestures.gridProgress
            gestures.cancel(); gestures.gridProgress = progress
            if let tab, tab.isInstantiated { tab.webView.findInteraction?.dismissFindNavigator(); tab.webView.endEditing(true) }
            presentation.begin(tab)
            animateGrid(to:1) { gridOrigin = nil; presentation.settleInGrid(tab) }
        }
        else if sheet != nil { cancelTransition() }
        else if !gestures.gridClosing && (gestures.gridProgress > 0 || controller.gridMorph.isAnimating || presentation.activeID != nil) { closeGrid() }
        else if !gestures.gridClosing { consumeFocusRequest() }
    }

    private func consumeFocusRequest() {
        guard controller.sheet == nil, !gestures.gridClosing, gestures.gridProgress == 0, !presentation.inserting,
              controller.addressFocusRequest > consumedFocusRequest else { return }
        consumedFocusRequest = controller.addressFocusRequest
        if tab?.url == nil { beginAddressEditing() }
    }

    @ViewBuilder private var barContent: some View {
        if editingAddress { addressEditor }
        else if let tab, let picker = tab.itemPicker {
            PageItemPickerBar(tab: tab, picker: picker)
                .environment(\.colorScheme, controller.appearance.colorScheme ?? pageSystemScheme)
        }
        else if showsPasswordStrip {
            MobilePasswordStrip(assistant: passwordAssistant)
                .environment(\.colorScheme, controller.appearance.colorScheme ?? pageSystemScheme)
        }
        else { bottomChrome.animation(reduceMotion ? nil : OrivMotion.standard, value: pageChrome.isDark) }
    }

    private var bottomChrome: some View {
        VStack(spacing: OrivSpacing.small) {
            if let tab, let translator = tab.translator, translator.showsBar { PageTranslationBar(tab: tab, translator: translator) }
            if let tab, let summary = tab.summary { PageSummaryCard(tab: tab, summary: summary) }
            if let tab, let link = tab.privateLink {
                ExternalPrivateBar(sourceName: link.sourceName, profiles: profiles.profiles.filter { $0.archivedAt == nil },
                    selection: Binding(get: { tab.privateLink?.destination ?? link.destination }, set: { tab.privateLink?.destination = $0 }),
                    canMove: ExternalLinkRouting.movableURL(tab.url) != nil,
                    move: {
                        if let profile = profiles.profiles.first(where: { $0.id == link.destination }) { controller.move(tab, to: profile) }
                    }, dismiss: { tab.privateLink = nil })
            }
            if minimized && !typeSize.isAccessibilitySize {
                ZStack {
                    HStack(spacing: OrivSpacing.xs) {
                        if tab?.isPrivate == true { Image(systemName: "eyeglasses").foregroundStyle(theme.controlPrivate) }
                        if let tab, ConnectionCue(tab).showsInCapsule { ConnectionCueSymbol(cue: ConnectionCue(tab)) }
                        Text(displayDomain).lineLimit(1)
                    }.font(OrivType.caption.weight(.medium)).foregroundStyle(bottomForeground)
                        .padding(.horizontal, OrivSpacing.large).frame(minHeight: OrivSpacing.xxl).modifier(OrivMaterial.control())
                        .allowsHitTesting(false).accessibilityHidden(true)
                    MobileAddressMenuSource(controller: controller, profiles: profiles, tab: tab, compact: true) { setMinimized(false) }
                }.frame(height: OrivTarget.touch.height).fixedSize(horizontal: true, vertical: false)
                    .background(capsuleGesture)
                    .modifier(MobileCapsuleAccessibility(controller: controller))
            } else {
                GlassEffectContainer(spacing: OrivSpacing.small) {
                    if typeSize.isAccessibilitySize {
                        VStack(spacing: OrivSpacing.small) {
                            addressCapsule
                            HStack { backButton; if tab?.canGoForward == true { forwardButton }; Spacer(); tabsButton }
                        }
                    } else {
                        HStack(spacing: OrivSpacing.small) {
                            backButton
                            if tab?.canGoForward == true { forwardButton }
                            addressCapsule
                            tabsButton
                        }
                    }
                }.padding(.horizontal, typeSize.isAccessibilitySize || tab?.canGoForward == true ? OrivSpacing.medium : OrivSpacing.xl)
            }
        }.padding(.top, OrivSpacing.small).foregroundStyle(bottomForeground)
            .environment(\.colorScheme, controller.appearance.colorScheme ?? pageSystemScheme)
    }

    private var backButton: some View {
        BarButton {
            ZStack {
                BarButtonIcon(symbol: "chevron.left").allowsHitTesting(false)
                MobileHistoryMenuSource(tab: tab, forward: false)
            }
        }
        .disabled(tab?.canGoBack != true).accessibilityLabel("Back")
        .accessibilityAction(named: "Show History") { showHistory(forward: false) }
    }

    private var forwardButton: some View {
        BarButton(width: OrivTarget.touch.width) {
            ZStack {
                BarButtonIcon(symbol: "chevron.right", width: OrivTarget.touch.width).allowsHitTesting(false)
                MobileHistoryMenuSource(tab: tab, forward: true)
            }
        }
        .accessibilityLabel("Forward")
        .accessibilityAction(named: "Show History") { showHistory(forward: true) }
    }
    @ViewBuilder private var tabsMenu: some View {
        Button("New Tab", systemImage: "plus") { controller.newTab() }
        Button("New Private Tab", systemImage: "eyeglasses") { controller.newTab(isPrivate: true) }
        Divider()
        Menu("Switch Profile", systemImage: "person.crop.circle") {
            ForEach(profiles.profiles.filter { $0.archivedAt == nil }) { profile in
                Button { profiles.select(profile) } label: {
                    Label { Text(profile.name) } icon: { profile.displayIcon.image(pointSize: 17) }
                }
            }
        }
        Divider()
        Button(OrivStrings.closeTab, systemImage: "xmark", role: .destructive) { if let tab { controller.close([tab.id]) } }
        Button("Close All Tabs", systemImage: "xmark.square", role: .destructive) { controller.closeAllTabs() }
    }

    private var tabsButton: some View {
        BarButton {
            Menu {
                tabsMenu
            } label: {
                BarButtonIcon(symbol: "square.on.square")
            } primaryAction: { controller.sheet = .tabs }
                .menuOrder(.fixed)
        }
        .accessibilityLabel("Show All Tabs").accessibilityValue(OrivStrings.count(controller.session.tabsInSelectedMode.count, "tab", "tabs"))
        .accessibilityIdentifier("browserTabs")
    }

    private func showHistory(forward: Bool) {
        guard let tab else { return }
        let items = forward ? tab.webView.backForwardList.forwardList : Array(tab.webView.backForwardList.backList.reversed())
        let alert = UIAlertController(title: forward ? "Forward History" : "Back History", message: nil, preferredStyle: .actionSheet)
        for item in items { alert.addAction(UIAlertAction(title: item.title ?? item.url.absoluteString, style: .default) { _ in tab.go(to: item) }) }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let presenter = MobileWebDelegate.presenter {
            alert.popoverPresentationController?.sourceView = presenter.view
            alert.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.maxY - 80, width: 1, height: 1)
            presenter.present(alert, animated: !reduceMotion)
        }
    }
    private func animateGrid(to value: CGFloat, completion: @escaping () -> Void = {}) {
        transitionGeneration += 1
        let request = transitionGeneration
        controller.gridMorph.animate(from:gestures.gridProgress,to:value,reduceMotion:reduceMotion,
            tabID:presentation.activeID,
            update:{ gestures.gridProgress = $0 }) {
            guard request == transitionGeneration else { return }
            completion()
        }
    }

    private func closeGrid() {
        guard !gestures.gridClosing else { return }
        transitionGeneration += 1
        controller.gridMorph.pause()
        gestures.gridClosing = true
        if gridOrigin == nil { gridOrigin = .grid }
        let changesPage = presentation.pendingNewTab != nil ||
            (presentation.pendingSelection != nil && presentation.pendingSelection != tab?.id)
        if changesPage && gestures.gridProgress < 1 {
            // A card tap may interrupt entry. Keep the outgoing live document
            // until it reaches its card; only then install another document
            // behind the opaque grid and run the same progress clock in reverse.
            animateGrid(to:1) { prepareGridDestinationAndClose() }
        } else { prepareGridDestinationAndClose() }
    }
    private func prepareGridDestinationAndClose() {
        guard gestures.gridClosing else { return }
        let selection = presentation.pendingSelection
        let newTab = presentation.pendingNewTab
        // Install the destination behind the opaque grid, before any expansion.
        // The same full-size host then stays attached through the last frame.
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) {
            if let newTab { controller.newTab(isPrivate:newTab,animated:false) }
            else if let selection, selection != controller.session.selectedTabID { controller.session.selectTab(selection) }
            minimized = false; nativeFinding = false
            if newTab != nil { presentation.beginNewTab() }
            else { presentation.begin(tab) }
            if newTab == nil, hasLivePage { presentation.prepareLive() }
            _ = pageChrome
        }
        let request = transitionGeneration
        Task { @MainActor in
            // Give SwiftUI a layout pass at the card endpoint. This is not a
            // timed screenshot handoff: the live layer is the animation surface.
            await Task.yield()
            let deadline = ProcessInfo.processInfo.systemUptime+4
            while tab?.isRestoringWebView == true || !presentation.liveReady {
                guard ProcessInfo.processInfo.systemUptime < deadline else { cancelTransition(); return }
                if tab?.isRestoringWebView != true, !hasLivePage, let token = presentation.livePreparation {
                    // A failed restore uses the normal error page, which has no
                    // WebKit surface to prepare.
                    presentation.didPrepareLive(token)
                }
                try? await Task.sleep(for:.milliseconds(20))
                guard request == transitionGeneration, gestures.gridClosing, scenePhase == .active else { return }
            }
            guard request == transitionGeneration, gestures.gridClosing, scenePhase == .active else { return }
            animateGrid(to:0) {
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) {
                    gestures.gridClosing = false; gestures.gridPresented = false; gridOrigin = nil
                    if controller.sheet == .tabs { controller.sheet = nil }
                    presentation.finish(); presentation.inserting = false
                }
                consumeFocusRequest()
                UIAccessibility.post(notification:.screenChanged,argument:tab?.url != nil ? tab?.webView : nil)
            }
        }
    }
    private func cancelTransition() {
        #if DEBUG
        MobileTransitionMetrics.note("cancel-transition",["hasSource":gestures.source != nil,"finishing":gestures.finishingSwipe])
        #endif
        transitionGeneration += 1
        swipe.cancel(); swipeHandoff = nil
        clearFallbackSwipe()
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) {
            let origin = gridOrigin; gridOrigin = nil
            if controller.sheet == nil || controller.sheet == .tabs {
                if origin == .page, controller.sheet == .tabs { restoringGridState = true; controller.sheet = nil }
                else if origin == .grid, controller.sheet == nil { restoringGridState = true; controller.sheet = .tabs }
            }
            gestures.gridPresented = controller.sheet == .tabs
            controller.gridMorph.cancel(to:gestures.gridPresented ? 1 : 0)
            gestures.cancel(); presentation.finish(); presentation.inserting = false
            presentation.insertionProgress = 0
        }
    }
    private func pullGrid(_ progress: CGFloat, _ ended: Bool) {
        guard scenePhase == .active else { cancelTransition(); return }
        if gridOrigin == nil { gridOrigin = .grid }
        presentation.begin(tab)
        if ended {
            if progress > 0.25 { closeGrid() }
            else { animateGrid(to:1) { gridOrigin = nil; presentation.settleInGrid(tab) } }
        } else {
            transitionGeneration += 1; controller.gridMorph.pause(at:gestures.gridProgress)
            gestures.gridProgress = 1-min(max(progress,0),1)
            controller.gridMorph.track(gestures.gridProgress,tabID:tab?.id)
        }
    }
    private func pinchGrid(_ target: BrowserTab, _ progress: CGFloat, _ ended: Bool) {
        guard scenePhase == .active else { cancelTransition(); return }
        if gridOrigin == nil { gridOrigin = .grid }
        presentation.begin(target)
        if ended {
            if progress > 0.25 { presentation.pendingSelection = target.id; closeGrid() }
            else { animateGrid(to:1) { gridOrigin = nil; presentation.settleInGrid(tab) } }
        } else {
            transitionGeneration += 1; controller.gridMorph.pause(at:gestures.gridProgress)
            gestures.gridProgress = 1-min(max(progress,0),1)
            controller.gridMorph.track(gestures.gridProgress,tabID:target.id)
        }
    }
    private var capsuleGesture: some View {
        MobileCapsulePan(enabled:true,availability:{
            !editingAddress && controller.sheet == nil && !gestures.finishingSwipe && !gestures.gridClosing
        }) { phase, delta, predicted in
            if phase == .cancelled || phase == .failed { cancelTransition(); return }
            if phase == .began { controller.gridMorph.pause() }
            guard !editingAddress, controller.sheet == nil, scenePhase == .active else { return }
            // A short pan may go from a zero-translation begin straight to end.
            // Mount/prepare its horizontal destination before resolving the
            // spring, just as a changed callback would. Keep vertical grid
            // handling and the distance/velocity policy unchanged.
            let finishingHorizontalIntent = phase == .ended && gestures.axis == nil &&
                abs(delta.width) > max(8,abs(delta.height)*1.35)
            if phase == .began || phase == .changed || finishingHorizontalIntent {
                if gestures.axis == .horizontal, swipe.isActive {
                    if (delta.width < 0 ? 1 : -1) == swipe.direction { swipe.move(delta.width); return }
                    swipe.cancel()
                }
                _ = gestures.capsule(finishingHorizontalIntent ? .changed : phase,translation:delta,session:controller.session)
                if gestures.axis == .vertical {
                    if gridOrigin == nil { gridOrigin = .page }
                    transitionGeneration += 1; presentation.begin(tab)
                    controller.gridMorph.track(gestures.gridProgress,tabID:tab?.id)
                }
                else if gestures.translation != 0, case .tab(let id) = controller.session.tabSwipeTarget(gestures.translation < 0 ? 1 : -1),
                        let next = controller.session.tabs.first(where: { $0.id == id }), let source = gestures.source {
                    let delta = gestures.translation
                    next.activate(); _ = controller.chrome(for:next)
                    let liveDestination = next.url != nil && next.errorMessage == nil && next.httpWarningURL == nil
                    if hasLivePage && liveDestination {
                        clearFallbackSwipe()
                        swipe.begin(source:source,destination:next.id,direction:delta < 0 ? 1 : -1,
                                    image:presentation.images[next.id],reduceMotion:reduceMotion)
                        gestures.translation = 0
                        swipe.move(delta)
                    } else if liveDestination, fallbackDestinationID != next.id {
                        fallbackDestinationID = next.id; fallbackPreparation = UUID(); fallbackReady = false; fallbackPaintRevision = nil
                    } else if !liveDestination { clearFallbackSwipe() }
                }
            }
            if phase == .ended, let source = gestures.source {
                if gestures.axis == .horizontal { finishTabSwipe(delta,predicted:predicted,source:source) }
                else {
                    let opens = gestures.gridProgress > 0.3 || (-predicted.height > 200 && -delta.height > 30)
                    let progress = gestures.gridProgress
                    gestures.cancel(); gestures.gridProgress = progress
                    if opens { controller.sheet = .tabs }
                    else { animateGrid(to:0) { gridOrigin = nil; presentation.finish() } }
                }
            }
        }
    }
    private func finishTabSwipe(_ delta: CGSize, predicted: CGSize, source: UUID) {
        let direction = delta.width < 0 ? 1 : -1
        let target = controller.session.tabSwipeTarget(direction)
        let commit = MobileChromeGestureState.commitsSwipe(delta.width,predicted:predicted.width,target:target)
        if swipe.isActive {
            guard case .tab(let destination) = target, destination == swipe.destinationID else { cancelTransition(); return }
            gestures.finishingSwipe = true
            swipe.finish(commit:commit) {
                guard gestures.source == source, controller.session.selectedTabID == source,
                      controller.session.tabSwipeTarget(direction) == .tab(destination) else { cancelTransition(); return }
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) {
                    gestures.cancel()
                    if commit { swipeHandoff = destination; controller.session.commitTabSwipe(direction,from:source) }
                }
            }
            return
        }
        let width = max(1,(UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.bounds.width ?? 402)
        #if DEBUG
        MobileTransitionMetrics.note("horizontal-end",["commit":commit,"delta":delta.width])
        #endif
        // Retain the source and destination until the spring reaches its endpoint.
        withAnimation(reduceMotion ? .easeInOut(duration:0.18) : .spring(response:0.34,dampingFraction:0.9), completionCriteria:.removed) {
            gestures.translation = commit ? (direction > 0 ? -width : width) : 0
        } completion: {
            #if DEBUG
            MobileTransitionMetrics.note("horizontal-completion",["valid":gestures.source == source && controller.session.selectedTabID == source])
            #endif
            Task { @MainActor in
                let deadline = ProcessInfo.processInfo.systemUptime+4
                while commit && fallbackDestinationID != nil && !fallbackIsReady {
                    guard gestures.source == source, controller.session.selectedTabID == source,
                          controller.session.tabSwipeTarget(direction) == target else { cancelTransition(); return }
                    guard ProcessInfo.processInfo.systemUptime < deadline else { cancelTransition(); return }
                    try? await Task.sleep(for:.milliseconds(10))
                }
                guard gestures.source == source, controller.session.selectedTabID == source,
                      !commit || controller.session.tabSwipeTarget(direction) == target else { cancelTransition(); return }
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) {
                    gestures.cancel()
                    if commit {
                        minimized = false
                        controller.session.commitTabSwipe(direction,from:source)
                        swipeHandoff = controller.session.selectedTabID
                    }
                    clearFallbackSwipe()
                    if commit && target == .newTab { controller.addressFocusRequest += 1 }
                }
            }
        }
        // GestureState ending must not cancel the spring above.
        gestures.finishingSwipe = true
    }
    private func clearFallbackSwipe() {
        fallbackDestinationID = nil; fallbackPreparation = nil; fallbackReady = false; fallbackPaintRevision = nil
    }
    private var fallbackIsReady:Bool {
        guard let target = controller.session.tabs.first(where:{ $0.id == fallbackDestinationID }), target.isInstantiated else { return false }
        return fallbackReady && fallbackPaintRevision == target.documentRevision && !target.isRestoringWebView &&
            (!target.isLoading || controller.chrome(for:target).hasPaintedContent)
    }
    @ViewBuilder private func swipePreview(width: CGFloat) -> some View {
        if gestures.translation != 0 {
            let direction = gestures.translation < 0 ? 1 : -1
            let target = controller.session.tabSwipeTarget(direction)
            Group {
                if case .tab(let id) = target, let next = controller.session.tabs.first(where: { $0.id == id }) {
                    if next.url == nil {
                        home.safeAreaPadding(.top,windowInsets.top).safeAreaPadding(.bottom,bottomOcclusion+barHeight)
                            .background(theme.canvas).environment(\.colorScheme,controller.appearance.colorScheme ?? pageSystemScheme)
                    } else { MobileTabThumbnail(tab: next, presentation:presentation) }
                } else if target == .newTab {
                    ZStack { theme.canvas; Label(tab?.isPrivate == true ? "New Private Tab" : "New Tab", systemImage: "plus").foregroundStyle(theme.text) }
                }
            }.offset(x: reduceMotion ? 0 : (direction > 0 ? width : -width))
                .opacity(reduceMotion ? min(abs(gestures.translation) / max(width,1), 1) : 1)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private func topColor(for tab: BrowserTab?) -> ChromeColor {
        let scheme = controller.appearance.colorScheme ?? pageSystemScheme
        if tab?.isPrivate == true {
            return PageChrome.resolveCanvas(theme.privateWash, scheme: scheme)
        }
        return MobileTopChrome.rgb(UIColor(controller.chrome(for: tab).color))
    }

    private func topBar(width:CGFloat) -> some View {
        let canvas = homeColor
        var destination = canvas, destinationOpacity:CGFloat = 1
        if gestures.translation != 0,
           case .tab(let id) = controller.session.tabSwipeTarget(gestures.translation < 0 ? 1 : -1),
           let next = controller.session.tabs.first(where:{ $0.id == id }) {
            let chrome = controller.chrome(for:next)
            destination = topColor(for: next)
            destinationOpacity = next.isPrivate || solidChrome || !chrome.showsContentUnderChrome ? 1 : 0
        }
        return MobileTopBar(chrome:controller.topChrome,page:tab?.isPrivate == true || (!editingAddress && hasLivePage) ? topColor(for: tab) : canvas,
            canvas:canvas,destination:destination,pageOpacity:editingAddress || extendsTopColor ? 1 : 0,destinationOpacity:destinationOpacity,
            pageID:tab?.id,gridProgress:gestures.gridProgress,swipeProgress:abs(gestures.translation)/max(1,width),
            interactive:gestures.source != nil || gestures.finishingSwipe || gestures.gridClosing || presentation.activeID != nil || editingAddress,
            reduceMotion:reduceMotion)
    }

    private var addressCapsule: some View {
        HStack(spacing: 0) {
            pageMenu
            ZStack {
                HStack(spacing: OrivSpacing.xs) {
                    if tab?.isPrivate == true {
                        Image(systemName: "eyeglasses").foregroundStyle(theme.controlPrivate)
                    }
                    if let tab, ConnectionCue(tab).showsInCapsule { ConnectionCueSymbol(cue: ConnectionCue(tab)).font(OrivType.detail) }
                    Text(displayDomain).lineLimit(1).truncationMode(.middle)
                }.font(OrivType.body).foregroundStyle(bottomForeground)
                    .allowsHitTesting(false).accessibilityHidden(true)
                MobileAddressMenuSource(controller: controller, profiles: profiles, tab: tab) { beginAddressEditing() }
            }.frame(maxWidth: .infinity, minHeight: OrivTarget.touchBar.height)
            if let tab, tab.foreignLanguage != nil || tab.translator != nil {
                Button {
                    if let translator = tab.translator { translator.showsBar.toggle() } else { tab.translatePage() }
                } label: {
                    BarButtonIcon(symbol: "translate", secondary: tab.translator == nil, width: OrivTarget.touch.width)
                }
                .accessibilityLabel(tab.translator != nil ? "Translation controls" : "Translate from \(tab.foreignLanguage.map(PageTranslator.name) ?? "another language")")
                .accessibilityIdentifier("translateButton")
            }
            Button {
                tab?.isLoading == true ? tab?.stop() : tab?.reload()
            } label: {
                BarButtonIcon(symbol: tab?.isLoading == true ? "xmark" : "arrow.clockwise",
                              secondary: true, width: OrivTarget.touch.width)
            }.accessibilityLabel(tab?.isLoading == true ? OrivStrings.stop : OrivStrings.reload).disabled(tab?.url == nil)
        }
        .padding(.vertical, typeSize.isAccessibilitySize ? OrivSpacing.small : 0)
        .buttonStyle(.plain).modifier(OrivMaterial.control())
        .background(capsuleGesture)
        .modifier(MobileCapsuleAccessibility(controller: controller))
    }

    private var addressEditor: some View {
        HStack(spacing: OrivSpacing.small) {
            HStack(spacing: OrivSpacing.small) {
                if tab?.isPrivate == true {
                    Image(systemName: "eyeglasses").font(OrivType.headline)
                        .foregroundStyle(theme.private).accessibilityLabel("Private")
                }
                MobileAddressEditor(text: $address, editing: $editingAddress, submit: submitAddress,
                    completion: addressMatches.completion, hasSelectedSuggestion: addressMatches.selected != nil && addressMatches.query == address, moveSelection: { addressMatches.move(-$0) },
                    cancel: { editingAddress = false })
            }.padding(.horizontal, OrivSpacing.large).padding(.vertical, OrivSpacing.xs).modifier(OrivMaterial.control())
            BarButton {
                Button {
                    editingAddress = false; address = tab?.url?.absoluteString ?? ""
                } label: {
                    BarButtonIcon(symbol: "xmark", secondary: true)
                }.accessibilityLabel("Cancel address editing")
            }
        }.foregroundStyle(theme.text).padding(OrivSpacing.medium).background(theme.canvas)
            .environment(\.colorScheme, controller.appearance.colorScheme ?? pageSystemScheme)
    }

    private func setMinimized(_ value: Bool) {
        guard !typeSize.isAccessibilitySize else { minimized = false; return }
        guard minimized != value else { return }
        withAnimation(reduceMotion ? OrivMotion.fade : OrivMotion.navigation(reduceMotion: false)) { minimized = value }
    }
    @ViewBuilder private var notices: some View {
        if let notice = profiles.continuity.notice { ContinuityNotice(text: notice) }
        if let notice = controller.session.persistenceNotice {
            OrivBanner(notice, tone: .warning,
                       dismiss: controller.session.canPersist ? { controller.session.dismissNotice() } : nil)
        }
        if controller.isMakingPicture { OrivBanner("Getting the whole page…", symbol: "camera.viewfinder") }
    }
    @ViewBuilder private func page(top: CGFloat, bottom: CGFloat) -> some View {
        if let tab, tab.httpWarningURL != nil {
            HTTPFallbackView(tab: tab).background(theme.canvas)
        } else if let tab, let error = tab.errorMessage {
            ScrollView {
                PageErrorState(message: error, host: tab.url?.host, retry: tab.reload)
                    .padding(.vertical, OrivSpacing.large)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .background(theme.canvas)
            .safeAreaPadding(.top, top).safeAreaPadding(.bottom, bottom)
            .safeAreaPadding(.leading, windowInsets.left).safeAreaPadding(.trailing, windowInsets.right)
        } else if tab?.url != nil {
            Color.clear.allowsHitTesting(false)
        } else {
            startPage(top: top, bottom: bottom)
        }
    }
    private func startPage(top: CGFloat, bottom: CGFloat) -> some View {
        home.safeAreaPadding(.top, top).safeAreaPadding(.bottom, bottom)
            .safeAreaPadding(.leading, windowInsets.left).safeAreaPadding(.trailing, windowInsets.right)
    }
    @ViewBuilder private func livePage(_ tab:BrowserTab, top:CGFloat, bottom:CGFloat, card:CGRect, progress:CGFloat) -> some View {
        // A retained child graph may receive its last update after shutdown.
        // Rendering must not invoke the lazy getter for a discarded/closed tab.
        if tab.isInstantiated {
        let revision = tab.documentRevision
        MobileWebView(webView:tab.webView,chrome:controller.chrome(for:tab),
            topInset:max(top,windowInsets.top), bottomInset:max(bottom,bottomOcclusion)+(nativeFinding ? 0 : barHeight),
            reduceTransparency:solidChrome,obscured:tab.id != controller.session.selectedTabID || swipe.isActive || editingAddress || gestures.finishingSwipe || gestures.translation != 0 || gestures.gridClosing || gestures.gridProgress > 0 || controller.sheet == .tabs,
            onFindVisibilityChange:{ visible in if controller.session.selectedTabID == tab.id { nativeFinding = visible } },
            onAppearanceChange:{ pageSystemScheme = $0 ? .dark : .light },onScroll:{ offset, down in
                presentation.refreshAfterScrolling(tab)
                guard gestures.source == nil, gestures.gridProgress == 0, !gestures.gridClosing else { return }
                if offset < 40 { setMinimized(false) }
                else if offset > 120 && down && !showsExternalPrivateBar { setMinimized(true) }
                else if !down { setMinimized(false) }
            },card:card,progress:progress,reduceMotion:reduceMotion,
            preparation:tab.isRestoringWebView ? nil : (tab.id == swipe.destinationID || tab.id == fallbackDestinationID
                ? (tab.isLoading && !controller.chrome(for:tab).hasPaintedContent ? nil : (tab.id == swipe.destinationID ? swipe.preparation : fallbackPreparation))
                : presentation.livePreparation),
            onPrepared:{ token,success in
                if token == swipe.preparation { swipe.prepared(token,success:success); return }
                if token == fallbackPreparation {
                    if success { fallbackReady = true; fallbackPaintRevision = revision } else { cancelTransition() }
                    return
                }
                guard token == presentation.livePreparation else { return }
                if success { presentation.didPrepareLive(token) }
                else { cancelTransition() }
            },swipe:swipe,tabID:tab.id,selected:tab.id == controller.session.selectedTabID,
            viewportLayout:controller.viewportLayout,baseBottomInset:max(bottom,windowInsets.bottom),includesBar:!nativeFinding,tab:tab)
            .id(ObjectIdentifier(tab.webView))
        }
    }
    private var otherProfiles: Bool { profiles.profiles.filter { $0.archivedAt == nil }.count > 1 }
    private var home: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OrivSpacing.xl) {
                if otherProfiles {
                    Label(profileName, systemImage: "person.crop.circle").font(OrivType.detail).foregroundStyle(theme.textSecondary)
                }
                if tab?.isPrivate == true {
                    VStack(alignment: .leading, spacing: OrivSpacing.small) {
                        OrivBannerLabel(message: OrivStrings.privateBrowsing, tone: .privateBrowsing, symbol: "eyeglasses")
                            .font(OrivType.title).accessibilityAddTraits(.isHeader)
                        Text("Private tabs aren’t saved or added to history. Cookies and website data are discarded when the last tab sharing them closes. Websites and your network can still see your activity.")
                            .font(OrivType.body).foregroundStyle(theme.text)
                    }
                    .padding(OrivSpacing.large)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.privateWash, in: .rect(cornerRadius: OrivRadius.card))
                } else {
                    StartPageSites(session: controller.session, emptyMessage: "Bookmarks and frequently visited sites appear here.", notice: $controller.notice,
                        open: { editingAddress = false; controller.open($0) },
                        showBookmarks: { editingAddress = false; controller.sheet = .bookmarks },
                        showHistory: { editingAddress = false; controller.sheet = .history })
                }
            }.padding(.horizontal, OrivSpacing.larger).padding(.vertical, OrivSpacing.xl).frame(maxWidth: OrivLayout.contentMaxWidth, alignment: .leading).frame(maxWidth: .infinity)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private var suggestions: some View {
        // Keep ranking and keyboard selection in the shared model's order.
        // Render that order upward from the field and expose rank to VoiceOver.
        ScrollViewReader { proxy in
            ViewThatFits(in: .vertical) {
                suggestionRows.fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    suggestionRows
                }
                .defaultScrollAnchor(.bottom)
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.never)
                .onChange(of: addressMatches.selected) { _, index in
                    if let index { proxy.scrollTo(index) }
                }
            }
            .modifier(OrivMaterial.overlay())
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Address suggestions")
        }
    }

    private var suggestionRows: some View {
        let rows = addressMatches.rows
        let sources: [BrowserSuggestion.Source] = [.search, .history, .bookmark, .tab]
        return VStack(alignment: .leading, spacing: OrivSpacing.small) {
            ForEach(sources, id: \.self) { source in
                let group = rows.enumerated().filter { $0.element.source == source }
                if let first = group.first {
                    VStack(alignment: .leading, spacing: OrivSpacing.xs) {
                        SectionHeader(title: source.rawValue)
                            .padding(.horizontal, OrivSpacing.medium)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilitySortPriority(1)
                        ForEach(group.reversed(), id: \.element.id) { index, match in
                            Button { chooseSuggestion(match) } label: {
                                AddressSuggestionRow(suggestion: match, query: address, isPrivate: tab?.isPrivate == true)
                                    .padding(.horizontal, OrivSpacing.medium)
                                    .padding(.vertical, OrivSpacing.xs)
                                    .frame(minHeight: OrivLayout.suggestionRowHeight)
                                    .contentShape(Rectangle())
                                    .modifier(ListSelection(selected: addressMatches.selected == index))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(addressMatches.selected == index ? [.isSelected] : [])
                            .accessibilitySortPriority(-Double(index))
                            .id(index)
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilitySortPriority(-Double(first.offset))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(OrivSpacing.small)
    }
    private func chooseSuggestion(_ match: BrowserSuggestion) {
        editingAddress = false
        if let id = match.tabID { controller.session.selectTab(id) }
        else { controller.perform("open this address") { try controller.session.navigate(match.url.absoluteString) } }
    }
    private var pageMenu: some View {
        Menu {
            Section {
                let bookmarked = controller.session.isBookmarked(tab?.url)
                Button(bookmarked ? OrivStrings.removeBookmark : OrivStrings.addBookmark,
                       systemImage: bookmarked ? "bookmark.fill" : "bookmark") {
                    controller.session.toggleBookmark()
                    if !bookmarked { bookmarksAdded += 1 }
                }.disabled(tab?.url == nil || tab?.isPrivate == true)
                if let url = tab?.url {
                    Button(OrivStrings.copyLink, systemImage: "doc.on.doc") { controller.copyLink(url) }
                    Button("Copy Original Link", systemImage: "link") { controller.copyLink(url, original: true) }
                }
                Button("Share", systemImage: "square.and.arrow.up") { controller.sheet = .share }
                    .disabled(tab?.url == nil)
            }
            if let tab, tab.url != nil {
                Section {
                    Button(OrivStrings.findInPage, systemImage: "magnifyingglass") { tab.showFind() }
                    Menu("Page Zoom (\(tab.zoomPercent)%)", systemImage: "textformat.size") {
                        Button("Zoom In", systemImage: "plus.magnifyingglass") { tab.zoomIn() }
                            .menuActionDismissBehavior(.disabled)
                        Button("Zoom Out", systemImage: "minus.magnifyingglass") { tab.zoomOut() }
                            .menuActionDismissBehavior(.disabled)
                        Button("Actual Size") { tab.resetZoom() }
                    }
                    Button(tab.translator == nil ? "Translate Page" : OrivStrings.showOriginal, systemImage: "translate") {
                        if tab.translator == nil { tab.translatePage() } else { tab.showOriginalPage() }
                    }.disabled(!tab.canTranslate)
                    if PageSummary.isOffered {
                        Button(tab.summary == nil ? "Summarize Page" : "Close Summary", systemImage: "text.line.3.summary") {
                            if tab.summary == nil { tab.summarizePage() } else { tab.closeSummary() }
                        }.disabled(!tab.canSummarize)
                    }
                    Button(OrivStrings.hidePart, systemImage: "eye.slash") { tab.startHidingItems() }.disabled(!tab.canHideItems)
                    Button("Images on This Page", systemImage: "photo") { controller.showPageImages() }
                    Menu("Save or Print Page", systemImage: "camera.viewfinder") {
                        Button("Save as Picture", systemImage: "photo") { controller.copyPage(as: .picture) }
                        Button("Save as PDF", systemImage: "doc.richtext") { controller.copyPage(as: .pdf) }
                        Button("Print", systemImage: "printer") { controller.copyPage(as: .print) }
                    }
                    .disabled(tab.isLoading || controller.isMakingPicture)
                    Button(tab.prefersDesktopSite ? "Request Mobile Website" : "Request Desktop Website",
                           systemImage: tab.prefersDesktopSite ? "iphone" : "desktopcomputer") {
                        tab.setPrefersDesktopSite(!tab.prefersDesktopSite)
                    }
                    if controller.session.settings.developerTools.allowsWebInspector {
                        Button(OrivStrings.showPageSource, systemImage: "chevron.left.forwardslash.chevron.right") { controller.showPageSource() }
                            .disabled(tab.isLoading)
                    }
                }
                Section {
                    Button(OrivStrings.sitePrivacy, systemImage: "shield.lefthalf.filled") { controller.sheet = .site }
                    MobileSendTabMenu(controller: controller, profiles: profiles, tab: tab)
                    MobileMoveTabMenu(controller: controller, profiles: profiles, tab: tab)
                }
            }
            Section {
                MobileLibraryMenuItem(controller: controller)
                Button("Settings", systemImage: "gearshape") { controller.sheet = .settings }
            }
        } label: {
            BarButtonIcon(symbol: "ellipsis", secondary: true, width: OrivTarget.touch.width)
        }
        .accessibilityLabel("Page Menu").accessibilityIdentifier("browserPageMenu")
        .menuOrder(.fixed).tint(.primary)
    }
    private func beginAddressEditing() { minimized = false; address = tab?.url?.absoluteString ?? ""; editingAddress = true }
    private func submitAddress() {
        if addressMatches.query == address, let index = addressMatches.selected, addressMatches.rows.indices.contains(index) {
            chooseSuggestion(addressMatches.rows[index]); return
        }
        do { try controller.session.navigate(address); editingAddress = false }
        catch { controller.fail("open this address", error) }
    }
}

private struct MobilePageShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
/// Scale the editor with the native field’s body text.
private struct MobileAddressEditor: View {
    @Binding var text: String
    @Binding var editing: Bool
    let submit: () -> Void
    var completion: String? = nil
    var hasSelectedSuggestion = false
    var moveSelection: (Int) -> Void = { _ in }
    var cancel: () -> Void = {}
    @ScaledMetric(relativeTo: .body) private var height = OrivTarget.touch.height
    var body: some View {
        MobileAddressField(text: $text, editing: $editing, submit: submit, completion: completion, hasSelectedSuggestion: hasSelectedSuggestion, moveSelection: moveSelection, cancel: cancel)
            .frame(height: height)
    }
}

/// The same symbol and color as Site Privacy. The address button says it to VoiceOver.
private struct ConnectionCueSymbol: View {
    @Environment(\.browserTheme) private var theme
    let cue: ConnectionCue
    var body: some View { Image(systemName: cue.symbol).foregroundStyle(cue.color(theme)) }
}

private struct MobileCapsuleAccessibility: ViewModifier {
    let controller: MobileController
    func body(content: Content) -> some View {
        content.accessibilityAction(named: "Next Tab") { step(1) }
            .accessibilityAction(named: "Previous Tab") { step(-1) }
            .accessibilityAction(named: "Show All Tabs") { controller.sheet = .tabs }
            .accessibilityAction(named: OrivStrings.closeTab) { if let id = controller.session.selectedTabID { controller.close([id]) } }
    }
    private func step(_ direction: Int) {
        // Next/Previous never create tabs; New Tab remains a separately named command.
        if case .tab(let id) = controller.session.tabSwipeTarget(direction) { controller.session.selectTab(id) }
    }
}

/// Geometry is supplied by the collection layout in window coordinates. SwiftUI
/// interpolates these simple properties at display refresh rate; no DOM/snapshot
/// work occurs as the finger moves. Reduce Motion uses only opacity.
private struct MobilePageMorph: View {
    let image: UIImage?
    let full: CGRect
    let card: CGRect
    let progress: CGFloat
    let reduceMotion: Bool
    let background: Color
    var body: some View {
        let p = min(max(progress,0),1)
        let rect = reduceMotion ? full : MobileGridMorph.frame(full:full,card:card,progress:p)
        ZStack(alignment:.top) {
            background
            if let image { Image(uiImage:image).resizable().scaledToFill().frame(width:rect.width,height:rect.height,alignment:.top).clipped() }
        }.frame(width:rect.width,height:rect.height)
            .clipShape(.rect(cornerRadius:reduceMotion ? 0 : 18*p))
            .position(x:rect.midX,y:rect.midY)
            .opacity(reduceMotion ? 1-p : 1)
    }
}

private enum MobileGridRestingState: Equatable { case page, grid }
