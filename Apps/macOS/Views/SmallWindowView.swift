import BrowserCore
import BrowserEngine
import SwiftUI

/// What a small window shows: a header in its titlebar and the page.
struct SmallWindowView: View {
    let item: SmallWindow
    let titlebarHeight: CGFloat
    @Environment(\.browserTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.chromeContrastOverride) private var captureContrast
    @Environment(\.browserReduceMotion) private var reduceMotion
    @FocusState private var findFocused: Bool

    private var tab: BrowserTab { item.tab }
    private var increasedContrast: Bool { (captureContrast ?? systemContrast) == .increased }
    private var mode: OrivMacV3.AppearanceMode {
        OrivMacV3.AppearanceMode.resolve(theme: theme, colorScheme: colorScheme, isPrivateWindow: item.isPrivateSession)
    }

    var body: some View {
        VStack(spacing: .zero) {
            GeometryReader { proxy in header(labelled: proxy.size.width >= OrivMacV3.LinkPreview.labelledHeaderWidth) }
                // A hair taller than the titlebar, so the page starts below it.
                .frame(height: titlebarHeight + OrivOutline.hairline * 2)
                .background(OrivMacV3.Card.fill(mode))
                .overlay(alignment: .bottom) { SinglePageProgress(tab: tab, mode: mode, reduceMotion: reduceMotion) }
            SinglePageView(tab: tab, mode: mode, increasedContrast: increasedContrast, onEscape: { item.escape() },
                           fullscreenChanged: { _ in },
                           showsPage: { [weak item] in item.map { $0.controller.session.isWindowPage($0.tab) } ?? false }) { findBar }
                .orivNotice(Bindable(item.controller).smallWindowNotices[tab.id], over: tab.id)
        }
        .ignoresSafeArea()
        .background(OrivMacV3.Card.fill(mode), ignoresSafeAreaEdges: .all)
        .environment(\.v3AppearanceMode, mode)
        .environment(\.colorScheme, mode.isDark ? .dark : colorScheme)
        .onChange(of: item.controller.session.isWindowPage(tab)) { _, here in if !here { item.pageLeft() } }
        .onChange(of: tab.displayTitle) { _, title in item.window?.title = title }
        .onChange(of: item.findFocusRequest) { _, _ in findFocused = true }
    }

    private func header(labelled: Bool) -> some View {
        HStack(spacing: OrivSpacing.xs) {
            if tab.canGoBack {
                ToolbarButton(label: "Go back", symbol: "chevron.backward", help: "Back (⌘[)", identifier: "smallWindowBack") { tab.goBack() }
            }
            SinglePageAddress(tab: tab, mode: mode, increasedContrast: increasedContrast)
                .frame(maxWidth: .infinity, alignment: .leading)
            if item.isPrivateSession, labelled {
                Text("Private").font(OrivMacV3.Typography.detailSemibold).foregroundStyle(theme.private)
                    .fixedSize().help(source).accessibilityLabel(source)
            }
            if item.controller.downloads.indicator != .idle {
                ToolbarDownloadsButton(indicator: item.controller.downloads.indicator) { item.showDownloads() }
            }
            destinations
            Button { item.keep() } label: {
                if labelled {
                    PanelFooterHint(key: "⌘O", label: "Open as Tab", mode: mode, solid: true, increasedContrast: increasedContrast)
                        .padding(.horizontal, OrivSpacing.small).frame(height: OrivTarget.macToolbar.height)
                } else {
                    Image(systemName: "plus.square.on.square").font(OrivIcon.toolbarFont)
                        .frame(width: OrivTarget.macToolbar.width, height: OrivTarget.macToolbar.height)
                }
            }
            .buttonStyle(ToolbarButtonStyle())
            .help(item.isPrivateSession ? "Open in a Full Private Window (⌘O)" : "Open as Tab (⌘O)")
            .accessibilityLabel(item.isPrivateSession ? "Open in a full private window" : "Open as a tab")
            .accessibilityIdentifier("smallWindowKeep")
        }
        .foregroundStyle(OrivMacV3.Ink.primary(mode))
        .padding(.leading, OrivMacV3.SmallWindow.windowButtonsWidth)
        .padding(.trailing, OrivSpacing.xs)
        .frame(maxHeight: .infinity)
        .browserGeometryMarker("smallWindowHeader")
    }

    private var source: String { item.sourceName.map { "Private page, opened from \($0)" } ?? "Private page" }

    /// Each profile is signed in to its own accounts, so the page opens again there.
    @ViewBuilder private var destinations: some View {
        if let profiles = item.owner?.profiles, item.isPrivateSession || profiles.available.count > 1 {
            Menu {
                Section("Open in profile") {
                    ForEach(profiles.available) { profile in
                        Button(profile.name) { item.owner?.open(item, in: profile) }
                    }
                }
            } label: {
                Image(systemName: "person.crop.circle").font(OrivIcon.toolbarFont)
                    .frame(width: OrivTarget.macToolbar.width, height: OrivTarget.macToolbar.height)
            }
            .menuStyle(.button).buttonStyle(ToolbarButtonStyle()).menuIndicator(.hidden).fixedSize()
            .help("Open in a Profile").accessibilityLabel("Open in a profile")
            .accessibilityIdentifier("smallWindowProfiles")
        }
    }

    @ViewBuilder private var findBar: some View {
        @Bindable var item = item
        if item.showsFind {
            FindBar(page: tab, text: $item.findText, caseSensitive: $item.findCaseSensitive, isShown: item.showsFind,
                    focused: $findFocused, mode: mode, search: { item.search(backwards: $0) }, close: { item.closeFind() })
                .padding(OrivSpacing.small)
                .onAppear { findFocused = true }
        }
    }
}
