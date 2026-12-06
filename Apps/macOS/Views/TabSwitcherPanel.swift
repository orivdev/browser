import AppKit
import BrowserCore
import BrowserEngine
import SwiftUI

/// The ⌃Tab switcher's list: the window's tabs, most recently used first, with the highlighted one
/// switched to when Control is released. It shows only while Control is held past a quick tap.
struct TabSwitcherPanel: View {
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.chromeContrastOverride) private var captureContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.chromeReduceTransparencyOverride) private var captureReduceTransparency
    @Environment(\.browserTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    let controller: BrowserController
    let mode: OrivMacV3.AppearanceMode
    let width: CGFloat
    let maxHeight: CGFloat
    @State private var hoveredID: UUID?
    @State private var listHeight: CGFloat = 0

    private typealias Tokens = OrivMacV3.TabSwitcher
    private var model: TabSwitcherModel { controller.tabSwitcher }
    private var session: BrowserSession { controller.session }
    private var increasedContrast: Bool { (captureContrast ?? systemContrast) == .increased }
    private var solid: Bool {
        OrivMacV3.usesOpaqueSurface(theme: theme, reduceTransparency: reduceTransparency,
                                    captureReduceTransparency: captureReduceTransparency,
                                    contrast: captureContrast ?? systemContrast)
    }
    /// Whether every listed tab is private, as in a private window. Only then do the header and rows
    /// drop the per-tab private mark; a private tab in a regular window keeps it.
    private func allPrivate(_ tabs: [BrowserTab]) -> Bool { !tabs.isEmpty && tabs.allSatisfy(\.isPrivate) }
    private var tabs: [BrowserTab] {
        model.tabIDs.compactMap { id in session.tabs.first { $0.id == id } }
    }
    private var divider: some View {
        Rectangle().fill(OrivMacV3.Suggestions.divider(mode, increasedContrast: increasedContrast))
            .frame(height: increasedContrast ? OrivOutline.enhanced : OrivOutline.hairline)
            .accessibilityHidden(true)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.cornerRadius, style: .continuous)
        let tabs = tabs
        let context = URLDisplay.Context(tabs.compactMap { tab in tab.url.map { (tab.displayTitle, $0) } })
        let listMax = max(Tokens.rowHeight, maxHeight - Tokens.headerHeight - Tokens.footerHeight - OrivOutline.enhanced)
        VStack(spacing: .zero) {
            header(count: tabs.count, allPrivate: allPrivate(tabs))
            list(tabs, context: context).frame(height: min(listHeight > 0 ? listHeight : estimatedListHeight(tabs.count), listMax))
            divider
            footer
        }
        .frame(width: width)
        .clipShape(shape)
        .orivV3Glass(OrivMacV3.Popover.glassFill(mode), in: shape)
        .orivV3Shadow(OrivMacV3.Popover.elevation(mode))
        .environment(\.v3AppearanceMode, mode)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(mode == .private ? "Private tab switcher" : "Tab switcher")
        .onAppear { announceSelection(in: tabs, context: context) }
        .onChange(of: model.index) { _, _ in announceSelection(in: self.tabs, context: context) }
    }

    /// The list's height before it's measured, so the first frame doesn't open collapsed.
    private func estimatedListHeight(_ count: Int) -> CGFloat {
        CGFloat(count) * Tokens.rowHeight + CGFloat(max(0, count - 1)) * OrivMacV3.SidebarLayout.tabRowGap
            + OrivMacV3.CommandBar.listPadding
    }

    private func header(count: Int, allPrivate: Bool) -> some View {
        HStack(spacing: OrivSpacing.xs) {
            if allPrivate {
                Image(systemName: "eyeglasses").font(OrivMacV3.Typography.sectionLabel).accessibilityHidden(true)
            }
            Text("Recent tabs")
                .font(OrivMacV3.Typography.sectionLabel)
                .tracking(OrivMacV3.Typography.labelTracking)
            Spacer(minLength: .zero)
            Text("\(count)").font(OrivMacV3.Typography.sectionCount).monospacedDigit()
        }
        .foregroundStyle(OrivMacV3.Suggestions.headerInk(mode, increasedContrast: increasedContrast))
        .padding(.horizontal, OrivSpacing.large)
        .padding(.top, Tokens.headerPaddingTop)
        .padding(.bottom, Tokens.headerPaddingBottom)
        .frame(minHeight: Tokens.headerHeight)
        .accessibilityHidden(true)
    }

    private func list(_ tabs: [BrowserTab], context: URLDisplay.Context) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: OrivMacV3.SidebarLayout.tabRowGap) {
                    let allPrivate = allPrivate(tabs)
                    ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                        row(tab, index: index, count: tabs.count, context: context, allPrivate: allPrivate)
                            .id(tab.id)
                    }
                }
                .padding(.horizontal, OrivMacV3.CommandBar.listPadding)
                .padding(.bottom, OrivMacV3.CommandBar.listPadding)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onAppear { if let id = model.selectedID { reader.scrollTo(id) } }
            .onChange(of: model.selectedID) { _, id in
                // Rapid Tab presses must stay instant, so the list jumps rather than glides.
                if let id { var t = Transaction(); t.disablesAnimations = true; withTransaction(t) { reader.scrollTo(id) } }
            }
        }
    }

    private func row(_ tab: BrowserTab, index: Int, count: Int, context: URLDisplay.Context, allPrivate: Bool) -> some View {
        let selected = tab.id == model.selectedID
        let title = tab.displayTitle
        let subtitle = tab.url == nil ? nil : secondaryLine(title: title, url: tab.url, in: context)
        return Button { model.commit(in: session, to: tab.id) } label: {
            HStack(spacing: OrivMacV3.ToolbarLayout.suggestionRowGap) {
                // The sidebar's fallback tile, so monograms sit on the panel's glass and selection colours.
                SiteIdentity(url: tab.url, size: OrivMacV3.ToolbarLayout.suggestionIconSize,
                             isPrivate: tab.isPrivate, isSelected: selected, sidebarIcon: true,
                             sidebarSelectedInk: selected ? OrivMacV3.Suggestions.selectedTitleInk(mode) : nil,
                             sidebarMode: mode)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: OrivMacV3.ToolbarLayout.suggestionTextGap) {
                    Text(title)
                        .font(selected ? OrivMacV3.Typography.sidebarRowActive : OrivMacV3.Typography.sidebarRow)
                        .foregroundStyle(selected ? OrivMacV3.Suggestions.selectedTitleInk(mode) : OrivMacV3.Ink.primary(mode))
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        .truncationMode(.tail)
                    if let subtitle {
                        Text(subtitle)
                            .font(OrivMacV3.Typography.suggestionURL)
                            .foregroundStyle(selected ? OrivMacV3.Suggestions.selectedURLInk(mode)
                                             : OrivMacV3.Ink.secondary(mode, increasedContrast: increasedContrast))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if hasBadges(tab, index: index, allPrivate: allPrivate) {
                    badges(tab, index: index, selected: selected, allPrivate: allPrivate)
                }
            }
            .padding(.horizontal, OrivMacV3.ToolbarLayout.suggestionRowPaddingHorizontal)
            .frame(minHeight: Tokens.rowHeight, maxHeight: typeSize.isAccessibilitySize ? nil : Tokens.rowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(SuggestionRowBackground(mode: mode, selected: selected, hovered: hoveredID == tab.id, solid: solid,
                                              increasedContrast: increasedContrast))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hoveredID = tab.id } else if hoveredID == tab.id { hoveredID = nil }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(tab, index: index, count: count, subtitle: subtitle))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private func hasBadges(_ tab: BrowserTab, index: Int, allPrivate: Bool) -> Bool {
        index == 0 || tab.isPinned || (tab.isPrivate && !allPrivate) || mediaSymbol(tab) != nil
    }

    private func badges(_ tab: BrowserTab, index: Int, selected: Bool, allPrivate: Bool) -> some View {
        HStack(spacing: OrivMacV3.ToolbarLayout.suggestionChipGap) {
            if let media = mediaSymbol(tab) {
                Image(systemName: media).font(Tokens.badgeSymbolFont)
                    .foregroundStyle(selected ? OrivMacV3.Suggestions.selectedTitleInk(mode) : OrivMacV3.Sidebar.audioInk(mode))
            }
            if tab.isPinned {
                Image(systemName: "pin.fill").font(Tokens.pinSymbolFont)
                    .foregroundStyle(selected ? OrivMacV3.Suggestions.selectedURLInk(mode)
                                     : OrivMacV3.Ink.tertiary(mode, increasedContrast: increasedContrast))
            }
            // When every tab is private the mark would only repeat itself.
            if tab.isPrivate, !allPrivate {
                Image(systemName: "eyeglasses").font(Tokens.badgeSymbolFont)
                    .foregroundStyle(selected ? OrivMacV3.Suggestions.selectedTitleInk(mode)
                                     : OrivMacV3.Semantic.privateAccent(mode, increasedContrast: increasedContrast))
            }
            if index == 0 {
                Text("Current")
                    .font(OrivMacV3.Typography.shortcutHint)
                    .foregroundStyle(selected ? OrivMacV3.Suggestions.selectedURLInk(mode)
                                     : OrivMacV3.Suggestions.enginePillInk(mode, increasedContrast: increasedContrast))
                    .padding(.horizontal, Tokens.currentPillPaddingHorizontal)
                    .padding(.vertical, Tokens.currentPillPaddingVertical)
                    .background(OrivMacV3.Suggestions.enginePillFill(mode, selected: selected, solid: solid), in: Capsule())
                    .fixedSize()
            }
        }
        .accessibilityHidden(true)
    }

    private func mediaSymbol(_ tab: BrowserTab) -> String? {
        if tab.mediaSuspended { return "pause.circle" }
        if tab.isAudioMuted { return "speaker.slash.fill" }
        return tab.isPlayingAudio ? "speaker.wave.2.fill" : nil
    }

    private var footer: some View {
        HStack(spacing: OrivMacV3.StartLayout.footerCompactGap) {
            hint("⌃", "Release to switch")
            if width >= Tokens.compactWidth { hint("⇥", "Next") }
            Spacer(minLength: .zero)
            hint("esc", "Cancel")
        }
        .padding(.horizontal, OrivSpacing.large)
        .frame(minHeight: Tokens.footerHeight, maxHeight: typeSize.isAccessibilitySize ? nil : Tokens.footerHeight)
        .background(OrivMacV3.CommandBar.footerFill(mode, solid: solid))
        .accessibilityHidden(true)
    }

    private func hint(_ key: String, _ label: String) -> some View {
        PanelFooterHint(key: key, label: label, mode: mode, solid: solid, increasedContrast: increasedContrast)
    }

    private func accessibilityText(_ tab: BrowserTab, index: Int, count: Int, subtitle: String?) -> String {
        var parts = [tab.displayTitle]
        if let host = tab.url?.host() ?? subtitle { parts.append(host) }
        if index == 0 { parts.append("Current") }
        if tab.isPinned { parts.append("Pinned") }
        if tab.isPrivate { parts.append("Private") }
        if tab.isPlayingAudio { parts.append("Playing audio") }
        parts.append("\(index + 1) of \(count)")
        return parts.joined(separator: ", ")
    }

    private func announceSelection(in tabs: [BrowserTab], context: URLDisplay.Context) {
        guard let index = tabs.firstIndex(where: { $0.id == model.selectedID }) else { return }
        let tab = tabs[index]
        let subtitle = tab.url == nil ? nil : secondaryLine(title: tab.displayTitle, url: tab.url, in: context)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: accessibilityText(tab, index: index, count: tabs.count, subtitle: subtitle),
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
