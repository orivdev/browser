import CoreImage
import CoreImage.CIFilterBuiltins
import OrivVault
import SwiftUI

/// Words for sharing one login with someone nearby, and for the list's order.
enum PasswordsSharingText {
    static let menu = "Share with Someone Nearby…"
    static let receive = "Login from Someone Nearby…"
    static let steps = "On their iPhone, open Oriv, then Passwords, then the Add button, and choose “Login from Someone Nearby”."
    static let warning = "Anyone who scans or photographs this code gets the password. Notes and passkeys aren’t included."
    static let expired = "The code is hidden after a minute, so it isn’t left on screen."
    static let tooLong = "This login is too long for a QR code. Copy its password instead."
    static let includeCode = "Include verification codes"
    static let includeCodeDetail = "They can make this login’s codes too. Leave it off if they only need to sign in once."
    static let notShared = "This QR code isn’t a login shared from Oriv."
    static let clearHistory = "Clear Password History"
    static let clearHistoryDetail = "The old passwords are removed from every device. The current password stays. This can’t be undone."

    static func review(_ plan: VaultSharedLoginPlan) -> String {
        switch plan {
        case .new: "Save this only if you trust the person who showed it to you."
        case .update(let entry, true): "You already have a login for \(entry.subtitle) here. Its password is replaced, and the old one moves to its history."
        case .update(let entry, false): "You already have a login for \(entry.subtitle) here. Its verification codes are added."
        case .alreadySaved: "You already have this login."
        }
    }

    static func save(_ plan: VaultSharedLoginPlan) -> String {
        switch plan {
        case .new: "Save Login"
        case .update: "Update Login"
        case .alreadySaved: "Done"
        }
    }

    static func name(_ sort: VaultSort) -> String {
        switch sort {
        case .title: "Title"
        case .website: "Website"
        case .recentlyChanged: "Recently Changed"
        case .recentlyAdded: "Recently Added"
        }
    }
}

enum PasswordsQRCode {
    /// A QR code for `text`, one pixel per module, with the quiet border scanners need.
    static func image(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "L"
        guard let code = filter.outputImage else { return nil }
        let border = CIImage(color: .white).cropped(to: code.extent.insetBy(dx: -3, dy: -3))
        return CIContext().createCGImage(code.composited(over: border), from: border.extent)
    }
}

/// Choices for the order of the Passwords list, for a menu.
struct PasswordsSortPicker: View {
    @Bindable var passwords: OrivPasswords

    var body: some View {
        Picker("Sort By", selection: $passwords.sort) {
            ForEach(VaultSort.allCases) { Text(PasswordsSharingText.name($0)).tag($0) }
        }
        .pickerStyle(.inline)
        .accessibilityIdentifier("passwordsSortPicker")
    }
}

/// One login as a QR code for the person next to you. It asks for Touch ID or Face ID first and
/// hides after a minute, when Oriv leaves the front, or when Oriv Passwords locks.
struct PasswordShareCode: View {
    @Environment(\.browserTheme) private var theme
    let entry: VaultEntry
    let passwords: OrivPasswords
    /// Changes when shown passwords must hide.
    var maskGeneration = 0
    @State private var code: Code = .waiting
    @State private var includesCode = false
    @State private var shows = 0

    private enum Code { case waiting, shown(CGImage), hidden, tooLong }

    var body: some View {
        VStack(spacing: OrivSpacing.large) {
            Group {
                switch code {
                case .shown(let image):
                    Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit()
                        .accessibilityElement()
                        .accessibilityLabel("QR code with the login for \(entry.displayTitle)")
                        .accessibilityAddTraits(.isImage)
                        .accessibilityIdentifier("passwordsShareCode")
                case .waiting:
                    theme.fill
                case .hidden, .tooLong:
                    theme.fill.overlay {
                        VStack(spacing: OrivSpacing.medium) {
                            Image(systemName: "qrcode").font(OrivType.windowTitle).foregroundStyle(theme.textSecondary)
                                .accessibilityHidden(true)
                            if case .tooLong = code {
                                Text(PasswordsSharingText.tooLong)
                            } else {
                                Text(PasswordsSharingText.expired)
                                Button("Show Code") { Task { await show() } }
                                    .orivButton(.secondary)
                                    .accessibilityIdentifier("passwordsShareShow")
                            }
                        }
                        .font(OrivType.detail).foregroundStyle(theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(OrivSpacing.large)
                    }
                }
            }
            // oriv:raw-metric Large enough for a phone to read a dense code from arm's length.
            .frame(width: 260, height: 260)
            .clipShape(RoundedRectangle(cornerRadius: OrivRadius.panel))
            .overlay { RoundedRectangle(cornerRadius: OrivRadius.panel).strokeBorder(theme.separator, lineWidth: OrivOutline.hairline) }
            Text(PasswordsSharingText.steps).font(OrivType.body).foregroundStyle(theme.text)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Label(PasswordsSharingText.warning, systemImage: "exclamationmark.triangle.fill")
                .font(OrivType.detail).foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if entry.hasOneTimeCode {
                VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                    Toggle(PasswordsSharingText.includeCode, isOn: $includesCode)
                        .font(OrivType.body)
                        .accessibilityIdentifier("passwordsShareIncludeCode")
                    Text(PasswordsSharingText.includeCodeDetail).font(OrivType.detail).foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                #if os(macOS)
                .settingsGroupSurface()
                #else
                .padding(OrivSpacing.large)
                .background(theme.surfaceRaised, in: RoundedRectangle(cornerRadius: OrivRadius.panel))
                #endif
            }
        }
        .frame(maxWidth: .infinity)
        .task { await show() }
        .onChange(of: includesCode) { _, _ in if isShown { Task { await show() } } }
        .onChange(of: maskGeneration) { _, _ in hide() }
        .onChange(of: passwords.isWindowUnlocked) { _, unlocked in if !unlocked { hide() } }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in hide() }
        #endif
        .task(id: shows) {
            guard shows > 0 else { return }
            try? await Task.sleep(for: .seconds(Vault.presenceLifetime))
            if !Task.isCancelled { hide() }
        }
    }

    private var isShown: Bool { if case .shown = code { true } else { false } }

    private func hide() { if isShown { code = .hidden } }

    private func show() async {
        guard let login = await passwords.sharedLogin(entry, includesCode: includesCode) else {
            if !isShown { code = .hidden }
            return
        }
        code = login.text.flatMap(PasswordsQRCode.image).map(Code.shown) ?? .tooLong
        shows += 1
    }
}
