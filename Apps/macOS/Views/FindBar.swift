import BrowserEngine
import SwiftUI

/// Find in Page. It floats over the page, so opening and closing it never moves the page.
struct FindBar: View {
    @Environment(\.browserTheme) private var theme
    let page: BrowserTab?
    @Binding var text: String
    @Binding var caseSensitive: Bool
    let isShown: Bool
    let focused: FocusState<Bool>.Binding
    let mode: OrivMacV3.AppearanceMode
    /// Searches onwards, or backwards.
    let search: (Bool) -> Void
    let close: () -> Void

    var body: some View {
        PageToolBar(mode: mode, kind: .row(startsWithField: true),
                    close: PageBarClose(label: "Close find bar", help: "Close Find Bar (Esc)", identifier: "closeFindButton", action: close)) {
            OrivSearchField(text: $text, focused: focused.wrappedValue, focus: focused,
                            clearLabel: "Clear find query", onClear: { page?.clearFind() }) {
                TextField("Find in page", text: $text)
                    .accessibilityIdentifier("findField")
                    .foregroundStyle(theme.text)
                    .focused(focused)
                    // Return finds the next match and Shift-Return the previous one.
                    .onKeyPress(.return, phases: .down) { press in
                        search(press.modifiers.contains(.shift))
                        return .handled
                    }
                    .onSubmit { search(false) }
                    .onExitCommand(perform: close)
            }
            if let status = findStatus {
                Text(status.text).font(OrivType.caption).monospacedDigit()
                    .foregroundStyle(theme.textSecondary).fixedSize()
                    .accessibilityLabel(status.spoken)
                    .browserGeometryMarker("browserFindStatus")
            }
            Toggle("Match case", isOn: $caseSensitive).toggleStyle(.checkbox)
            ToolbarButton(label: "Find previous", symbol: "chevron.up", help: "Find Previous (⇧⌘G)", identifier: "findPreviousButton") { search(true) }
                .disabled(text.isEmpty)
            ToolbarButton(label: "Find next", symbol: "chevron.down", help: "Find Next (⌘G)", identifier: "findNextButton") { search(false) }
                .disabled(text.isEmpty)
        }
        // Matches update as you type, as in Safari, Chrome and Firefox.
        .onChange(of: text) { _, _ in if isShown { search(false) } }
        .onChange(of: caseSensitive) { _, _ in if isShown { search(false) } }
        .browserGeometryMarker("browserFindBarGeometry")
    }

    /// "3 of 12" once the page has been searched; "No matches" when nothing matched.
    private var findStatus: (text: String, spoken: String)? {
        guard !text.isEmpty, let page, let found = page.findResult else { return nil }
        guard found else { return ("No matches", "No matches") }
        guard let count = page.findMatchCount else { return nil }
        let total = count > PageFind.maxCount ? "\(PageFind.maxCount)+" : "\(count)"
        guard let index = page.findMatchIndex else { return (total, "\(total) matches") }
        return ("\(index + 1) of \(total)", "Match \(index + 1) of \(total)")
    }
}
