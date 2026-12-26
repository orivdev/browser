import OrivVault
import SwiftUI

/// A login in Oriv's own lists. AutoFill draws the same row from `PasswordsRowLayout`.
struct PasswordsRow<Below: View, Accessory: View>: View {
    @Environment(\.browserTheme) private var theme
    let entry: VaultEntry
    /// iPhone lists draw their own selection.
    var selected = false
    var hovered = false
    /// Replaces the user name line, for example with a security warning.
    var detail: String? = nil
    var detailSymbol: (String, Color)? = nil
    @ViewBuilder let below: () -> Below
    @ViewBuilder let accessory: () -> Accessory

    private var hasBelow: Bool { Below.self != EmptyView.self }

    var body: some View {
        let row = PasswordsRowLayout(title: entry.displayTitle, detail: detail ?? entry.subtitle,
                                     symbol: detailSymbol.map { (name: $0.0, ink: $0.1) }, emphasized: selected,
                                     alignment: hasBelow ? .top : .center,
                                     titleInk: AnyShapeStyle(theme.text), detailInk: AnyShapeStyle(theme.textSecondary)) {
            PasswordsItemIcon(entry: entry, size: Self.iconSize, selected: selected)
        } below: { below() } accessory: { accessory() }
            #if os(macOS)
            .modifier(PasswordsRowSurface(selected: selected, hovered: hovered, hasBelow: hasBelow))
            #endif
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        if hasBelow {
            row
        } else {
            row.accessibilityLabel([entry.displayTitle, entry.subtitle, detail].compactMap(\.self).joined(separator: ", "))
        }
    }

    #if os(macOS)
    private static var iconSize: CGFloat { 28 }
    #else
    private static var iconSize: CGFloat { OrivSpacing.xxl }
    #endif
}

extension PasswordsRow where Accessory == EmptyView {
    init(entry: VaultEntry, selected: Bool = false, hovered: Bool = false, detail: String? = nil,
         detailSymbol: (String, Color)? = nil, @ViewBuilder below: @escaping () -> Below) {
        self.init(entry: entry, selected: selected, hovered: hovered, detail: detail, detailSymbol: detailSymbol,
                  below: below, accessory: { EmptyView() })
    }
}

extension PasswordsRow where Below == EmptyView, Accessory == EmptyView {
    init(entry: VaultEntry, selected: Bool = false, hovered: Bool = false, detail: String? = nil,
         detailSymbol: (String, Color)? = nil) {
        self.init(entry: entry, selected: selected, hovered: hovered, detail: detail, detailSymbol: detailSymbol,
                  below: { EmptyView() }, accessory: { EmptyView() })
    }
}

#if os(macOS)
/// The room, hover and selection of a login's row in a Mac list.
struct PasswordsRowSurface: ViewModifier {
    @Environment(\.browserTheme) private var theme
    let selected: Bool
    var hovered = false
    /// What's below the text brings its own room.
    var hasBelow = false

    func body(content: Content) -> some View {
        content
            .padding(.top, OrivSpacing.xs)
            .padding(.bottom, hasBelow ? .zero : OrivSpacing.xs)
            .padding(.horizontal, OrivSpacing.small)
            .background(hovered && !selected ? theme.fillHover : .clear, in: RoundedRectangle(cornerRadius: OrivRadius.control))
            .modifier(ListSelection(selected: selected))
    }
}
#endif
