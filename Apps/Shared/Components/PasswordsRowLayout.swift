import OrivDesign
import SwiftUI

/// How a login looks in every list. AutoFill compiles this file too, so it knows nothing about the
/// browser, its theme or the vault: the caller brings the icon and the inks.
struct PasswordsRowLayout<Icon: View, Below: View, Accessory: View>: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let title: String
    /// The user name, or a warning when there's a symbol.
    let detail: String
    var symbol: (name: String, ink: Color)? = nil
    var emphasized = false
    var alignment = VerticalAlignment.center
    let titleInk: AnyShapeStyle
    let detailInk: AnyShapeStyle
    @ViewBuilder let icon: () -> Icon
    /// Under the detail, such as a verification code.
    @ViewBuilder let below: () -> Below
    /// A quiet mark at the trailing end. Buttons go beside the row, not in it.
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        HStack(alignment: alignment, spacing: OrivSpacing.medium) {
            icon()
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                Text(title).font(emphasized ? OrivType.bodyEmphasized : OrivType.body).foregroundStyle(titleInk)
                    .lineLimit(textSize.isAccessibilitySize ? 2 : 1)
                HStack(alignment: .firstTextBaseline, spacing: OrivSpacing.xxs) {
                    if let symbol { Image(systemName: symbol.name).foregroundStyle(symbol.ink).accessibilityHidden(true) }
                    Text(detail).foregroundStyle(detailInk).lineLimit(detailLines).truncationMode(.middle)
                }
                .font(detailFont)
                below()
            }
            #if os(iOS)
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            #endif
            Spacer(minLength: .zero)
            accessory()
        }
        #if os(iOS)
        .frame(minHeight: 44) // oriv:raw-metric The touch target, which AutoFill has no token for.
        #endif
    }

    #if os(macOS)
    private var detailFont: Font { OrivType.caption }
    private var detailLines: Int? { 1 }
    #else
    private var detailFont: Font { OrivType.detail }
    /// A user name is cut in its middle. A warning has to be readable.
    private var detailLines: Int? { symbol == nil ? 1 : nil }
    #endif
}
