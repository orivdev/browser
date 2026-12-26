import BrowserEngine
import SwiftUI
import UIKit

struct MobilePageSource: View {
    @Environment(\.browserTheme) private var theme
    /// Its own, because the controller lets go of the source before the sheet has slid away.
    @State private var source: PageSource?

    init(source: PageSource?) { _source = State(initialValue: source) }

    var body: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            PageSourceText(text: source?.markup ?? "")
            Text("The page as it is now, including changes made by its scripts."
                 + (source?.isTruncated == true ? " It’s too long to show in full, so the end is left out." : ""))
                .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                .padding(.horizontal)
        }
        .navigationTitle("Page source").navigationBarTitleDisplayMode(.inline)
        .modifier(MobileSheetDone())
        .toolbar {
            ToolbarItem(placement: .bottomBar) {
                OrivCopyButton(name: "Copy page source", role: .link, announcement: "Page source copied") {
                    UIPasteboard.general.string = source?.markup
                    return true
                }
                .accessibilityIdentifier("copyPageSource")
            }
        }
    }
}
