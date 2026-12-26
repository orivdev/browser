import SwiftUI

extension EnvironmentValues {
    /// Closes the whole sheet, however many screens deep the person is.
    @Entry var closeSheet: (@MainActor () -> Void)?
}

/// Done at the top right of a screen in a sheet: one tap back to the page. Inside a pushed screen
/// `dismiss` alone would only go back one.
struct MobileSheetDone: ViewModifier {
    @Environment(\.closeSheet) private var closeSheet
    @Environment(\.dismiss) private var dismiss
    var identifier = "sheetDone"

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { if let closeSheet { closeSheet() } else { dismiss() } }.accessibilityIdentifier(identifier)
            }
        }
    }
}
