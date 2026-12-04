import AppKit
import BrowserEngine
import SwiftUI

struct PageSourceView: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let source: PageSource

    var body: some View {
        OrivSheet(title: "Page Source", subtitle: source.url.absoluteString, size: .large, height: 650) {
            PageSourceText(text: source.markup)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text(PageSourceView.note(source)).font(OrivType.caption).foregroundStyle(theme.secondaryText)
        } actions: {
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(source.markup, forType: .string)
            }.orivButton(.secondary)
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
    }

    static func note(_ source: PageSource) -> String {
        "The page as it is now, including changes made by its scripts."
            + (source.isTruncated ? " It’s too long to show in full, so the end is left out." : "")
            + " Use ⌘F to find text."
    }
}
