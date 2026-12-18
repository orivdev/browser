import AuthenticationServices
import Observation
import os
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
    /// Whether an import is still on its way from the other app.
    private(set) var isReceiving = false
    /// Whether something waits to be shown.
    var hasPending: Bool { received != nil || receiveError != nil }
    /// Set by the Mac app: opens the Passwords window so the person can review what arrived.
    /// iPhone shows a sheet from the browser instead.
    @ObservationIgnored var present: () -> Void = {}
    /// Imports already taken. The system can hand the same activity over more than one route.
    @ObservationIgnored private var tokens: Set<UUID> = []
    private static let log = Logger(subsystem: "Oriv", category: "PasswordsExchange")

    /// The system launched or woke Oriv because another app exported to it.
    func receive(_ activity: NSUserActivity) {
        guard activity.activityType == ASCredentialExchangeActivity else { return }
        guard let token = Self.token(in: activity.userInfo) else {
            let found = activity.userInfo?[ASCredentialImportToken].map { String(describing: type(of: $0)) } ?? "nothing"
            Self.log.error("Credential Exchange activity without a usable token: \(found, privacy: .public)")
            received = nil
            receiveError = "Oriv couldn’t receive the passwords. Export them again from the other app."
            present()
            return
        }
        guard tokens.insert(token).inserted else { return }
        Self.log.notice("Receiving passwords with Credential Exchange")
        isReceiving = true
        // Show the Passwords window now, so it can unlock while the other app sends.
        present()
        Task {
            defer { isReceiving = false }
            do {
                let data = try await ASCredentialImportManager().importCredentials(token: token)
                received = try VaultExchange.file(from: data)
                receiveError = nil
                Self.log.notice("Received \(data.accounts.count, privacy: .public) accounts with Credential Exchange")
            } catch VaultImportError.empty {
                received = nil
                receiveError = "The other app didn’t send any logins or notes Oriv Passwords can hold."
            } catch {
                Self.log.error("Credential Exchange import failed: \(String(describing: error), privacy: .public)")
                received = nil
                receiveError = "Oriv couldn’t receive the passwords. Export them again from the other app."
            }
        }
    }

    /// The import token, however the system packed it.
    nonisolated static func token(in userInfo: [AnyHashable: Any]?) -> UUID? {
        switch userInfo?[ASCredentialImportToken] {
        case let token as UUID: token
        case let token as String: UUID(uuidString: token)
        default: nil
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
