import SwiftUI

/// Whether a copy just worked. It says “Copied” only after a copy succeeds, and takes it back
/// after two seconds.
@MainActor @Observable final class OrivCopyState<C: Clock> where C.Duration == Duration {
    private(set) var isCopied = false
    /// Counts copies that worked, for the haptic.
    private(set) var copies = 0
    @ObservationIgnored private let timer: OrivNoticeTimer<C>
    @ObservationIgnored private var isCopying = false
    @ObservationIgnored private var generation = 0

    init(clock: C) { timer = OrivNoticeTimer(clock: clock) }

    /// A second press while Touch ID is still asking does nothing.
    @discardableResult func run(_ copy: () async -> Bool) async -> Bool {
        guard !isCopying else { return false }
        isCopying = true
        defer { isCopying = false }
        reset()
        let started = generation
        guard await copy() else { return false }
        // The button may belong to something else by now.
        guard started == generation else { return true }
        copies += 1
        isCopied = true
        timer.start(for: OrivNoticeLifetime.confirmation) { [weak self] in self?.isCopied = false }
        return true
    }

    func reset() {
        generation += 1
        timer.stop()
        isCopied = false
    }
}

/// Copies something and says so in place. The button is as wide as its widest words, so the
/// controls beside it never move.
struct OrivCopyButton: View {
    @Environment(\.browserTheme) private var theme
    @State private var state = OrivCopyState(clock: ContinuousClock())
    /// The full action, for VoiceOver and the tooltip: “Copy password”.
    let name: String
    /// The words on the button. Without them it is only the symbol.
    var title: String? = OrivStrings.copy
    var role: OrivButtonRole = .quiet
    /// What VoiceOver says after it worked: “Password copied”.
    var announcement: String = OrivStrings.copied
    /// Puts it on the clipboard and returns whether that worked. Passwords and codes go through
    /// `SecretPasteboard`, which keeps them on this device and clears them.
    let copy: () async -> Bool

    var body: some View {
        Button {
            Task { if await state.run(copy) { AccessibilityNotification.Announcement(announcement).post() } }
        } label: { label }
            .orivButton(role)
            .help(name)
            .accessibilityLabel(name)
            .onChange(of: name) { _, _ in state.reset() }
            .onDisappear { state.reset() }
            #if os(iOS)
            .sensoryFeedback(.impact(weight: .light), trigger: state.copies)
            #endif
    }

    @ViewBuilder private var label: some View {
        if let title {
            let words = ZStack(alignment: .leading) {
                face(title, copied: true).hidden()
                face(title, copied: false).hidden()
                face(title, copied: state.isCopied)
            }
            if role == .quiet {
                words.font(OrivType.detail).foregroundStyle(theme.textSecondary)
                    .padding(.horizontal, OrivSpacing.small)
                    .frame(minHeight: Self.room.height).contentShape(Rectangle())
            } else {
                words
            }
        } else {
            symbol(copied: state.isCopied).foregroundStyle(theme.textSecondary)
                .frame(width: Self.room.width, height: Self.room.height).contentShape(Rectangle())
        }
    }

    private func face(_ title: String, copied: Bool) -> some View {
        #if os(macOS)
        Label { Text(copied ? OrivStrings.copied : title) } icon: { symbol(copied: copied) }
        #else
        // Not a Label: in a List it reports too little width, and its words would wrap or vanish.
        HStack(spacing: OrivSpacing.xs) { symbol(copied: copied); Text(copied ? OrivStrings.copied : title).lineLimit(1) }
        #endif
    }

    @ViewBuilder private func symbol(copied: Bool) -> some View {
        if copied, role != .primary {
            Image(systemName: "checkmark").foregroundStyle(theme.success)
        } else {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
        }
    }

    #if os(macOS)
    private static let room = OrivTarget.macCompact
    #else
    private static let room = OrivTarget.touch
    #endif
}
