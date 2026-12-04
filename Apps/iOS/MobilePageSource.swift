import BrowserEngine
import SwiftUI
import UIKit

struct MobilePageSource: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let source: PageSource

    var body: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            PageSourceText(text: source.markup)
            Text("The page as it is now, including changes made by its scripts."
                 + (source.isTruncated ? " It’s too long to show in full, so the end is left out." : ""))
                .font(OrivType.caption).foregroundStyle(theme.secondaryText)
                .padding(.horizontal)
        }
        .navigationTitle("Page Source").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Copy") { UIPasteboard.general.string = source.markup }
            }
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }
}
