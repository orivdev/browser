import BrowserCore
import BrowserEngine
import SwiftUI

/// A link opened over the page it's on: its live page in a card, with the page it came from dimmed
/// around it. It isn't a tab yet. ⌘O keeps it as one; Escape or a click outside closes it.
struct LinkPreviewPanel<Find: View>: View {
    private typealias Metrics = OrivMacV3.LinkPreview

    let tab: BrowserTab
    let controller: BrowserController
    let mode: OrivMacV3.AppearanceMode
    let increasedContrast: Bool
    /// The toolbar's height over the page. The card starts below it.
    let topInset: CGFloat
    let canSplit: Bool
    let onEscape: () -> Bool
    @ViewBuilder let findBar: Find

    @Environment(\.browserReduceMotion) private var reduceMotion

    private var session: BrowserSession { controller.session }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: OrivMacV3.Radius.pageCard, style: .continuous) }

    var body: some View {
        GeometryReader { proxy in
            let width = Metrics.width(page: proxy.size.width)
            ZStack(alignment: .top) {
                OrivMacV3.CommandBar.scrim(mode, increasedContrast: increasedContrast)
                    .overlay { AddressScrimHitArea { controller.requestClosePreview() } }
                card(width: width)
                    .frame(width: width, height: max(0, proxy.size.height - topInset - Metrics.topMargin - Metrics.bottomMargin))
                    .padding(.top, topInset + Metrics.topMargin)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        // It fades in, and goes at once: its page is closed or already showing as a tab.
        .transition(.asymmetric(insertion: .opacity, removal: .identity))
    }

    private func card(width: CGFloat) -> some View {
        VStack(spacing: .zero) {
            header(labelled: width >= Metrics.labelledHeaderWidth)
                .frame(height: Metrics.headerHeight)
                .overlay(alignment: .bottom) { SinglePageProgress(tab: tab, mode: mode, reduceMotion: reduceMotion) }
            page
        }
        .background {
            // A click between the header's buttons stays in the card.
            OrivMacV3.Card.fill(mode).overlay { AddressScrimHitArea {} }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(increasedContrast ? OrivMacV3.Card.rimIncreasedContrast(mode) : OrivMacV3.Popover.border(mode),
                               lineWidth: increasedContrast ? OrivOutline.enhanced : OrivOutline.hairline)
                .allowsHitTesting(false)
        }
        .orivV3Shadow(OrivMacV3.Popover.elevation(mode))
        .browserGeometryMarker("linkPreviewGeometry")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Link preview, \(tab.displayTitle)")
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { controller.requestClosePreview() }
    }

    private func header(labelled: Bool) -> some View {
        HStack(spacing: OrivSpacing.xs) {
            ToolbarButton(label: "Close preview", symbol: "xmark", help: "Close preview (Esc)", identifier: "closePreviewButton") {
                controller.requestClosePreview()
            }
            if tab.canGoBack {
                ToolbarButton(label: "Go back in preview", symbol: "chevron.backward", help: "Go back (⌘[)", identifier: "previewBackButton") {
                    tab.goBack()
                }
            }
            SinglePageAddress(tab: tab, mode: mode, increasedContrast: increasedContrast).frame(maxWidth: .infinity, alignment: .leading)
            if canSplit {
                ToolbarButton(label: "Open preview in Split View", symbol: "rectangle.split.2x1", help: "Open in Split View",
                              identifier: "splitPreviewButton") { controller.splitPreview() }
            }
            if labelled {
                Button { controller.keepPreview() } label: {
                    PanelFooterHint(key: "⌘O", label: "Open as Tab", mode: mode, solid: true, increasedContrast: increasedContrast)
                        .padding(.horizontal, OrivSpacing.small)
                        .frame(height: OrivTarget.macToolbar.height)
                }
                .buttonStyle(ToolbarButtonStyle())
                .accessibilityLabel("Open preview as tab")
                .accessibilityIdentifier("keepPreviewButton")
            } else {
                ToolbarButton(label: "Open preview as tab", symbol: "plus.square.on.square", help: "Open as Tab (⌘O)",
                              identifier: "keepPreviewButton") { controller.keepPreview() }
            }
        }
        .foregroundStyle(OrivMacV3.Ink.primary(mode))
        .padding(.horizontal, OrivSpacing.xs)
    }

    private var page: some View {
        SinglePageView(tab: tab, mode: mode, increasedContrast: increasedContrast, onEscape: onEscape,
                       fullscreenChanged: { controller.sidebar.fullscreen($0) },
                       showsPage: { [weak session, weak tab] in session?.linkPreview?.tab === tab }) { findBar }
    }
}
