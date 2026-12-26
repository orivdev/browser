import BrowserEngine
import SwiftUI
import UIKit

struct MobilePageSource: View {
    @Environment(\.browserTheme) private var theme
    /// Its own, because the controller lets go of the source before the sheet has slid away.
    @State private var copy: PageSource?
    private let isOpen: (UUID) -> Bool

    init(source: PageSource?, isOpen: @escaping (UUID) -> Bool = { _ in true }) {
        _copy = State(initialValue: source)
        self.isOpen = isOpen
    }

    /// Nothing of a closed tab stays on screen, not even while the sheet slides away.
    private var source: PageSource? { copy.flatMap { $0.tab.map(isOpen) == false ? nil : $0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            PageSourceText(text: source?.markup ?? "")
            Text("The page as it is now, including changes made by its scripts."
                 + (source?.isTruncated == true ? " It’s too long to show in full, so the end is left out." : ""))
                .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                .padding(.horizontal)
        }
        .onChange(of: source == nil) { _, gone in if gone { copy = nil } }
        .navigationTitle("Page source").navigationBarTitleDisplayMode(.inline)
        .modifier(MobileSheetDone())
        .toolbar {
            ToolbarItem(placement: .bottomBar) {
                OrivCopyButton(name: "Copy page source", role: .link, announcement: "Page source copied") {
                    guard let source else { return false }
                    UIPasteboard.general.string = source.markup
                    return true
                }
                .accessibilityIdentifier("copyPageSource")
            }
        }
    }
}
