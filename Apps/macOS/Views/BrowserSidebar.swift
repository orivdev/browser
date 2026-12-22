import AppKit
import BrowserCore
import BrowserEngine
import SwiftUI

/// A drag is scoped to this controller, so another profile/window cannot move it.
struct SidebarTabTransfer: Codable {
    let id: UUID
    let owner: UUID
}

enum SidebarDropTarget: Equatable { case tab(UUID), between(UUID, after: Bool), pinned(Bool, isPrivate: Bool = false) }
enum SidebarTabCommand { case pin, duplicate, moveUp, moveDown, reload, copyLink, mute, media, close, newPrivate }

/// SwiftUI focus can use a window-sized AppKit responder. Publish ownership
/// separately so collapse can hand focus to its surviving toggle in this window.
struct SidebarKeyboardFocusKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

struct SidebarTabQuery: Equatable {
    let text: String
    let isPrivate: Bool

    init(text: String, isPrivate: Bool) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        self.isPrivate = isPrivate
    }

    @MainActor func matches(_ tab: BrowserTab) -> Bool {
        isPrivate == tab.isPrivate && (text.isEmpty || [tab.displayTitle, tab.hostname].contains {
            $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).contains(text)
        })
    }
}

struct SidebarSearchScope: View {
    @Bindable var controller: BrowserController
    var body: some View {
        if controller.tabSearchHasBothScopes {
            Picker("Search scope", selection: Binding(
                get: { controller.tabSearchIsPrivate },
                set: { controller.tabSearchPrivacyOverride = $0 }
            )) {
                Text("Tabs").tag(false)
                Text("Private").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
        }
    }
}

/// Shared by the real drop targets and their tests. Cross-section drops are
/// explicit on headings; a row drop never silently changes privacy or pin state.
@MainActor enum SidebarTabs {
    struct PinGrid {
        let columns: Int
        let tileWidth: CGFloat

        init(availableWidth: CGFloat) {
            let gap = OrivMacV3.SidebarLayout.pinGap
            let minWidth = OrivMacV3.SidebarLayout.pinMinWidth
            columns = min(OrivMacV3.SidebarLayout.pinMaxColumns,
                          max(OrivMacV3.SidebarLayout.pinColumns, Int((availableWidth + gap) / (minWidth + gap))))
            tileWidth = max(0, (availableWidth - CGFloat(columns - 1) * gap) / CGFloat(columns))
        }
    }

    static func countLabel(_ count: Int) -> String { count == 1 ? "1 tab" : "\(count) tabs" }
    static func perform(_ command: SidebarTabCommand, tab: BrowserTab, controller: BrowserController) {
        guard controller.session.tabs.contains(where: { $0 === tab }) else { return }
        switch command {
        case .pin: controller.togglePinned(tab.id)
        case .duplicate: controller.session.duplicateTab(tab.id)
        case .moveUp: controller.undoably("Move Tab") { controller.session.moveTab(tab.id, offset: -1) }
        case .moveDown: controller.undoably("Move Tab") { controller.session.moveTab(tab.id, offset: 1) }
        case .reload: tab.reload()
        case .copyLink: if let url = tab.url { PrivacyPasteboard.copy(url) }
        case .mute: tab.toggleAudioMute()
        case .media: tab.toggleMediaSuspension()
        case .close: controller.requestCloseTab(tab.id)
        case .newPrivate: controller.newTab(isPrivate: true)
        }
    }
    static func duplicateTitles(in tabs: [BrowserTab]) -> Set<String> {
        var seen = Set<String>()
        var duplicates = Set<String>()
        for tab in tabs where !seen.insert(tab.displayTitle).inserted {
            duplicates.insert(tab.displayTitle)
        }
        return duplicates
    }

    static func muteLabel(_ tab: BrowserTab) -> String { tab.isAudioMuted ? "Unmute Tab" : "Mute Tab" }

    static func label(_ tab: BrowserTab, selected: Bool, split: SidebarSplitRole? = nil) -> String {
        ([tab.displayTitle, tab.hostname] + (selected ? ["Selected"] : []) + (split.map { [$0.spoken] } ?? []) +
         (tab.isPinned ? ["Pinned"] : []) + (tab.isPrivate ? ["Private"] : []) +
         (tab.unreadCount.map { ["\($0.count) unread"] } ?? []) +
         (tab.isLoading ? ["Loading"] : []) + (tab.isAudioMuted ? ["Muted"] : []) +
         (tab.mediaSuspended ? ["Media paused"] : (tab.showsAudio && !tab.isAudioMuted ? ["Playing audio"] : [])))
            .joined(separator: ", ")
    }
    static func canDrop(_ item: SidebarTabTransfer, on target: SidebarDropTarget, controller: BrowserController) -> Bool {
        guard controller.session.isProfileActive, item.owner == controller.sidebarDragID,
              let source = controller.session.tabs.first(where: { $0.id == item.id }) else { return false }
        switch target {
        case .pinned(_, let isPrivate): return source.isPrivate == isPrivate
        case .tab(let id):
            guard let destination = controller.session.tabs.first(where: { $0.id == id }) else { return false }
            return source.id != id && source.isPrivate == destination.isPrivate && source.isPinned == destination.isPinned
        case .between(let id, _):
            guard let destination = controller.session.tabs.first(where: { $0.id == id }) else { return false }
            return source.id != id && source.isPrivate == destination.isPrivate
        }
    }

    static func drop(_ items: [SidebarTabTransfer], on target: SidebarDropTarget, controller: BrowserController) -> Bool {
        guard items.count == 1, let item = items.first, canDrop(item, on: target, controller: controller) else { return false }
        let session = controller.session
        func isPinned(_ id: UUID) -> Bool? { session.tabs.first { $0.id == id }?.isPinned }
        func place(pinned: Bool, _ edit: () -> Void) {
            controller.undoably(isPinned(item.id) == pinned ? "Move Tab" : pinned ? "Pin Tab" : "Unpin Tab", edit)
        }
        switch target {
        case .pinned(let pinned, _): place(pinned: pinned) { session.placeSidebarTab(item.id, pinned: pinned) }
        case .tab(let id): controller.undoably("Move Tab") { session.moveTab(item.id, to: id) }
        case .between(let id, let after):
            guard let pinned = isPinned(id) else { return false }
            place(pinned: pinned) { session.placeSidebarTab(item.id, pinned: pinned, relativeTo: id, after: after) }
        }
        return true
    }
}

private struct SidebarProfileCover: ViewModifier {
    var switcher: ProfileSidebarSwitch?
    func body(content: Content) -> some View {
        content.opacity(switcher?.isCovering == true ? 0 : 1)
    }
}

struct BrowserSidebar: View {
    @Environment(\.sidebarChromaticStyle) private var chromaticStyle
    @Environment(\.browserTheme) private var theme
    @Environment(\.sidebarContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.v3AppearanceMode) private var v3Mode
    @Environment(\.dynamicTypeSize) private var textSize
    @Bindable var controller: BrowserController
    var profiles: BrowserProfiles? = nil
    @State var tabList = SidebarListHandle()
    var profileTrailingInset: CGFloat = 0
    @FocusState private var searchFocused: Bool
    @FocusState private var utilityFocus: String?
    private var session: BrowserSession { controller.session }
    private var privateWindow: Bool { session.isExternalPrivate || controller.profile == nil }
    private var compact: Bool { controller.sidebar.rail }
    private var peeking: Bool { controller.sidebar.peeking }
    private var railLayout: Bool { compact || peeking }
    private var mode: OrivMacV3.AppearanceMode {
        OrivMacV3.AppearanceMode.resolve(theme: theme, colorScheme: scheme, isPrivateWindow: privateWindow || v3Mode == .private)
    }

