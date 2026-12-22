import OrivVault
import SwiftUI

/// A login's current verification code with a ring that empties as it runs out. It updates every
/// second while shown, and shows nothing once the window locks.
struct OneTimeCodeView: View {
    @Environment(\.browserTheme) private var theme
    let entry: VaultEntry
    let passwords: OrivPasswords
    /// Off in lists, where a click on the code belongs to the row.
    var selectable = true

    var body: some View {
        // Ticks on whole seconds, so every ring in a list moves together.
        TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: 1)) { context in
            if let code = passwords.oneTimeCode(entry) {
                let remaining = max(0, code.expiresAt.timeIntervalSince(context.date))
                HStack(spacing: OrivSpacing.small) {
                    let text = Text(Self.grouped(code.code))
                        .font(OrivType.body.monospacedDigit().weight(.medium))
                        .foregroundStyle(remaining <= 5 ? theme.warning : theme.text)
                    if selectable { text.textSelection(.enabled) } else { text.lineLimit(1) }
                    OneTimeCodeRing(fraction: remaining / Double(code.period),
                                    ink: remaining <= 5 ? theme.warning : theme.accent)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(code.code.map(String.init).joined(separator: " "))
                .accessibilityValue("\(Int(remaining.rounded(.up))) seconds left")
                .accessibilityIdentifier("passwordsCodeValue")
            } else {
                Text("Unavailable").font(OrivType.body).foregroundStyle(theme.textTertiary)
            }
        }
    }

    /// “123 456”, or “1234 5678” for eight digits, as authenticator apps show them.
    static func grouped(_ code: String) -> String {
        guard code.count >= 6 else { return code }
        let middle = code.index(code.startIndex, offsetBy: code.count / 2)
        return "\(code[..<middle]) \(code[middle...])"
    }
}

struct OneTimeCodeRing: View {
    @Environment(\.browserTheme) private var theme
    @ScaledMetric(relativeTo: .body) private var size = OrivSpacing.large
    let fraction: Double
    let ink: Color

    var body: some View {
        ZStack {
            Circle().stroke(theme.separator, lineWidth: OrivOutline.enhanced)
            Circle()
                .trim(from: 0, to: min(1, max(0, fraction)))
                .stroke(ink, style: StrokeStyle(lineWidth: OrivOutline.enhanced, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

enum PasswordsCodeText {
    static let listTitle = "Codes"
    static let empty = "No verification codes yet. When a website asks you to set up an authenticator app, edit its login here, then scan the QR code on the page or paste the setup key."
    static func count(_ value: Int) -> String { PasswordImportText.count(value, "verification code", "verification codes") }
    static let fieldPrompt = "Enter setup key"
    static let help = "Paste the setup key from the website’s authenticator app setup, or scan the QR code on the open page."
    static let invalid = "This isn’t a setup key or an otpauth://totp link."
}
