import SwiftUI

/// The × at the trailing end of a page bar or card.
struct PageBarClose {
    let label: String
    var help: String? = nil
    let identifier: String
    let action: () -> Void
}

struct PageBarCloseButton: View {
    @Environment(\.browserTheme) private var theme
    let close: PageBarClose

    var body: some View {
        #if os(macOS)
        ToolbarButton(label: close.label, symbol: "xmark", help: close.help, identifier: close.identifier, action: close.action)
        #else
        Button(action: close.action) {
            Image(systemName: "xmark").foregroundStyle(theme.textSecondary)
                .frame(width: OrivTarget.touch.width, height: OrivTarget.touch.height).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(close.label).accessibilityIdentifier(close.identifier)
        #endif
    }
}

/// The top line of a card over a page: what it is, what it's doing, and how to close it.
struct PageCardHeader<Accessory: View>: View {
    @Environment(\.browserTheme) private var theme
    let title: String
    var subtitle: String? = nil
    var symbol: String? = nil
    /// Shows a spinner in the symbol's place.
    var busy = false
    var close: PageBarClose? = nil
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        HStack(spacing: OrivSpacing.small) {
            if busy || symbol != nil {
                Group {
                    if busy { ProgressView().controlSize(.small) }
                    else if let symbol { Image(systemName: symbol).foregroundStyle(theme.textSecondary) }
                }
                .frame(minWidth: OrivSpacing.large).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: .zero) {
                Text(title).font(OrivType.headline).monospacedDigit().foregroundStyle(theme.text)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle { Text(subtitle).font(OrivType.caption).foregroundStyle(theme.textSecondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            accessory()
            if let close { PageBarCloseButton(close: close) }
        }
        // The × is lined up by its glyph, not by its target.
        .padding(.trailing, close == nil ? .zero : -Self.closeOverhang)
    }

    #if os(macOS)
    private static var closeOverhang: CGFloat { OrivSpacing.xs + OrivSpacing.xxs }
    #else
    private static var closeOverhang: CGFloat { OrivSpacing.small }
    #endif
}

extension PageCardHeader where Accessory == EmptyView {
    init(title: String, subtitle: String? = nil, symbol: String? = nil, busy: Bool = false, close: PageBarClose? = nil) {
        self.init(title: title, subtitle: subtitle, symbol: symbol, busy: busy, close: close) { EmptyView() }
    }
}
