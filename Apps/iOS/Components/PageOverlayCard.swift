import SwiftUI

/// The one card that sits over the page, above the browser bar.
struct PageOverlayCard<Accessory: View, Content: View>: View {
    let title: String
    var subtitle: String? = nil
    var symbol: String? = nil
    var busy = false
    var close: PageBarClose? = nil
    /// Beside the title, such as Stop, or Done where there is no ×.
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            PageCardHeader(title: title, subtitle: subtitle, symbol: symbol, busy: busy, close: close, accessory: accessory)
            content()
        }
        .padding(.horizontal, OrivSpacing.large)
        // The ×'s target already leaves room above its glyph.
        .padding(.top, close == nil ? OrivSpacing.large : OrivSpacing.xs)
        .padding(.bottom, OrivSpacing.large)
        .modifier(OrivMaterial.overlay())
        .padding(.horizontal, OrivSpacing.medium)
    }
}

extension PageOverlayCard where Accessory == EmptyView {
    init(title: String, subtitle: String? = nil, symbol: String? = nil, busy: Bool = false, close: PageBarClose? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, subtitle: subtitle, symbol: symbol, busy: busy, close: close,
                  accessory: { EmptyView() }, content: content)
    }
}
