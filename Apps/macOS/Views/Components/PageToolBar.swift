import BrowserEngine
import SwiftUI

/// The one container for controls that float over a page: Find, Translate, Hide Part and Summary.
struct PageToolBar<Content: View>: View {
    enum Kind {
        /// One row of controls. `startsWithField` tucks a search field closer to the edge.
        case row(startsWithField: Bool = false)
        /// A narrow card that grows downwards, with a `PageCardHeader` at its top.
        case card
    }

    let mode: OrivMacV3.AppearanceMode
    var kind = Kind.row()
    /// A row's × at its trailing end. A card's belongs to its header. Hide Part ends with Done instead,
    /// because the person's choices are kept.
    var close: PageBarClose? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        inside.modifier(PageToolBarSurface(mode: mode))
            // From a button inside the bar. From the page, Esc arrives through `closePageBar()`.
            .onExitCommand(perform: close?.action)
    }

    @ViewBuilder private var inside: some View {
        switch kind {
        case .row(let startsWithField):
            HStack(spacing: OrivSpacing.small) {
                content()
                if let close { PageBarCloseButton(close: close) }
            }
            .padding(.leading, startsWithField ? OrivSpacing.small : OrivSpacing.medium)
            .padding(.trailing, OrivSpacing.xs + OrivSpacing.xxs)
            .padding(.vertical, OrivSpacing.xs)
            // oriv:raw-metric One size for every row over a page.
            .frame(maxWidth: 520, minHeight: 40)
        case .card:
            VStack(alignment: .leading, spacing: OrivSpacing.small) { content() }
                .padding(.horizontal, OrivSpacing.medium)
                .padding(.top, OrivSpacing.xs).padding(.bottom, OrivSpacing.medium)
                // oriv:raw-metric Leaves the page readable beside it.
                .frame(maxWidth: 380)
        }
    }
}

private struct PageToolBarSurface: ViewModifier {
    @Environment(\.browserTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.chromeReduceTransparencyOverride) private var captureReduceTransparency
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.chromeContrastOverride) private var captureContrast
    let mode: OrivMacV3.AppearanceMode

    func body(content: Content) -> some View {
        let increased = (captureContrast ?? systemContrast) == .increased
        Group {
            if reduceTransparency || captureReduceTransparency || increased || theme.isT3Code {
                let shape = RoundedRectangle(cornerRadius: OrivRadius.panel)
                content.background(theme.surface, in: shape)
                    .overlay {
                        shape.strokeBorder(increased ? theme.separatorStrong : theme.separator,
                                           lineWidth: increased ? OrivOutline.enhanced : OrivOutline.hairline)
                    }
            } else {
                content.modifier(BrowserGlass(radius: OrivRadius.panel))
            }
        }
        .orivV3Shadow(OrivMacV3.Popover.elevation(mode))
    }
}

extension BrowserTab {
    /// Esc closes one of the bars over the page: finishes hiding parts, then Translate, then Summary.
    /// Find belongs to its window, which closes it itself. Returns whether there was anything to close.
    func closePageBar() -> Bool {
        if let itemPicker { itemPicker.finish() }
        else if let translator, translator.showsBar { PageTranslationBar.close(translator, on: self) }
        else if summary != nil { closeSummary() }
        else { return false }
        return true
    }
}
