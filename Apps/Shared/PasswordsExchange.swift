import AuthenticationServices
import Observation
import OrivVault
import SwiftUI

/// Credential Exchange from Oriv's side. Another password manager can send its passwords straight
/// to Oriv with "Export Data to Another App", and Oriv sends its own the same way. Nothing is
/// written to a file, and what arrives is reviewed before anything is saved.
@MainActor @Observable final class PasswordsExchange {
    static let shared = PasswordsExchange()

    /// What another app sent, waiting for the person to review it.
    var received: VaultImportFile?
    /// Why the last import couldn't be read, for the person.
    var receiveError: String?
    /// Whether something waits to be shown.
    var hasPending: Bool { received != nil || receiveError != nil }
    /// Set by the Mac app: opens the Passwords window so the person can review what arrived.
    /// iPhone shows a sheet from the browser instead.
    @ObservationIgnored var present: () -> Void = {}

    /// The system launched or woke Oriv because another app exported to it.
    func receive(_ activity: NSUserActivity) {
        guard let token = activity.userInfo?[ASCredentialImportToken] as? UUID else { return }
        Task {
            do {
                let data = try await ASCredentialImportManager().importCredentials(token: token)
                received = try VaultExchange.file(from: data)
                receiveError = nil
            } catch VaultImportError.empty {
                received = nil
                receiveError = "The other app didn’t send any logins or notes Oriv Passwords can hold."
            } catch {
                received = nil
                receiveError = "Oriv couldn’t receive the passwords. Export them again from the other app."
            }
            present()
        }
    }

    /// Takes what arrived, once the person is looking at it.
    func take() -> (file: VaultImportFile?, error: String?) {
        defer { received = nil; receiveError = nil }
        return (received, receiveError)
    }

    /// Sends every login and note to the app the person picks in the system's sheet, after Touch
    /// ID or Face ID. Returns a message when it fails; nil when it worked or the person cancelled.
    func export(from passwords: OrivPasswords, anchor: ASPresentationAnchor) async -> String? {
        let manager = ASCredentialExportManager(presentationAnchor: anchor)
        let options: ASCredentialExportManager.ExportOptions
        do {
            options = try await manager.requestExport()
        } catch {
            return Self.isCancel(error) ? nil : "Oriv couldn’t start the export. Try again."
        }
        guard let data = await passwords.exchangeExport(version: options.formatVersion) else { return nil }
        do {
            try await manager.exportCredentials(data)
            return nil
        } catch {
            return Self.isCancel(error) ? nil : "Oriv couldn’t send your passwords. Nothing was changed."
        }
    }

    private static func isCancel(_ error: any Error) -> Bool {
        (error as? ASAuthorizationError)?.code == .canceled || error is CancellationError
    }
}

/// Receives Credential Exchange imports in a browser window.
struct PasswordsExchangeReceiver: ViewModifier {
    func body(content: Content) -> some View {
        content.onContinueUserActivity(ASCredentialExchangeActivity) { PasswordsExchange.shared.receive($0) }
    }
}
