import BrowserCore
import BrowserEngine
import SwiftUI

/// One live page outside the tab area, in a link preview or a small window, with its error states,
/// link addresses and password prompts.
struct SinglePageView<Find: View>: View {
    @Environment(\.browserTheme) private var theme
    let tab: BrowserTab
    let mode: OrivMacV3.AppearanceMode
    let increasedContrast: Bool
    let onEscape: () -> Bool
    let fullscreenChanged: (Bool) -> Void
    /// Whether the page still belongs here, rather than in a tab it has moved to.
    let showsPage: () -> Bool
    @ViewBuilder let findBar: Find

    var body: some View {
        ZStack {
            WebPageView(tab: tab, fullscreenChanged: fullscreenChanged, onEscape: onEscape,
                        takesFocus: true, showsPage: showsPage, emptyFill: OrivMacV3.Card.fill(mode))
            if tab.httpWarningURL != nil {
                HTTPFallbackView(tab: tab)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.canvas)
            }
            if let error = tab.errorMessage {
                PageErrorState(message: error, host: tab.url?.host, retry: tab.reload)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay { LinkAddressView(tab: tab, mode: mode, increasedContrast: increasedContrast) }
        .overlay(alignment: .topTrailing) {
            VStack(alignment: .trailing, spacing: .zero) {
                if let picker = tab.itemPicker {
                    PageItemPickerBar(tab: tab, picker: picker, mode: mode).padding(OrivSpacing.small)
                } else { findBar }
                if tab.itemPicker == nil, let translator = tab.translator, translator.showsBar {
                    PageTranslationBar(tab: tab, translator: translator, mode: mode).padding(OrivSpacing.small)
                }
                if let summary = tab.summary { PageSummaryCard(tab: tab, summary: summary, mode: mode).padding(OrivSpacing.small) }
                if let prompt = OrivPasswords.shared.prompt(for: tab.id) {
                    PasswordSavePromptView(prompt: prompt, passwords: .shared).padding(OrivSpacing.small)
                }
            }
        }
    }
}

/// Where a page outside the tab area is. The site always reads in full before the page's own title,
/// which could say anything.
struct SinglePageAddress: View {
    @Environment(\.browserTheme) private var theme
    let tab: BrowserTab
    let mode: OrivMacV3.AppearanceMode
    let increasedContrast: Bool

    var body: some View {
        let cue = ConnectionCue(tab, includeRecording: false)
        let site = tab.url.flatMap(URLDisplay.site) ?? tab.displayTitle
        return HStack(spacing: OrivSpacing.small) {
            SiteIdentity(url: tab.url, size: OrivMacV3.LinkPreview.siteIconSize, isPrivate: tab.isPrivate)
                .accessibilityHidden(true)
            HStack(spacing: OrivSpacing.xs) {
                if cue == .notSecure || cue == .mixedContent {
                    Image(systemName: cue.symbol).foregroundStyle(cue.color(theme)).help(cue.label)
                }
                Text(site).font(OrivMacV3.Typography.detailSemibold)
                    .lineLimit(1).truncationMode(.head)
            }
            .layoutPriority(1)
            if tab.displayTitle != site {
                Text(tab.displayTitle).font(OrivMacV3.Typography.detail)
                    .foregroundStyle(OrivMacV3.Ink.secondary(mode, increasedContrast: increasedContrast))
                    .lineLimit(1).truncationMode(.tail)
            }
        }
        .help(tab.url?.absoluteString ?? "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(site), \(cue.label)")
        .accessibilityIdentifier("previewAddress")
    }
}

/// The page's loading line. It reads the page's progress itself, so a step redraws only the line.
struct SinglePageProgress: View {
    @Environment(\.browserTheme) private var theme
    let tab: BrowserTab
    let mode: OrivMacV3.AppearanceMode
    let reduceMotion: Bool

    var body: some View {
        ProgressLine(page: tab.id, loading: tab.isLoading, progress: tab.progress,
                     stops: theme.isT3Code ? [.init(color: theme.accent, location: 0), .init(color: theme.accent, location: 1)]
                         : OrivMacV3.Address.progressStops(mode),
                     glow: nil, reduceMotion: reduceMotion)
            .frame(height: OrivMacV3.ToolbarLayout.progressHeight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading page")
            .accessibilityValue("\(Int(max(0, min(1, tab.progress)) * 100)) percent")
            .accessibilityHidden(!tab.isLoading)
            .allowsHitTesting(false)
    }
}
