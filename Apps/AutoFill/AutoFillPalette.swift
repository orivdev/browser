import OrivDesign
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Oriv's graphite colors, for the AutoFill sheets. The extension can't compile the browser's theme
/// or read a profile's appearance, so it follows the system's light and dark.
/// `scripts/check-contrast.py` checks these and that they still match `Theme`.
enum AutoFillPalette {
    static let surface = adaptive("AutoFillSurface", light: 0xF5F5F7, dark: 0x242426)
    static let surfaceRaised = adaptive("AutoFillSurfaceRaised", light: 0xFFFFFF, dark: 0x2E2E30)
    static let fill = adaptive("AutoFillFill", light: 0xE6E6EA, dark: 0x323236)
    static let text = adaptive("AutoFillText", light: 0x1D1D1F, dark: 0xF5F5F7)
    static let success = adaptive("AutoFillSuccess", light: 0x1D6B3A, dark: 0x7FD99A)
    static let warning = adaptive("AutoFillWarning", light: 0x794900, dark: 0xE0AA55)
    private static let textSecondary = adaptive("AutoFillTextSecondary", light: 0x4E4E54, dark: 0xC2C2C8)
    private static let highContrastSecondary = adaptive("AutoFillHighContrastSecondary", light: 0x36363B, dark: 0xD9D9DD)

    static func secondary(_ contrast: ColorSchemeContrast) -> Color {
        contrast == .increased ? highContrastSecondary : textSecondary
    }

    private static func adaptive(_ name: String, light: UInt32, dark: UInt32) -> Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: name) { appearance in
            let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: channel(value, 16), green: channel(value, 8), blue: channel(value, 0), alpha: 1)
        })
        #else
        Color(uiColor: UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: channel(value, 16), green: channel(value, 8), blue: channel(value, 0), alpha: 1)
        })
        #endif
    }

    private static func channel(_ value: UInt32, _ shift: UInt32) -> CGFloat { CGFloat((value >> shift) & 255) / 255 }
}

/// What a sheet shows instead of logins: one calm sentence, or, when the person has to do something
/// first, a title with a symbol above it.
struct AutoFillMessage<Action: View>: View {
    @Environment(\.colorSchemeContrast) private var contrast
    var symbol: String? = nil
    var ink: Color? = nil
    var title: String? = nil
    let message: String
    var loading = false
    @ViewBuilder let action: () -> Action

    var body: some View {
        VStack(spacing: OrivSpacing.large) {
            if loading { ProgressView().accessibilityHidden(true) }
            if let symbol {
                Image(systemName: symbol).font(OrivType.windowTitle)
                    .foregroundStyle(ink ?? AutoFillPalette.secondary(contrast))
                    // oriv:raw-metric Prominent state emblem, as in Oriv Passwords.
                    .frame(width: 48, height: 48)
                    .background(AutoFillPalette.fill, in: .circle)
                    .accessibilityHidden(true)
            }
            VStack(spacing: OrivSpacing.xs) {
                if let title {
                    Text(title).font(OrivType.title).foregroundStyle(AutoFillPalette.text).accessibilityAddTraits(.isHeader)
                }
                Text(message).font(loading ? OrivType.detail : OrivType.body)
                    .foregroundStyle(AutoFillPalette.secondary(contrast))
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            action()
        }
        // oriv:raw-metric Centered column width for states, as in Oriv Passwords.
        .frame(maxWidth: 380)
        .padding(OrivSpacing.xl)
        .frame(maxWidth: .infinity)
    }
}

extension AutoFillMessage where Action == EmptyView {
    init(symbol: String? = nil, ink: Color? = nil, title: String? = nil, message: String, loading: Bool = false) {
        self.init(symbol: symbol, ink: ink, title: title, message: message, loading: loading) { EmptyView() }
    }
}
