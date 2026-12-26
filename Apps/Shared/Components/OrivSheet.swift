import SwiftUI

struct OrivSheetHeader: View {
    @Environment(\.browserTheme) private var theme
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.xs) {
            Text(title).font(OrivType.title).accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle).font(OrivType.body).foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct OrivSheet<Content: View, Actions: View>: View {
    enum Size: CGFloat { case small = 420, medium = 560, large = 760 }

    let title: String
    var subtitle: String? = nil
    var size: Size = .medium
    var height: CGFloat? = nil
    var busy = false
    var error: String? = nil
    @ViewBuilder let content: () -> Content
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.large) {
            OrivSheetHeader(title: title, subtitle: subtitle)
            content()
            if let error {
                OrivErrorLabel(error)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: OrivSpacing.small) {
                    if busy { ProgressView().controlSize(.small).accessibilityLabel("In progress") }
                    actions()
                }.frame(maxWidth: .infinity, alignment: .trailing)
                VStack(alignment: .trailing, spacing: OrivSpacing.small) {
                    if busy { ProgressView().accessibilityLabel("In progress") }
                    actions()
                }.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .modifier(OrivMaterial.sheet)
        #if os(macOS)
        .padding(OrivLayout.sheetPadding)
        .frame(width: size.rawValue, height: height)
        #else
        .padding(OrivSpacing.xl)
        #endif
    }
}

struct OrivSheetCancel: View {
    var isDefault = false
    let action: () -> Void

    @ViewBuilder var body: some View {
        let button = Button("Cancel", role: .cancel, action: action)
            .orivButton(.secondary)
            .keyboardShortcut(.cancelAction)
        if isDefault { button.keyboardShortcut(.defaultAction) } else { button }
    }
}

#if os(macOS)
/// Closes a sheet whose changes are already saved. Esc and Return both work, but Return only while
/// no field, list or selected text has the keyboard, because it means something there.
struct OrivSheetDone: View {
    /// Primary when the sheet ends a task, such as an import.
    var role = OrivButtonRole.secondary
    var identifier = ""
    let action: () -> Void

    var body: some View {
        let isPrimary = role == .primary
        Button("Done", action: action)
            .orivButton(role)
            .keyboardShortcut(isPrimary ? .defaultAction : .cancelAction)
            .accessibilityIdentifier(identifier)
            .background {
                // A button answers to one shortcut, so the other key has a button of its own.
                Button("Done") { if isPrimary || !Self.keyboardIsInUse { action() } }
                    .keyboardShortcut(isPrimary ? .cancelAction : KeyboardShortcut(.return, modifiers: []))
                    .buttonStyle(.plain).focusable(false).opacity(0).allowsHitTesting(false).accessibilityHidden(true)
            }
    }

    @MainActor static var keyboardIsInUse: Bool { usesReturn(NSApp.keyWindow?.firstResponder) }
    static func usesReturn(_ responder: NSResponder?) -> Bool {
        responder is NSText || responder is NSTableView || responder is NSTextField
    }
}
#endif