    var body: some View {
        let request = !compact && (searchFocused || controller.tabSearchIsFiltering) ? controller.tabSearchRequest : nil
        let tabs = request.map(controller.tabSearchResults) ?? session.orderedTabs
        let secondary = OrivMacV3.Ink.secondary(mode, increasedContrast: contrast == .increased)
        return VStack(spacing: railLayout ? OrivMacV3.SidebarLayout.pinGap : .zero) {
            VStack(spacing: railLayout ? OrivMacV3.SidebarLayout.pinGap : .zero) {
                profileHeader.typeBoundary()
                searchField(firstResult: request == nil ? nil : tabs.first?.id).typeBoundary()
                if !railLayout && (searchFocused || request != nil) {
                    SidebarSearchScope(controller: controller).padding(.bottom, OrivSpacing.small)
                }
                if railLayout { newTab }
                if let notice = profiles?.notice, !session.isExternalPrivate, !compact {
                    Text(notice).font(OrivType.caption).foregroundStyle(secondary).padding(.horizontal, OrivSpacing.large)
                }
                tabArea(tabs: tabs, request: request).typeBoundary()
            }
            .modifier(SidebarProfileCover(switcher: !railLayout && !privateWindow ? profiles?.sidebarSwitch : nil))
            .background {
                if !railLayout, let profiles, profiles.canSwitchProfiles(from: controller) {
                    ProfileSidebarAnchor(switcher: profiles.sidebarSwitch, controller: controller, list: tabList,
                                         profileTrailingInset: profileTrailingInset)
                }
            }
            .task(id: controller.scoped(profiles.map { $0.available.map(\.id) })) {
                if !privateWindow { await profiles?.warmProfilePreviews() }
            }
            if !railLayout, let profiles, profiles.canSwitchProfiles(from: controller) {
                profileDots(profiles)
            }
            if !railLayout, let version = AppUpdater.shared.readyVersion { updateRow(version) }
            footer.typeBoundary()
        }
        .padding(.horizontal, railLayout ? .zero : MacBrowserLayout.sidebarInset)
        .padding(.bottom, railLayout ? .zero : MacBrowserLayout.sidebarInset)
        .background {
            if !railLayout, let profiles, profiles.canSwitchProfiles(from: controller) {
                ProfileSidebarSwipeRegion(switcher: profiles.sidebarSwitch, controller: controller, kind: .sidebar)
            }
        }
        .font(OrivType.body)
        .foregroundStyle(OrivMacV3.Ink.primary(mode))
        .transformPreference(SidebarKeyboardFocusKey.self) { $0 = $0 || searchFocused || utilityFocus != nil || tabList.hasFocus }
        .onChange(of: controller.scoped(controller.tabSearchFocusRequest)) { old, new in
            if old.owner == new.owner, !controller.tabSearchPanel { searchFocused = true }
        }
        .onChange(of: controller.sidebarDragID) { _, _ in
            searchFocused = false
            utilityFocus = nil
        }
        .onChange(of: controller.scoped(session.selectedTabID)) { old, new in
            guard old.owner == new.owner else { return }
            let id = new.value
            controller.tabHoverCard.dismiss()
            if let id, controller.tabSearchIsFiltering,
               !controller.tabSearchResults(controller.tabSearchRequest).contains(where: { $0.id == id }) {
                controller.dismissTabSearch()
            }
        }
        .confirmationDialog(controller.profileUI.closeOthersRisk?.title ?? "Close tabs?", isPresented: Binding(get: { controller.profileUI.closeOthers != nil }, set: { if !$0 { controller.profileUI.closeOthers = nil } })) {
            Button("Close Tabs", role: .destructive) { if let id = controller.profileUI.closeOthers { controller.closeOtherTabs(id, toRight: controller.profileUI.closeToRight) }; controller.profileUI.closeOthers = nil }
        } message: { Text(controller.profileUI.closeOthersRisk?.message ?? "") }
    }

