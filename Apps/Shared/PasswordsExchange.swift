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

    /// One import: what the other app sent, or why it couldn't be read, for the person.
    enum Arrival {
        case file(VaultImportFile)
        case problem(String)
    }

    /// An export that waits for the person. It holds only the system's one-use token: the
    /// passwords themselves are asked for when they can be reviewed.
    struct Request: Identifiable {
        let id = UUID()
        fileprivate let token: UUID?
        let problem: String?
        fileprivate let arrived: Date
    }

    /// Exports waiting to be reviewed, oldest first. A second one can arrive before the first is
    /// reviewed, and neither may replace the other.
    private var waiting: [Request] = []
    /// What the Mac window asked for, until it shows it. Never outlives the unlocked window.
    private var opened: Arrival?
    private var opening: Opening?
    private struct Opening {
        /// Tells this try from a later one for the same export.
        let id = UUID()
        let request: Request
        /// The one-use token has been handed in.
        var started = false
    }
    /// Imports being read. Locking empties this, and a late answer is then dropped.
    private var reads: Set<UUID> = []
    /// Whether an import is being read from the other app.
    var isReceiving: Bool { !reads.isEmpty }
    /// Changes whenever there may be something new to show.
    private(set) var changes = 0
    var hasPending: Bool { opened != nil || !waiting.isEmpty }
    /// How long an export waits for Passwords to be turned on, set up and unlocked.
    static let waitingLimit: TimeInterval = 10 * 60
    @ObservationIgnored var now: () -> Date = { .now }
    static let failedMessage = "Oriv couldn’t receive the passwords. Export them again from the other app."
    static let lockedMessage = "Passwords locked before you could review what the other app sent, so nothing was imported. Export it again from the other app."
    static let expiredMessage = "The export waited too long, so nothing was imported. Export it again from the other app."
    /// Set by the Mac app: opens the Passwords window so the person can review what arrived.
    /// iPhone shows a sheet from the browser instead.
    @ObservationIgnored var present: () -> Void = {}
    /// Redeems a token for what the other app sent. Tests answer in its place.
    @ObservationIgnored var importer: @MainActor (UUID) async throws -> VaultImportFile = { token in
        try await VaultExchange.file(from: ASCredentialImportManager().importCredentials(token: token))
    }
    /// Imports already taken. The system can hand the same activity over more than one route.
    @ObservationIgnored private var tokens: Set<UUID> = []
    private static let log = Logger(subsystem: "Oriv", category: "PasswordsExchange")

    /// The system launched or woke Oriv because another app exported to it.
    func receive(_ activity: NSUserActivity) {
        guard activity.activityType == ASCredentialExchangeActivity else { return }
        guard let token = Self.token(in: activity.userInfo) else {
            let found = activity.userInfo?[ASCredentialImportToken].map { String(describing: type(of: $0)) } ?? "nothing"
            Self.log.error("Credential Exchange activity without a usable token: \(found, privacy: .public)")
            deliver(problem: Self.failedMessage)
            present()
            return
        }
        guard tokens.insert(token).inserted else { return }
        Self.log.notice("Receiving passwords with Credential Exchange")
        wait(for: Request(token: token, problem: nil, arrived: now()))
        // Show the Passwords window now, so it can unlock.
        present()
    }

    private func wait(for request: Request) {
        waiting.append(request)
        changes += 1
    }

    /// The import token, however the system packed it.
    nonisolated static func token(in userInfo: [AnyHashable: Any]?) -> UUID? {
        switch userInfo?[ASCredentialImportToken] {
        case let token as UUID: token
        case let token as String: UUID(uuidString: token)
        default: nil
        }
    }

    func deliver(problem: String) { wait(for: Request(token: nil, problem: problem, arrived: now())) }

    /// Hands over the export that arrived first. Whoever takes it reads it once Passwords is unlocked.
    func next() -> Request? { waiting.isEmpty ? nil : waiting.removeFirst() }

    /// Asks the other app's export for its passwords. Call this only when they can be reviewed.
    func read(_ request: Request) async -> Arrival {
        if let problem = request.problem { return .problem(problem) }
        guard let token = request.token, now().timeIntervalSince(request.arrived) < Self.waitingLimit else {
            return .problem(Self.expiredMessage)
        }
        reads.insert(request.id)
        defer { reads.remove(request.id) }
        do {
            let file = try await importer(token)
            guard reads.contains(request.id) else { return .problem(Self.lockedMessage) }
            Self.log.notice("Received \(file.records.count, privacy: .public) records with Credential Exchange")
            return .file(file)
        } catch VaultImportError.empty {
            return .problem("The other app didn’t send any logins or notes Oriv Passwords can hold.")
        } catch {
            guard reads.contains(request.id) else { return .problem(Self.lockedMessage) }
            // An error's description can quote what the other app sent.
            let error = error as NSError
            Self.log.error("Credential Exchange import failed: \(error.domain, privacy: .public) \(error.code, privacy: .public)")
            return .problem(Self.failedMessage)
        }
    }

    /// For the unlocked Passwords window with nothing else open: returns the import that's ready,
    /// or starts to read the one that arrived first. `changes` tells when to call again.
    func take() -> (file: VaultImportFile?, error: String?) {
        if let opened {
            self.opened = nil
            return switch opened {
            case .file(let file): (file, nil)
            case .problem(let message): (nil, message)
            }
        }
        guard opening == nil, let request = next() else { return (nil, nil) }
        if let problem = request.problem { return (nil, problem) }
        let opening = Opening(request: request)
        self.opening = opening
        Task {
            // Passwords may have locked before this began. The export then still waits, unread.
            guard self.opening?.id == opening.id else { return }
            self.opening?.started = true
            let arrival = await read(request)
            guard self.opening?.id == opening.id else { return }
            self.opening = nil
            opened = arrival
            changes += 1
        }
        return (nil, nil)
    }

    /// Passwords locked, which closing its window or turning it off does too. Whatever was read but
    /// not reviewed is forgotten, and the person hears about it when they next unlock. Exports not
    /// read yet hold no passwords, so they wait on.
    func passwordsLocked() {
        reads.removeAll()
        guard opening != nil || opened != nil else { return }
        if let opening, !opening.started {
            waiting.insert(opening.request, at: 0)
        } else {
            waiting.insert(Request(token: nil, problem: Self.lockedMessage, arrived: now()), at: 0)
        }
        opening = nil
        opened = nil
        changes += 1
    }

    /// Oriv Passwords was turned off, so nothing may wait for it any longer.
    func passwordsTurnedOff() {
        passwordsLocked()
        guard waiting.contains(where: { $0.token != nil }) else { return }
        waiting = [Request(token: nil, problem: Self.lockedMessage, arrived: now())]
        changes += 1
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
