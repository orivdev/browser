import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Read-only, selectable monospaced text for page source. A native text view keeps
/// pages of several megabytes responsive, which SwiftUI `Text` doesn't.
struct PageSourceText: View {
    let text: String

    var body: some View {
        Representable(text: text)
            .accessibilityLabel("Page source")
    }

    #if os(macOS)
    private struct Representable: NSViewRepresentable {
        let text: String
        func makeNSView(context: Context) -> NSScrollView {
            let scroll = NSTextView.scrollableTextView()
            if let view = scroll.documentView as? NSTextView {
                view.isEditable = false
                view.isSelectable = true
                view.isRichText = false
                view.usesFindBar = true
                view.isIncrementalSearchingEnabled = true
                view.drawsBackground = false
                view.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize + 1, weight: .regular)
                view.textContainerInset = NSSize(width: 4, height: 6)
            }
            scroll.drawsBackground = false
            return scroll
        }
        func updateNSView(_ scroll: NSScrollView, context: Context) {
            guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
            view.string = text
        }
    }
    #else
    private struct Representable: UIViewRepresentable {
        let text: String
        func makeUIView(context: Context) -> UITextView {
            let view = UITextView()
            view.isEditable = false
            view.isSelectable = true
            view.isFindInteractionEnabled = true
            view.backgroundColor = .clear
            view.font = .monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .regular)
            view.adjustsFontForContentSizeCategory = true
            view.autocorrectionType = .no
            view.dataDetectorTypes = []
            return view
        }
        func updateUIView(_ view: UITextView, context: Context) {
            guard view.text != text else { return }
            view.text = text
        }
    }
    #endif
}