    private func tabArea(tabs: [BrowserTab], request: ProfileScoped<SidebarTabQuery>?) -> some View {
        GeometryReader { proxy in
            let newTabGap = OrivMacV3.SidebarLayout.newTabTopMargin - OrivMacV3.SidebarLayout.tabRowGap
            let newTabBlock = newTabGap + OrivMacV3.SidebarLayout.newTabHeight + MacBrowserLayout.sidebarFooterGap
            let availableList = max(.zero, proxy.size.height - newTabBlock)
            let estimated = estimatedTabListHeight(tabs: tabs, searching: request != nil, width: proxy.size.width)
            let _ = { tabList.fallbackHeight = estimated }()
            let measured = tabList.contentHeight ?? estimated
            let overflowing = !railLayout && measured > availableList + OrivOutline.hairline
            let listHeight = railLayout ? proxy.size.height : min(measured, availableList)
            VStack(spacing: .zero) {
                NativeSidebarTabs(controller: controller, profiles: profiles, handle: tabList, tabs: tabs,
                                  duplicateTitles: SidebarTabs.duplicateTitles(in: tabs), rail: compact, peek: peeking,
                                  expandedWidth: controller.sidebar.expandedWidth, overflowing: overflowing,
                                  searchRequest: request, style: chromaticStyle, splits: session.splits,
                                  splitPanesShown: controller.splitPanesShown) { id, right in
                    // Asks only when something would be lost that can't be reopened.
                    guard let risk = session.closeRisk(session.otherTabIDs(id, toRight: right)) else {
                        return controller.closeOtherTabs(id, toRight: right)
                    }
                    controller.profileUI.closeToRight = right
                    controller.profileUI.closeOthersRisk = risk
                    controller.profileUI.closeOthers = id
                }
                .frame(height: listHeight)
                // Into the sidebar's edge padding: the list's overlay scroller is drawn there.
                .padding(.trailing, railLayout ? .zero : -MacBrowserLayout.sidebarInset)
                if !railLayout {
                    newTab
                        .padding(.top, newTabGap)
                        .padding(.bottom, MacBrowserLayout.sidebarFooterGap)
                        .overlay(alignment: .top) {
                            if overflowing {
                                Rectangle()
                                    .fill(OrivMacV3.Sidebar.footerSeparator(mode, increasedContrast: contrast == .increased))
                                    .frame(height: contrast == .increased ? OrivOutline.enhanced : OrivOutline.hairline)
                                    .accessibilityHidden(true)
                            }
                        }
                    Spacer(minLength: .zero)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
        }
    }

    private func estimatedTabListHeight(tabs: [BrowserTab], searching: Bool, width: CGFloat) -> CGFloat {
        let rowHeight = textSize.isAccessibilitySize ? OrivLayout.sidebarAccessibilityRowHeight : OrivMacV3.SidebarLayout.tabRowHeight
        let rowPitch = rowHeight + OrivMacV3.SidebarLayout.tabRowGap
        if tabs.isEmpty { return OrivMacV3.SidebarLayout.pinHeight }
        let pins = tabs.filter(\.isPinned)
        let regular = tabs.filter { !$0.isPinned && !$0.isPrivate }
        let privateTabs = tabs.filter { $0.isPrivate && !$0.isPinned }
        var height: CGFloat = .zero
        if !pins.isEmpty {
            height += OrivMacV3.SidebarLayout.sectionTotalHeight
            if searching {
                height += CGFloat(pins.count) * rowPitch
            } else {
                let grid = SidebarTabs.PinGrid(availableWidth: max(.zero, width))
                let rows = (pins.count + grid.columns - 1) / grid.columns
                let hasFollowing = !regular.isEmpty || !privateTabs.isEmpty
                height += CGFloat(rows) * (OrivMacV3.SidebarLayout.pinHeight + OrivMacV3.SidebarLayout.pinGap)
                    - OrivMacV3.SidebarLayout.pinGap
                    + (hasFollowing ? OrivMacV3.SidebarLayout.pinBottomMargin : OrivMacV3.SidebarLayout.tabRowGap)
            }
        }
        if !regular.isEmpty {
            height += OrivMacV3.SidebarLayout.sectionTotalHeight + CGFloat(regular.count) * rowPitch
            if !privateTabs.isEmpty { height += OrivSpacing.medium - OrivMacV3.SidebarLayout.tabRowGap }
        }
        if !privateTabs.isEmpty {
            height += OrivMacV3.SidebarLayout.sectionTotalHeight
            height += CGFloat(privateTabs.count) * rowPitch
        }
        return height
    }

    private var profileHeader: some View {
        Group {
            if let profiles, !privateWindow {
                ProfileMenu(profiles: profiles, iconOnly: railLayout, tabCount: session.tabs.count,
                            showsKeyboardFocus: controller.sidebar.showsUtilityKeyboardFocus)
            } else {
                ProfileHeaderArtwork(profile: privateWindow ? nil : controller.profile,
                                     tabCount: session.tabs.count, iconOnly: railLayout)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(privateWindow ? "Private browsing" : controller.profile?.name ?? "Personal")
                    .accessibilityValue(SidebarTabs.countLabel(session.tabs.count))
            }
        }
        .frame(maxWidth: .infinity, alignment: railLayout ? .center : .leading)
        .browserGeometryMarker("sidebarProfileGeometry")
        .padding(.trailing, profileTrailingInset)
        .padding(.top, !railLayout && profileTrailingInset > .zero ? OrivSpacing.xs : .zero)
        .padding(.bottom, railLayout ? .zero : OrivMacV3.SidebarLayout.profileBottomMargin)
    }

    @ViewBuilder private func searchField(firstResult: UUID?) -> some View {
        let request = controller.tabSearchRequest
        let secondary = OrivMacV3.Ink.secondary(mode, increasedContrast: contrast == .increased)
        let searchPlaceholder = privateWindow ? OrivStrings.searchPrivateTabs : OrivStrings.searchTabs
        if railLayout {
            Button { controller.searchTabs() } label: {
                HStack(spacing: OrivSpacing.small) {
                    Image(systemName: "magnifyingglass").frame(width: MacBrowserLayout.railItemWidth, height: MacBrowserLayout.railItemHeight)
                    if peeking { Text(searchPlaceholder).modifier(SidebarLabelFade()); Spacer() }
                }
            }.frame(width: compact ? MacBrowserLayout.railItemWidth : nil)
                .buttonStyle(SidebarToneButtonStyle()).focused($utilityFocus, equals: "search")
                .browserGeometryMarker("sidebarSearchGeometry")
                .accessibilityLabel(searchPlaceholder).help("Search Tabs (⇧⌘A)")
                .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
                .padding(.horizontal, MacBrowserLayout.railInset)
        } else {
            OrivSearchField(text: $controller.tabSearch, shortcut: "⇧⌘A", sidebar: true,
                            focused: searchFocused, ink: secondary,
                            clearLabel: "Clear tab search", onClear: { searchFocused = true }) {
                TextField(searchPlaceholder, text: $controller.tabSearch,
                          prompt: Text(searchPlaceholder).foregroundStyle(secondary))
                    .focused($searchFocused).accessibilityLabel(searchPlaceholder).accessibilityIdentifier("tabSearchField")
                    .accessibilityHint("Press Shift-Command-A to focus \(searchPlaceholder).")
                    .onExitCommand { controller.dismissTabSearch(); focusTabAfterSearch(session.selectedTabID) }
                    .onKeyPress(.downArrow) {
                        guard request == controller.tabSearchRequest,
                              let first = controller.tabSearchResults(request).first else { return .ignored }
                        focusTabAfterSearch(first.id)
                        return .handled
                    }
                    .onSubmit {
                        guard let firstResult, controller.activateSidebarTab(firstResult, request: request) else { return }
                        focusTabAfterSearch(firstResult)
                    }
            }
            .background {
                if searchFocused, let profiles {
                    ProfileSidebarSwipeRegion(switcher: profiles.sidebarSwitch, controller: controller, kind: .editing)
                }
            }
            .browserGeometryMarker("sidebarSearchGeometry")
            .padding(.bottom, (searchFocused || controller.tabSearchIsFiltering) && controller.tabSearchHasBothScopes
                     ? OrivSpacing.xs : OrivMacV3.SidebarLayout.searchBottomMargin)
        }
    }

    private func focusTabAfterSearch(_ id: UUID?) {
        searchFocused = false
        // Let SwiftUI release the field editor before installing the native responder.
        DispatchQueue.main.async { tabList.focus(id) }
    }

    private var newTab: some View {
        let isPrivate = session.selectedTab?.isPrivate ?? session.isExternalPrivate
        let title = isPrivate ? "New Private Tab" : "New Tab"
        let secondary = OrivMacV3.Ink.secondary(mode, increasedContrast: contrast == .increased)
        let tertiary = OrivMacV3.Ink.tertiary(mode, onSidebar: true, increasedContrast: contrast == .increased)
        return Button { controller.showCommandBar(isPrivate: isPrivate) } label: {
            HStack(spacing: railLayout ? OrivSpacing.small : OrivMacV3.SidebarLayout.tabRowInnerGap) {
                Image(systemName: "plus")
                    .font(railLayout ? OrivType.body : OrivMacV3.Typography.detailSemibold)
                    .frame(width: railLayout ? MacBrowserLayout.railItemWidth : OrivMacV3.SidebarLayout.tabFaviconSize)
                if peeking { Text(title).modifier(SidebarLabelFade()); Spacer() }
                if !railLayout {
                    Text(title)
                    Spacer(minLength: .zero)
                    Text("⌘T")
                        .font(OrivMacV3.Typography.shortcutHint)
                        .tracking(OrivMacV3.Typography.labelTracking)
                        .foregroundStyle(tertiary)
                }
            }
            .font(railLayout ? OrivType.body : OrivMacV3.Typography.sidebarNewTab)
            .foregroundStyle(railLayout ? OrivMacV3.Ink.primary(mode) : secondary)
            .padding(.horizontal, railLayout ? .zero : OrivMacV3.SidebarLayout.newTabLeadingPadding)
            .frame(maxWidth: .infinity,
                   minHeight: railLayout ? MacBrowserLayout.railItemHeight : OrivMacV3.SidebarLayout.newTabHeight,
                   maxHeight: railLayout ? MacBrowserLayout.railItemHeight : OrivMacV3.SidebarLayout.newTabHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarToneButtonStyle(radius: railLayout ? OrivMacV3.Radius.control : OrivMacV3.Radius.row))
        .frame(width: compact ? MacBrowserLayout.railItemWidth : nil)
        .padding(.horizontal, peeking ? MacBrowserLayout.railInset : .zero)
        .browserGeometryMarker("sidebarNewTabGeometry")
        .focused($utilityFocus, equals: "new-tab")
        .modifier(SidebarFocusRing(visible: utilityFocus == "new-tab" && controller.sidebar.showsUtilityKeyboardFocus,
                                   radius: railLayout ? OrivMacV3.Radius.control : OrivMacV3.Radius.row))
        .accessibilityLabel(title).accessibilityIdentifier(railLayout ? "railNewTabButton" : "newTabButton").help("\(title) (⌘T)")
    }

    private func profileDots(_ profiles: BrowserProfiles) -> some View {
        let available = profiles.available
        let centeredID = utilityFocus.flatMap(UUID.init(uuidString:)) ?? profiles.active.id
        let indexToCenter = available.firstIndex { $0.id == centeredID } ?? 0
        return GeometryReader { proxy in
            let layout = ProfileTileLayout(count: available.count, width: proxy.size.width)
            ProfileDotsScroll(profiles: profiles, layout: layout, indexToCenter: indexToCenter) {
                HStack(spacing: layout.gap) {
                    ForEach(Array(available.enumerated()), id: \.element.id) { index, profile in
                        let selected = profile.id == profiles.active.id
                        Button {
                            profiles.switchFromSidebar(profile.id, source: controller)
                        } label: {
                            SidebarProfileTile(profile: profile, selected: selected, mode: mode)
                        }
                        .buttonStyle(.plain).focusable().focused($utilityFocus, equals: profile.id.uuidString)
                        .help(profile.name)
                        .accessibilityLabel("Profile \(index + 1) of \(available.count): \(profile.name)")
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                        .browserGeometryMarker("sidebarProfileDot-\(index)")
                    }
                }
                .padding(.horizontal, layout.overflows ? OrivMacV3.SidebarLayout.profileTileOverflowInset : .zero)
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: OrivMacV3.SidebarLayout.profileDotHitTarget)
        .browserGeometryMarker("sidebarProfileDotsGeometry")
        .padding(.bottom, OrivMacV3.SidebarLayout.profileDotsPaddingBottom)
    }

    /// Shown once Sparkle has downloaded an update: installs it and reopens Oriv with every tab.
    private func updateRow(_ version: String) -> some View {
        let increased = contrast == .increased
        return Button { AppUpdater.shared.relaunchToUpdate() } label: {
            HStack(spacing: OrivMacV3.SidebarLayout.tabRowInnerGap) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(OrivMacV3.Typography.detailSemibold)
                    .frame(width: OrivMacV3.SidebarLayout.tabFaviconSize)
                Text("Relaunch to Update").lineLimit(1)
                Spacer(minLength: .zero)
                Text(version)
                    .font(OrivMacV3.Typography.shortcutHint)
                    .tracking(OrivMacV3.Typography.labelTracking)
                    .foregroundStyle(OrivMacV3.Ink.tertiary(mode, onSidebar: true, increasedContrast: increased))
                    .lineLimit(1)
            }
            .font(OrivMacV3.Typography.sidebarNewTab)
            .foregroundStyle(OrivMacV3.Semantic.accent(mode))
            .padding(.horizontal, OrivMacV3.SidebarLayout.newTabLeadingPadding)
            .frame(maxWidth: .infinity, minHeight: OrivMacV3.SidebarLayout.newTabHeight, maxHeight: OrivMacV3.SidebarLayout.newTabHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarToneButtonStyle(radius: OrivMacV3.Radius.row))
        .focused($utilityFocus, equals: "update")
        .modifier(SidebarFocusRing(visible: utilityFocus == "update" && controller.sidebar.showsUtilityKeyboardFocus,
                                   radius: OrivMacV3.Radius.row))
        .accessibilityLabel("Relaunch to update Oriv to \(version)")
        .help("Relaunch to update Oriv to \(version). Your tabs reopen.")
        .browserGeometryMarker("sidebarFooter-Update")
        .padding(.bottom, MacBrowserLayout.sidebarFooterGap)
    }

    private var footer: some View {
        let increased = contrast == .increased
        return VStack(spacing: .zero) {
            Rectangle().fill(OrivMacV3.Sidebar.footerSeparator(mode, increasedContrast: increased))
                .frame(height: increased ? OrivOutline.enhanced : OrivOutline.hairline)
                .accessibilityHidden(true)
            if railLayout {
                VStack(spacing: OrivSpacing.xxs) { footerButtons }
                    .padding(.top, OrivSpacing.xs)
                    .padding(.bottom, OrivSpacing.small)
            } else {
                HStack(spacing: OrivMacV3.SidebarLayout.footerGap) { footerButtons }
                    .padding(.top, OrivMacV3.SidebarLayout.footerPaddingTop)
                    .frame(height: OrivMacV3.SidebarLayout.footerHeight - (increased ? OrivOutline.enhanced : OrivOutline.hairline),
                           alignment: .center)
            }
        }
        .padding(.horizontal, railLayout ? MacBrowserLayout.railInset : .zero)
        .foregroundStyle(OrivMacV3.Ink.secondary(mode, increasedContrast: increased))
        .browserGeometryMarker("sidebarFooterGeometry")
    }

    @ViewBuilder private var footerButtons: some View {
        ForEach(LibrarySection.footer) { section in
            let download = section == .downloads ? controller.downloads.indicator : nil
            Button { controller.library = section } label: {
                footerLabel(section.title, symbol: section.symbol, download: download)
            }
            .buttonStyle(SidebarToneButtonStyle())
            .focused($utilityFocus, equals: section.rawValue)
            .modifier(SidebarFocusRing(visible: utilityFocus == section.rawValue && controller.sidebar.showsUtilityKeyboardFocus))
            .accessibilityLabel(download?.accessibilityLabel ?? section.title)
            .help(section.title)
            .browserGeometryMarker("sidebarFooter-\(section.rawValue)")
        }
        if !railLayout { Spacer(minLength: .zero) }
        if railLayout, let version = AppUpdater.shared.readyVersion {
            Button { AppUpdater.shared.relaunchToUpdate() } label: {
                footerLabel("Relaunch to Update", symbol: "arrow.down.circle.fill")
                    .foregroundStyle(OrivMacV3.Semantic.accent(mode))
            }
            .buttonStyle(SidebarToneButtonStyle())
            .focused($utilityFocus, equals: "update")
            .modifier(SidebarFocusRing(visible: utilityFocus == "update" && controller.sidebar.showsUtilityKeyboardFocus))
            .accessibilityLabel("Relaunch to update Oriv to \(version)")
            .help("Relaunch to update Oriv to \(version). Your tabs reopen.")
            .browserGeometryMarker("sidebarFooter-Update")
        }
        SettingsLink { footerLabel("Settings", symbol: "gearshape") }
            .buttonStyle(SidebarToneButtonStyle())
            .focused($utilityFocus, equals: "settings")
            .modifier(SidebarFocusRing(visible: utilityFocus == "settings" && controller.sidebar.showsUtilityKeyboardFocus))
            .accessibilityLabel("Settings").help("Settings (⌘,)")
            .browserGeometryMarker("sidebarFooter-Settings")
    }

    private func footerLabel(_ title: String, symbol: String, download: DownloadIndicator? = nil) -> some View {
        HStack(spacing: OrivSpacing.small) {
            Group {
                if let download {
                    DownloadStatusIcon(indicator: download, idleSymbol: symbol, size: OrivMacV3.SidebarLayout.footerIconSize)
                } else {
                    Image(systemName: symbol).font(.system(size: OrivMacV3.SidebarLayout.footerIconSize))
                }
            }
            .frame(width: railLayout ? MacBrowserLayout.railItemWidth : OrivMacV3.SidebarLayout.footerButtonSize,
                   height: railLayout ? MacBrowserLayout.railItemHeight : OrivMacV3.SidebarLayout.footerButtonSize)
            if peeking { Text(title).modifier(SidebarLabelFade()); Spacer(minLength: .zero) }
        }
        .contentShape(Rectangle())
    }

}

/// One profile in the sidebar switcher: its emoji in full colour, or its symbol in the profile's
/// colour. The current profile sits on a light rounded square; the others rest quieter and
/// brighten under the pointer.
private struct SidebarProfileTile: View {
    let profile: BrowserProfile
    let selected: Bool
    let mode: OrivMacV3.AppearanceMode
    @Environment(\.sidebarContrast) private var contrast
    @Environment(\.browserReduceMotion) private var reduceMotion
    @Environment(\.self) private var environment
    @State private var hovered = false

    var body: some View {
        let tile = OrivMacV3.SidebarLayout.profileTileSize
        let increased = contrast == .increased
        let solid = increased || (environment.sidebarChromaticStyle?.opaque ?? environment.sidebarNeedsOpaqueChrome)
        let shape = RoundedRectangle(cornerRadius: OrivMacV3.Radius.profileTile, style: .continuous)
        Group {
            if profile.displayIcon.isEmoji {
                ProfileIconView(icon: profile.displayIcon)
                    .font(.system(size: OrivMacV3.SidebarLayout.profileSwitcherEmojiSize))
            } else {
                ProfileIconView(icon: profile.displayIcon)
                    .font(.system(size: OrivMacV3.SidebarLayout.profileIconSize, weight: .semibold))
                    .foregroundStyle(OrivMacV3.Sidebar.profileDotFill(profile.color, mode: mode))
            }
        }
        .opacity(selected ? 1 : hovered ? OrivMacV3.Sidebar.profileTileHoverOpacity(increasedContrast: increased)
                 : OrivMacV3.Sidebar.profileTileInactiveOpacity(mode, increasedContrast: increased))
        .frame(width: tile, height: tile)
        .background {
            if selected {
                shape.fill(OrivMacV3.Sidebar.profileTileSelectedFill(mode, solid: solid))
                    .overlay {
                        shape.strokeBorder(OrivMacV3.Sidebar.profileTileSelectedBorder(mode, increasedContrast: increased),
                                           lineWidth: OrivMacV3.Sidebar.profileTileSelectedBorderWidth(increasedContrast: increased))
                    }
            }
        }
        .modifier(SidebarToneSurface(tone: !selected && hovered ? .hover : nil, radius: OrivMacV3.Radius.profileTile))
        .animation(OrivMacV3.Motion.quick(reduceMotion: reduceMotion), value: hovered)
        .frame(width: OrivMacV3.SidebarLayout.profileDotItemWidth, height: OrivMacV3.SidebarLayout.profileDotHitTarget)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

/// How the profile tiles share the row: the gap between them grows with the room available,
/// keeping equal margins at either end, and the row scrolls once even the smallest gap won't fit.
struct ProfileTileLayout: Equatable {
    let count: Int
    let gap: CGFloat
    let overflows: Bool
    /// The width of the scrolling content.
    let contentWidth: CGFloat
    private let leadingPad: CGFloat

    init(count: Int, width: CGFloat) {
        let slot = OrivMacV3.SidebarLayout.profileDotItemWidth
        let minGap = OrivMacV3.SidebarLayout.profileTileMinGap
        let maxGap = OrivMacV3.SidebarLayout.profileTileMaxGap
        let tiles = CGFloat(count)
        let minContent = tiles * slot + CGFloat(max(0, count - 1)) * minGap
        self.count = count
        if minContent > width {
            let inset = OrivMacV3.SidebarLayout.profileTileOverflowInset
            gap = minGap
            overflows = true
            contentWidth = minContent + inset * 2
            leadingPad = inset
        } else {
            gap = count <= 1 ? 0 : min(maxGap, max(minGap, ((width - tiles * slot) / (tiles + 1)).rounded(.down)))
            overflows = false
            contentWidth = width
            leadingPad = ((width - tiles * slot - CGFloat(max(0, count - 1)) * gap) / 2).rounded(.down)
        }
    }

    /// The horizontal centre of the tile at `index`, from the leading edge of the content.
    func center(of index: Int) -> CGFloat {
        let slot = OrivMacV3.SidebarLayout.profileDotItemWidth
        return leadingPad + CGFloat(index) * (slot + gap) + slot / 2
    }
}

/// Hosts the existing dot buttons in a scroll view with the same gesture
/// delivery as the tab list, while keeping horizontal overflow scrollable.
private struct ProfileDotsScroll<Content: View>: NSViewRepresentable {
    let profiles: BrowserProfiles
    let layout: ProfileTileLayout
    let indexToCenter: Int
    @ViewBuilder let content: Content

    func makeNSView(context: Context) -> DotScrollView {
        let scroll = DotScrollView()
        scroll.drawsBackground = false
        scroll.setAccessibilityLabel("Profiles")
        scroll.automaticallyAdjustsContentInsets = false
        scroll.verticalScrollElasticity = .none
        let hosted = NSHostingView(rootView: AnyView(content.environment(\.self, context.environment)))
        hosted.sizingOptions = []
        scroll.documentView = hosted
        return scroll
    }

    func updateNSView(_ scroll: DotScrollView, context: Context) {
        scroll.profiles = profiles
        let hosted = scroll.documentView as? NSHostingView<AnyView>
        hosted?.rootView = AnyView(content.environment(\.self, context.environment))
        let visualIndex = context.environment.layoutDirection == .rightToLeft ? layout.count - 1 - indexToCenter : indexToCenter
        scroll.configure(layout: layout, visualIndex: visualIndex)
    }

    final class DotScrollView: ProfileSidebarScrollView {
        private var tileLayout = ProfileTileLayout(count: 0, width: 0)
        private var visualIndex = 0
        private var viewportWidth: CGFloat = 0
        private var recenter = true

        func configure(layout: ProfileTileLayout, visualIndex: Int) {
            guard tileLayout != layout || self.visualIndex != visualIndex else { return }
            tileLayout = layout
            self.visualIndex = visualIndex
            recenter = true
            needsLayout = true
        }

        override func layout() {
            super.layout()
            let visible = contentView.bounds.size
            guard visible.width > 0, let documentView else { return }
            let width = max(visible.width, tileLayout.contentWidth)
            documentView.setFrameSize(NSSize(width: width, height: visible.height))
            if recenter || viewportWidth != visible.width {
                recenter = false
                viewportWidth = visible.width
                let center = tileLayout.center(of: visualIndex)
                let offset = min(max(0, center - visible.width / 2), width - visible.width)
                contentView.scroll(to: NSPoint(x: offset, y: 0))
                reflectScrolledClipView(contentView)
            }
            updateEdgeFade()
        }

        override func reflectScrolledClipView(_ clipView: NSClipView) {
            super.reflectScrolledClipView(clipView)
            updateEdgeFade()
        }

        /// Fades an edge while more profiles are scrolled past it, so a row that scrolls never
        /// looks like it ends at the last tile showing.
        private func updateEdgeFade() {
            let visible = contentView.bounds
            let maxOffset = (documentView?.frame.width ?? 0) - visible.width
            let fadesLeading = visible.minX > 0.5
            let fadesTrailing = visible.minX < maxOffset - 0.5
            guard visible.width > 0, fadesLeading || fadesTrailing else {
                layer?.mask = nil
                return
            }
            wantsLayer = true
            let mask = (layer?.mask as? CAGradientLayer) ?? CAGradientLayer()
            let fade = Double(min(OrivMacV3.SidebarLayout.profileTileOverflowFadeWidth / visible.width, 0.5))
            let clear = CGColor(gray: 0, alpha: 0), opaque = CGColor(gray: 0, alpha: 1)
            mask.startPoint = CGPoint(x: 0, y: 0.5)
            mask.endPoint = CGPoint(x: 1, y: 0.5)
            mask.colors = [fadesLeading ? clear : opaque, opaque, opaque, fadesTrailing ? clear : opaque]
            mask.locations = [0, NSNumber(value: fade), NSNumber(value: 1 - fade), 1]
            CATransaction.begin(); CATransaction.setDisableActions(true)
            mask.frame = bounds
            layer?.mask = mask
            CATransaction.commit()
        }
    }
}

struct SidebarSectionHeading: View {
    @Environment(\.sidebarContrast) private var contrast
    @Environment(\.browserTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.v3AppearanceMode) private var v3Mode
    let title: String
    let count: Int
    var marksGeometry = true
    var body: some View {
        let mode = OrivMacV3.AppearanceMode.resolve(theme: theme, colorScheme: scheme,
                                                    isPrivateWindow: v3Mode == .private)
        let increased = contrast == .increased
        let privateHeader = title == "Private" && mode == .private
        SectionHeader(title: title, kind: .sidebar, count: count,
                      symbol: title == "Private" ? "eyeglasses" : nil,
                      symbolInk: OrivMacV3.Semantic.privateAccent(mode, increasedContrast: increased),
                      ink: privateHeader
                        ? OrivMacV3.Semantic.privateAccent(mode, increasedContrast: increased)
                        : OrivMacV3.Ink.secondary(mode, increasedContrast: increased),
                      countInk: OrivMacV3.Ink.tertiary(mode, onSidebar: true, increasedContrast: increased))
        .browserGeometryMarker("sidebarSection-\(title)", when: marksGeometry)
        .padding(.horizontal, OrivMacV3.SidebarLayout.sectionPaddingHorizontal)
        .frame(height: OrivMacV3.SidebarLayout.sectionHeight)
        .padding(.bottom, OrivMacV3.SidebarLayout.sectionBottomMargin)
    }
}

struct SidebarToneSurface: ViewModifier {
    @Environment(\.browserTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.self) private var environment
    @Environment(\.sidebarContrast) private var contrast
    @Environment(\.v3AppearanceMode) private var v3Mode
    let tone: Theme.SidebarTone?
    var radius: CGFloat? = nil
    var drawsRim = true

    func body(content: Content) -> some View {
        let opaque = environment.sidebarChromaticStyle?.opaque ?? environment.sidebarNeedsOpaqueChrome
        let dark = scheme == .dark
        let increased = contrast == .increased
        let mode = OrivMacV3.AppearanceMode.resolve(theme: theme, colorScheme: scheme,
                                                    isPrivateWindow: v3Mode == .private)
        let effectiveRadius = radius ?? (tone == .search ? OrivMacV3.Radius.sidebarSearch : OrivMacV3.Radius.control)
        let shape = RoundedRectangle(cornerRadius: effectiveRadius, style: .continuous)
        content.background {
            if let tone {
                switch tone {
                case .search:
                    shape.fill(OrivMacV3.Sidebar.searchFill(mode, solid: mode == .black))
                        .overlay {
                            if drawsRim && !increased {
                                shape.strokeBorder(OrivMacV3.Sidebar.searchInnerRim(mode), lineWidth: OrivOutline.hairline)
                            }
                        }
                case .hover:
                    shape.fill(OrivMacV3.Sidebar.rowHover(mode, solid: mode == .black))
                        .overlay {
                            if drawsRim && increased {
                                shape.strokeBorder(OrivMacV3.Card.rimIncreasedContrast(mode), lineWidth: OrivOutline.enhanced)
                            }
                        }
                case .selection:
                    shape.fill(tone.fill(in: theme, dark: dark, opaque: opaque))
                        .overlay {
                            if drawsRim {
                                shape.strokeBorder(theme.sidebarRim(dark: dark, opaque: opaque),
                                                   lineWidth: increased ? OrivOutline.enhanced : OrivOutline.hairline)
                            }
                        }
                }
            }
        }
    }
}

struct SidebarSelectionSurface: ViewModifier {
    let active: Bool
    let radius: CGFloat
    var drawsGlow = true
    @Environment(\.self) private var environment
    @Environment(\.browserTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.v3AppearanceMode) private var v3Mode

    func body(content: Content) -> some View {
        content.background {
            if active {
                let style = environment.sidebarStyle
                let mode = OrivMacV3.AppearanceMode.resolve(theme: theme, colorScheme: scheme,
                                                            isPrivateWindow: v3Mode == .private)
                let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
                let useV3Neutral = mode == .private || mode == .black || style.isGraphite
                if useV3Neutral {
                    let pill = shape
                        .fill(OrivMacV3.Sidebar.activeFill(mode, solid: style.opaque))
                        .overlay {
                            if !style.increased, let specular = OrivMacV3.Sidebar.activeTopHighlight(mode) {
                                shape.inset(by: OrivOutline.hairline)
                                    .stroke(
                                        LinearGradient(colors: [specular, .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.25)),
                                        lineWidth: OrivOutline.hairline * 2
                                    )
                            }
                        }
                        .overlay {
                            shape.strokeBorder(
                                OrivMacV3.Sidebar.activeBorder(mode, increasedContrast: style.increased),
                                lineWidth: style.increased ? OrivOutline.focus : OrivOutline.hairline
                            )
                        }
                    if drawsGlow && !style.opaque {
                        pill.orivV3Shadow(OrivMacV3.Sidebar.activeShadow(mode))
                    } else {
                        pill
                    }
                } else if style.opaque {
                    shape.fill(style.fill).overlay {
                        shape.strokeBorder(style.increased ? style.ink : style.rimBottom,
                                           lineWidth: style.increased ? OrivOutline.focus : OrivOutline.hairline)
                    }
                } else {
                    let fill = shape.fill(style.fill).overlay {
                        shape.strokeBorder(
                            LinearGradient(colors: [style.rimTop, style.rimBottom], startPoint: .top, endPoint: .bottom),
                            lineWidth: SidebarChromaticStyle.selectionRim)
                    }
                    if drawsGlow { style.selectionGlow(fill) } else { fill }
                }
            }
        }
    }
}

struct SidebarToneButtonStyle: ButtonStyle {
    var active = false
    var radius: CGFloat? = nil

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, active: active, radius: radius)
    }

    private struct Face: View {
        let configuration: Configuration
        let active: Bool
        let radius: CGFloat?
        @State private var hovered = false

        var body: some View {
            configuration.label
                .environment(\.sidebarRowHovered, !active && hovered)
                .modifier(SidebarToneSurface(tone: active ? nil : configuration.isPressed ? .selection : hovered ? .hover : nil,
                                             radius: radius))
                .onHover { hovered = $0 }
        }
    }
}

struct SidebarFocusRing: ViewModifier {
    var visible: Bool
    var radius: CGFloat = OrivMacV3.Radius.control

    func body(content: Content) -> some View {
        content.focusEffectDisabled().overlay {
            if visible {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Theme.sidebarKeyboardFocus, lineWidth: OrivOutline.focus)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

enum SidebarRowAccessory { case close, audio }

struct SidebarTabArtwork: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.sidebarContrast) private var contrast
    @Environment(\.self) private var environment
    @Environment(\.dynamicTypeSize) private var textSize
    private let tab: BrowserTab?
    private let record: TabRecord?
    private let previewIsPrivate: Bool
    private let id: UUID
    private var title: String { tab?.displayTitle ?? record?.title ?? "" }
    private var url: URL? { tab?.url ?? record?.url }
    private var isPrivate: Bool { tab?.isPrivate ?? previewIsPrivate }
    let selected: Bool
    let active: Bool
    let tile: Bool
    let rail: Bool
    let peek: Bool
    let hovered: Bool
    var hoveredAccessory: SidebarRowAccessory?
    let subtitle: String?
    var previewIcons: [String: SiteIcon]? = nil
    var drawsSelectionGlow = true
    var resolvedStyle: SidebarChromaticStyle? = nil
    var resolvedMode: OrivMacV3.AppearanceMode? = nil
    /// The tab's side when it's in a split.
    var split: SidebarSplitRole? = nil
    #if DEBUG
    @Environment(\.sidebarCaptureState) private var captureState
    #endif

    init(tab: BrowserTab, selected: Bool, active: Bool, tile: Bool, rail: Bool, peek: Bool,
         hovered: Bool, hoveredAccessory: SidebarRowAccessory? = nil, subtitle: String?,
         resolvedStyle: SidebarChromaticStyle? = nil, resolvedMode: OrivMacV3.AppearanceMode? = nil) {
        self.tab = tab; id = tab.id; record = nil; previewIsPrivate = false
        self.selected = selected; self.active = active; self.tile = tile; self.rail = rail
        self.peek = peek; self.hovered = hovered; self.hoveredAccessory = hoveredAccessory; self.subtitle = subtitle
        self.resolvedStyle = resolvedStyle; self.resolvedMode = resolvedMode
    }

    init(record: TabRecord, selected: Bool, tile: Bool, subtitle: String?, icons: [String: SiteIcon],
         isPrivate: Bool = false) {
        tab = nil; id = record.id; self.record = record; previewIsPrivate = isPrivate
        self.selected = selected; active = selected; self.tile = tile; self.subtitle = subtitle
        rail = false; peek = false; hovered = false
        previewIcons = icons
    }

    private var loading: Bool {
        guard let tab else { return false }
        #if DEBUG
        return tab.isLoading || captureState.loading == tab.id
        #else
        return tab.isLoading
        #endif
    }

    private var mediaSymbol: String? {
        guard let tab else { return nil }
        if tab.mediaSuspended { return "pause.circle" }
        if tab.isAudioMuted { return "speaker.slash.fill" }
        #if DEBUG
        if captureState.audio == tab.id { return "speaker.wave.2.fill" }
        #endif
        return tab.showsAudio ? "speaker.wave.2.fill" : nil
    }

    private var unread: String? {
        #if DEBUG
        if let count = captureState.unread[id] { return count }
        #endif
        return tab?.unreadCount?.badge
    }

    var body: some View {
        let style = resolvedStyle ?? environment.sidebarStyle
        let mode = resolvedMode ?? OrivMacV3.AppearanceMode.resolve(theme: theme, colorScheme: environment.colorScheme,
                                                                    isPrivateWindow: environment.v3AppearanceMode == .private)
        let selectedInk = active ? style.v3ActiveInk(mode: mode) : nil
        let primaryInk = OrivMacV3.Ink.primary(mode)
        let secondaryInk = OrivMacV3.Ink.secondary(mode, increasedContrast: style.increased)
        let showsClose = hovered || selected || active
        return HStack(spacing: rail ? OrivSpacing.small : OrivMacV3.SidebarLayout.tabRowInnerGap) {
            if rail {
                favicon(mode: mode, style: style, selectedInk: selectedInk).frame(width: MacBrowserLayout.railItemWidth, height: MacBrowserLayout.railItemHeight)
                    .overlay(alignment: .bottomTrailing) {
                        if let mediaSymbol { badge(mediaSymbol) }
                    }
                    .overlay(alignment: .topTrailing) {
                        if let unread { unreadBadge(unread, mode: mode, corner: true) }
                    }
                if peek {
                    Text(title)
                        .font(active ? OrivMacV3.Typography.sidebarRowActive : OrivMacV3.Typography.sidebarRow)
                        .tracking(active ? OrivMacV3.Typography.tightTracking : .zero)
                        .lineLimit(1)
                    Spacer(minLength: .zero)
                }
            } else if tile {
                favicon(mode: mode, style: style, selectedInk: selectedInk)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .bottomTrailing) {
                        if let mediaSymbol { badge(mediaSymbol).padding(.bottom, OrivSpacing.xs) }
                    }
                    .overlay(alignment: .topTrailing) {
                        if let unread { unreadBadge(unread, mode: mode, corner: true).padding(.top, OrivSpacing.xs) }
                    }
            } else {
                favicon(mode: mode, style: style, selectedInk: selectedInk)
                VStack(alignment: .leading, spacing: .zero) {
                    Text(title)
                        .font(textSize.isAccessibilitySize ? .system(size: 26, weight: active ? .semibold : .regular)
                              : (active ? OrivMacV3.Typography.sidebarRowActive : OrivMacV3.Typography.sidebarRow))
                        .tracking(!textSize.isAccessibilitySize && active ? OrivMacV3.Typography.tightTracking : .zero)
                        .foregroundStyle(selectedInk ?? (loading ? secondaryInk : primaryInk))
                        .lineLimit(subtitle == nil && textSize.isAccessibilitySize ? 2 : 1)
                    if let subtitle {
                        Text(subtitle)
                            .font(textSize.isAccessibilitySize ? OrivType.windowTitle : OrivType.caption)
                            .foregroundStyle(selectedInk ?? secondaryInk)
                            .lineLimit(1).truncationMode(.middle)
                            .browserGeometryMarker("sidebarHost-\(id)", when: previewIcons == nil)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if !showsClose, let unread { unreadBadge(unread, mode: mode) }
                if mediaSymbol == nil && !showsClose, let split {
                    Image(systemName: split.symbol)
                        .font(OrivMacV3.SplitView.sidebarSymbolFont)
                        .foregroundStyle(split.visible ? secondaryInk : OrivMacV3.Ink.tertiary(mode, onSidebar: true, increasedContrast: style.increased))
                        .frame(width: OrivMacV3.SidebarLayout.accessoryVisual, height: OrivMacV3.SidebarLayout.accessoryVisual)
                        .accessibilityHidden(true)
                }
                if mediaSymbol != nil || showsClose {
                    HStack(spacing: OrivSpacing.xxs) {
                        if let mediaSymbol {
                            accessory(mediaSymbol, kind: .audio, ink: selectedInk ?? OrivMacV3.Sidebar.audioInk(mode))
                                .browserGeometryMarker("sidebarMedia-\(id)", when: previewIcons == nil)
                        }
                        if showsClose {
                            accessory("xmark", kind: .close,
                                      ink: (selectedInk ?? secondaryInk)
                                        .opacity(OrivMacV3.Sidebar.closeAccessoryOpacity(mode, active: active, increasedContrast: style.increased)))
                                .browserGeometryMarker("sidebarClose-\(id)", when: previewIcons == nil)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, rail ? .zero : OrivMacV3.SidebarLayout.tabRowPaddingHorizontal)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(selectedInk ?? primaryInk)
        .background {
            if active {
                Rectangle().opacity(0)
                    .modifier(SidebarSelectionSurface(active: active, radius: radius, drawsGlow: drawsSelectionGlow))
                    .environment(\.sidebarChromaticStyle, style)
            } else if tile {
                pinTileSurface(mode: mode, style: style)
            } else if split?.visible == true {
                splitPartnerSurface(style: style)
            } else if hovered {
                Rectangle().opacity(0)
                    .modifier(SidebarToneSurface(tone: !tile && !active && hovered ? .hover : nil, radius: radius))
            }
        }
        .browserGeometryMarker("sidebarSelection-\(id)", when: active && previewIcons == nil)
        .overlay {
            if tile && !active && hovered && contrast == .increased {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(theme.text, lineWidth: OrivOutline.focus)
            } else if tile && !active && split?.visible == true {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(OrivMacV3.SplitView.sidebarPartnerBorder(mode, increasedContrast: style.increased),
                                  lineWidth: style.increased ? OrivOutline.enhanced : OrivOutline.hairline)
            }
        }
    }

    /// The tab on screen beside the selected one wears the selection, faded, so it reads as
    /// "on screen" rather than hovered; hovering it strengthens it.
    private func splitPartnerSurface(style: SidebarChromaticStyle) -> some View {
        Rectangle().opacity(0)
            .modifier(SidebarSelectionSurface(active: true, radius: radius, drawsGlow: false))
            .environment(\.sidebarChromaticStyle, style)
            .opacity(OrivMacV3.SplitView.sidebarPartnerOpacity(hovered: hovered))
            .browserGeometryMarker("sidebarSplitPartner-\(id)", when: previewIcons == nil)
    }

    @ViewBuilder private func pinTileSurface(mode: OrivMacV3.AppearanceMode, style: SidebarChromaticStyle) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let tileFill = hovered
            ? OrivMacV3.Sidebar.pinHoverFill(mode, solid: style.opaque)
            : OrivMacV3.Sidebar.pinFill(mode, solid: style.opaque && style.black)
        let tile = shape
            .fill(tileFill)
            .overlay {
                if !style.increased, let specular = OrivMacV3.Sidebar.pinTopHighlight(mode) {
                    shape.inset(by: OrivOutline.hairline)
                        .stroke(
                            LinearGradient(colors: [specular, .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.25)),
                            lineWidth: OrivOutline.hairline
                        )
                }
            }
            .overlay {
                shape.strokeBorder(
                    OrivMacV3.Sidebar.pinBorder(mode, increasedContrast: style.increased),
                    lineWidth: style.increased ? OrivOutline.enhanced : OrivOutline.hairline
                )
            }
        if style.opaque {
            tile
        } else {
            tile.orivV3Shadow(OrivMacV3.Sidebar.pinShadow(mode))
        }
    }

    private var radius: CGFloat {
        OrivMacV3.Radius.row
    }

    private func accessory(_ symbol: String, kind: SidebarRowAccessory, ink: Color) -> some View {
        Image(systemName: symbol)
            .font(kind == .close ? OrivIcon.close : OrivType.caption)
            .foregroundStyle(ink)
            .frame(width: OrivMacV3.SidebarLayout.accessoryVisual, height: OrivMacV3.SidebarLayout.accessoryVisual)
            .modifier(SidebarToneSurface(tone: hoveredAccessory == kind ? .hover : nil,
                                         radius: OrivMacV3.Radius.accessory, drawsRim: !tile))
    }

    /// On an icon the count sits in the corner, filled so it reads over any artwork.
    private func unreadBadge(_ count: String, mode: OrivMacV3.AppearanceMode, corner: Bool = false) -> some View {
        let ink = OrivMacV3.Sidebar.audioInk(mode)
        return Text(count).font(OrivType.badge.monospacedDigit())
            .foregroundStyle(ink)
            .padding(.horizontal, OrivSpacing.xs)
            .frame(minWidth: OrivLayout.sidebarBadgeSize, minHeight: OrivLayout.sidebarBadgeSize)
            .background { if corner { Capsule().fill(theme.surface) } }
            .background(ink.opacity(corner ? 0 : 0.14), in: Capsule())
            .fixedSize()
            .browserGeometryMarker("sidebarUnread-\(id)", when: previewIcons == nil)
            .accessibilityHidden(true)
    }

    private func badge(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 10, weight: .bold)).frame(width: OrivLayout.sidebarBadgeSize, height: OrivLayout.sidebarBadgeSize)
            .foregroundStyle(theme.text)
            .background(theme.surface, in: Circle())
    }

    @ViewBuilder private func favicon(mode: OrivMacV3.AppearanceMode, style: SidebarChromaticStyle, selectedInk: Color?) -> some View {
        let size = rail ? OrivMacV3.SidebarLayout.railFaviconSize
            : (tile ? OrivMacV3.SidebarLayout.pinIconSize : OrivMacV3.SidebarLayout.tabFaviconSize)
        // The icon stays inside the ring while a page loads, so a row never loses its identity.
        SiteIdentity(url: url, size: loading ? OrivMacV3.SidebarLayout.loadingIconSize : size, isPrivate: isPrivate,
                     isSelected: active, sidebarIcon: true, showsSidebarPrivateBadge: (rail || tile) && !loading,
                     showsFallback: !loading, previewIcons: previewIcons,
                     sidebarSelectedInk: selectedInk, sidebarMode: mode, sidebarStyle: style)
        .environment(\.sidebarRowHovered, hovered && !active)
        .frame(width: size, height: size)
        .background { if loading { SidebarLoadingRing(mode: mode) } }
        .browserGeometryMarker("sidebarFavicon-\(id)", when: previewIcons == nil)
    }
}

struct SidebarLoadingRing: View {
    @Environment(\.browserReduceMotion) private var reduceMotion
    let mode: OrivMacV3.AppearanceMode
    @State private var spinning = false

    var body: some View {
        let animates = Self.animatesRotation(reduceMotion: reduceMotion)
        let rotating = animates && spinning
        ZStack {
            Circle()
                .stroke(OrivMacV3.Sidebar.loadingRingTrack(mode), lineWidth: OrivOutline.focus)
            Circle()
                .trim(from: .zero, to: 0.25)
                .stroke(OrivMacV3.Semantic.accent(mode),
                        style: StrokeStyle(lineWidth: OrivOutline.focus, lineCap: .round))
                .rotationEffect(.degrees(rotating ? 270 : -90))
                .animation(OrivMacV3.Motion.tabLoading(reduceMotion: reduceMotion), value: rotating)
        }
        .frame(width: OrivMacV3.SidebarLayout.loadingRingSize, height: OrivMacV3.SidebarLayout.loadingRingSize)
        .browserGeometryMarker("sidebarLoadingRingStatic", when: !animates)
        .browserGeometryMarker("sidebarLoadingRingSpinning", when: rotating)
        .onAppear { syncSpinning() }
        .onChange(of: reduceMotion) { _, _ in syncSpinning() }
        .onDisappear { spinning = false }
        .accessibilityHidden(true)
    }

    private func syncSpinning() {
        spinning = Self.animatesRotation(reduceMotion: reduceMotion)
    }

    static func animatesRotation(reduceMotion: Bool) -> Bool {
        !reduceMotion && OrivMacV3.Motion.tabLoading(reduceMotion: reduceMotion) != nil
    }
}

#if DEBUG
struct SidebarCaptureState {
    var hover: UUID? = nil
    var loading: UUID? = nil
    var unread: [UUID: String] = [:]
    var audio: UUID? = nil
}
private struct SidebarCaptureStateKey: EnvironmentKey { static let defaultValue = SidebarCaptureState() }
private struct SidebarCaptureBackdropKey: EnvironmentKey { static let defaultValue: Color? = nil }
private struct SidebarCaptureContrastKey: EnvironmentKey { static let defaultValue: ColorSchemeContrast? = nil }
private struct SidebarCaptureReduceMotionKey: EnvironmentKey { static let defaultValue: Bool? = nil }
extension EnvironmentValues {
    var sidebarCaptureState: SidebarCaptureState {
        get { self[SidebarCaptureStateKey.self] }
        set { self[SidebarCaptureStateKey.self] = newValue }
    }
    /// macOS exposes the system Reduce Motion environment as read-only.
    var sidebarCaptureReduceMotion: Bool? {
        get { self[SidebarCaptureReduceMotionKey.self] }
        set { self[SidebarCaptureReduceMotionKey.self] = newValue }
    }
    /// Synthetic glass input for off-screen contrast evidence, never a live compositor capture.
    var sidebarCaptureBackdrop: Color? {
        get { self[SidebarCaptureBackdropKey.self] }
        set { self[SidebarCaptureBackdropKey.self] = newValue }
    }
    var sidebarCaptureContrast: ColorSchemeContrast? {
        get { self[SidebarCaptureContrastKey.self] }
        set { self[SidebarCaptureContrastKey.self] = newValue }
    }
}
#endif

extension EnvironmentValues {
    var sidebarNeedsOpaqueChrome: Bool {
        accessibilityReduceTransparency || chromeReduceTransparencyOverride || sidebarContrast == .increased
    }

    var browserReduceMotion: Bool {
        #if DEBUG
        sidebarCaptureReduceMotion ?? accessibilityReduceMotion
        #else
        accessibilityReduceMotion
        #endif
    }
    var sidebarContrast: ColorSchemeContrast {
        #if DEBUG
        sidebarCaptureContrast ?? colorSchemeContrast
        #else
        colorSchemeContrast
        #endif
    }
}

enum SidebarColor: String, CaseIterable {
    case graphite, profile, rose, peach, butter, mint, sage, sky, lavender
    case mulberry, ocean, fern, amber, slate, custom

    static let preferenceKey = "SidebarColor"

    var title: String {
        switch self {
        case .profile: OrivStrings.profileColor
        default: rawValue.capitalized
        }
    }

    static func saved(_ value: String?) -> Self {
        value.flatMap(Self.init(rawValue:)) ?? .graphite
    }

    func effective(profileColor: ProfileColor?, isT3Code: Bool) -> Self {
        profileColor == nil || isT3Code ? .graphite : self
    }

    func swatch(profile: ProfileColor, dark: Bool, custom: UInt32? = nil) -> Color {
        let tokens = Theme.SidebarChromaticTokens.resolve(self, profile: profile, dark: dark, black: false, custom: custom)
        return Theme.hex(tokens.top)
    }
}

/// A profile's saved appearance and look, readable without loading the profile.
struct ProfileChrome: Equatable {
    var appearance: BrowserAppearance
    var look: SidebarLook
    var sidebarColor: SidebarColor { look.color }
}

/// A profile's look on this Mac: glass or flat, its color, an optional second color for the
/// window, and how much of the desktop shows through.
struct SidebarLook: Equatable {
    enum Style: String, CaseIterable { case glass = "Glass", flat = "Flat" }

    var style: Style = .glass
    var color: SidebarColor = .graphite
    /// The color chosen for `.custom`, kept when another color is picked so it can be picked again.
    var customColor: UInt32?
    /// Blends the window backdrop from the color to this one.
    var secondColor: UInt32?
    /// 0 to 1. Up to `balancedThreshold` it only lightens the sidebar glass; above it the window
    /// backdrop lets the desktop show through too.
    var seeThrough: Double = SidebarLook.balancedThreshold

    static let balancedThreshold = 0.2
    /// The least of the window backdrop that stays at full see-through.
    static let minimumBackdropOpacity = 0.25
    /// The start page draws text on the backdrop, so it never lets more than this much through.
    static let startPageMinimumBackdropOpacity = 0.85

    static let styleKey = "SidebarStyle"
    static let customColorKey = "SidebarCustomColor"
    static let secondColorKey = "WindowSecondColor"
    static let seeThroughKey = "SidebarSeeThrough"

    /// The sidebar glass level this look uses.
    var level: SidebarGlassOpacity {
        style == .flat ? .solid : seeThrough < Self.balancedThreshold ? .high : .balanced
    }
    /// The custom color, only while `.custom` is chosen.
    var activeCustomColor: UInt32? { color == .custom ? customColor : nil }
    /// How opaque the window backdrop is: 1 unless glass lets the desktop through.
    /// Below `balancedThreshold`, how far (0 to 1) the High glass lightens toward Balanced, so the
    /// whole slider has a visible effect.
    var glassLightening: Double {
        style == .glass && seeThrough < Self.balancedThreshold ? seeThrough / Self.balancedThreshold : 0
    }

    /// The sidebar glass for this look at `level`, lightened along the first part of the slider.
    func sidebarRecipe(profile: ProfileColor?, mode: OrivMacV3.AppearanceMode,
                       level: SidebarGlassOpacity) -> OrivMacV3.GlassRecipe {
        let recipe = OrivMacV3.Sidebar.chromaticSwatches(color: color, profile: profile, mode: mode,
                                                         level: level, custom: activeCustomColor)
        guard level == .high, level == self.level, glassLightening > 0 else { return recipe }
        let balanced = OrivMacV3.Sidebar.chromaticSwatches(color: color, profile: profile, mode: mode,
                                                           level: .balanced, custom: activeCustomColor)
        return recipe.blendingOpacity(toward: balanced, amount: glassLightening)
    }

    var backdropOpacity: Double {
        guard style == .glass, seeThrough > Self.balancedThreshold else { return 1 }
        let amount = (seeThrough - Self.balancedThreshold) / (1 - Self.balancedThreshold)
        return 1 - amount * (1 - Self.minimumBackdropOpacity)
    }

    /// Reads a profile's look. Profiles from before looks existed take their style and
    /// see-through from the old Mac-wide glass opacity.
    static func saved(_ defaults: UserDefaults?, legacyGlass: SidebarGlassOpacity?) -> Self {
        var look = Self()
        look.color = SidebarColor.saved(defaults?.string(forKey: SidebarColor.preferenceKey))
        look.customColor = hex(defaults?.string(forKey: customColorKey))
        look.secondColor = hex(defaults?.string(forKey: secondColorKey))
        if let style = defaults?.string(forKey: styleKey).flatMap(Style.init(rawValue:)) {
            look.style = style
            if let value = defaults?.object(forKey: seeThroughKey) as? Double { look.seeThrough = min(1, max(0, value)) }
        } else {
            switch legacyGlass ?? .balanced {
            case .solid: look.style = .flat
            case .high: look.seeThrough = 0
            case .balanced: look.seeThrough = balancedThreshold
            }
        }
        if look.color == .custom && look.customColor == nil { look.color = .graphite }
        return look
    }

    func save(to defaults: UserDefaults?) {
        guard let defaults else { return }
        defaults.set(color.rawValue, forKey: SidebarColor.preferenceKey)
        defaults.set(style.rawValue, forKey: Self.styleKey)
        defaults.set(seeThrough, forKey: Self.seeThroughKey)
        if let customColor { defaults.set(Self.string(customColor), forKey: Self.customColorKey) }
        else { defaults.removeObject(forKey: Self.customColorKey) }
        if let secondColor { defaults.set(Self.string(secondColor), forKey: Self.secondColorKey) }
        else { defaults.removeObject(forKey: Self.secondColorKey) }
    }

    /// The window backdrop's colors, or nil to keep the default backdrop.
    func backdropTint(profile: ProfileColor?, dark: Bool) -> OrivMacV3.Backdrop.Tint? {
        let effective = color.effective(profileColor: profile, isT3Code: false)
        let neutral = effective == .graphite || (effective == .profile && profile == nil) || activeCustomColor == nil && effective == .custom
        guard !neutral || secondColor != nil else { return nil }
        let first = Theme.SidebarChromaticTokens.resolve(color, profile: profile, dark: dark, black: false,
                                                          custom: activeCustomColor)
        let second = secondColor.map { Theme.SidebarChromaticTokens.custom($0, dark: dark) } ?? first
        return OrivMacV3.Backdrop.Tint(first: first, second: second)
    }

    static func hex(_ string: String?) -> UInt32? {
        guard let string, string.count == 6, let value = UInt32(string, radix: 16) else { return nil }
        return value
    }
    static func string(_ hex: UInt32) -> String { String(format: "%06X", hex & 0xFFFFFF) }
}

enum SidebarGlassOpacity: String, CaseIterable {
    case balanced = "Balanced"
    case high = "High"
    case solid = "Solid"

    static let preferenceKey = "SidebarGlassOpacity"

    /// The Mac-wide setting from before each profile had its own look, if it was ever set.
    static var legacy: Self? {
        UserDefaults.standard.string(forKey: preferenceKey).flatMap(Self.init(rawValue:))
    }
}

struct MacSidebarGlass: ViewModifier {
    var look = SidebarLook()
    var profileColor: ProfileColor? = nil
    var isPrivateWindow = false

    @Environment(\.self) private var environment
    #if DEBUG
    @Environment(\.sidebarCaptureOpacity) private var captureOpacity
    @Environment(\.sidebarCaptureBackdrop) private var captureBackdrop
    #endif

    init(look: SidebarLook = SidebarLook(), profileColor: ProfileColor? = nil, isPrivateWindow: Bool = false) {
        self.look = look; self.profileColor = profileColor; self.isPrivateWindow = isPrivateWindow
    }
    init(color: SidebarColor, profileColor: ProfileColor? = nil, isPrivateWindow: Bool = false) {
        self.init(look: SidebarLook(color: color), profileColor: profileColor, isPrivateWindow: isPrivateWindow)
    }

    private var color: SidebarColor { look.color }
    private var effectiveOpacity: SidebarGlassOpacity {
        #if DEBUG
        captureOpacity ?? look.level
        #else
        look.level
        #endif
    }

    func body(content: Content) -> some View {
        let mode = OrivMacV3.AppearanceMode.resolve(theme: environment.browserTheme,
                                                    colorScheme: environment.colorScheme,
                                                    isPrivateWindow: isPrivateWindow)
        let style = SidebarChromaticStyle(color: color, profile: profileColor, level: effectiveOpacity,
                                          custom: look.activeCustomColor, environment: environment)
        let recipe = look.sidebarRecipe(profile: profileColor, mode: mode, level: effectiveOpacity)
        let shape = RoundedRectangle(cornerRadius: OrivMacV3.Radius.sidebar, style: .continuous)
        surface(content.environment(\.sidebarChromaticStyle, style).clipShape(shape),
                recipe: recipe, shape: shape, style: style)
            .orivV3Shadow(OrivMacV3.Sidebar.elevation(mode))
    }

    @ViewBuilder private func surface(_ content: some View, recipe: OrivMacV3.GlassRecipe,
                                      shape: RoundedRectangle, style: SidebarChromaticStyle) -> some View {
        #if DEBUG
        if let captureBackdrop, !style.opaque, !style.black {
            let effectiveBackdrop = isPrivateWindow ? OrivMacV3.Backdrop.reduced(.private) : captureBackdrop
            content
                .background {
                    ZStack {
                        effectiveBackdrop
                        recipe.tintColor.opacity(recipe.tintOpacity)
                        if let guardColor = recipe.guardColor, recipe.guardOpacity > 0 {
                            guardColor.opacity(recipe.guardOpacity)
                        }
                    }
                    .clipShape(shape)
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
                .overlay {
                    shape.strokeBorder(recipe.borderColor, lineWidth: recipe.borderWidth)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
        } else {
            content.orivV3Glass(recipe, in: shape, forceSolid: effectiveOpacity == .solid)
        }
        #else
        content.orivV3Glass(recipe, in: shape, forceSolid: effectiveOpacity == .solid)
        #endif
    }
}

#if DEBUG
extension EnvironmentValues {
    @Entry var sidebarCaptureOpacity: SidebarGlassOpacity? = nil
}
#endif

/// A sidebar tab's place in a split: which side it's on, and whether it's on screen beside the selected tab.
struct SidebarSplitRole: Equatable {
    var leading: Bool
    var visible: Bool

    /// `panesShown` is false while the window is too narrow for both panes.
    @MainActor init?(_ tab: BrowserTab, in session: BrowserSession, panesShown: Bool) {
        guard let split = session.split(containing: tab.id) else { return nil }
        leading = split.leading == tab.id
        visible = panesShown && session.splitPartner?.id == tab.id
    }

    var symbol: String { leading ? "rectangle.lefthalf.filled" : "rectangle.righthalf.filled" }
    var spoken: String { (leading ? "Left split pane" : "Right split pane") + (visible ? ", Visible" : "") }
}
