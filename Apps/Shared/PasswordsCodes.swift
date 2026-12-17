import OrivVault
import SwiftUI

/// A login's current verification code with a ring that empties as it runs out. It updates every
/// second while shown, and shows nothing once the window locks.
struct OneTimeCodeView: View {
    @Environment(\.browserTheme) private var theme
    let entry: VaultEntry
    let passwords: OrivPasswords

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if let code = passwords.oneTimeCode(entry) {
                let remaining = max(0, code.expiresAt.timeIntervalSince(context.date))
                HStack(spacing: OrivSpacing.small) {
                    Text(Self.grouped(code.code))
                        .font(OrivType.body.monospacedDigit())
                        .foregroundStyle(remaining <= 5 ? theme.warning : theme.text)
                        .textSelection(.enabled)
                    OneTimeCodeRing(fraction: remaining / Double(code.period),
                                    ink: remaining <= 5 ? theme.warning : theme.accent)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Verification code \(code.code.map(String.init).joined(separator: " "))")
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
        .frame(width: OrivSpacing.large, height: OrivSpacing.large)
        .accessibilityHidden(true)
    }
}

enum PasswordsCodeText {
    static let fieldPrompt = "Setup key or otpauth:// link"
    static let help = "When a website offers two-factor authentication with an authenticator app, paste its setup key here, or open its setup page in Oriv and scan the QR code. Oriv then shows the codes and fills them for you."
    static let invalid = "This isn’t a setup key or an otpauth://totp link."
}
