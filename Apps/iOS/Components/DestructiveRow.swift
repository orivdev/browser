import SwiftUI

/// A destructive action inside a grouped list: plain red words across the whole row. A bordered
/// button there would draw a second card inside the card.
struct DestructiveRow: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.isEnabled) private var enabled
    let title: String
    var symbol: String? = nil
    let action: () -> Void

    var body: some View {
        Button(role: .destructive, action: action) {
            Group {
                if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
            }
            .foregroundStyle(enabled ? theme.danger : theme.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
    }
}
