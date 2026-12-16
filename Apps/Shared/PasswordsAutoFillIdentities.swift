import AuthenticationServices
import OrivVault

/// Keeps the system's AutoFill list in step with Oriv Passwords: a website and a user name per
/// login, never a password. The system shows them above the keyboard in Safari and other apps,
/// and asks Oriv's AutoFill extension for the password only after the person picks one.
@MainActor final class PasswordsAutoFillIdentities {
    private var pending: Task<Void, Never>?
    private var last: [VaultAutoFill.Identity]?

    /// Replaces the list shortly after the vault changes. Does nothing while Oriv isn't turned on
    /// as a password provider in Settings.
    func update(_ entries: [VaultEntry]) {
        let identities = VaultAutoFill.identities(for: entries)
        guard identities != last else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            let store = ASCredentialIdentityStore.shared
            guard await store.state().isEnabled else { return }
            let system = identities.map {
                ASPasswordCredentialIdentity(serviceIdentifier: ASCredentialServiceIdentifier(identifier: $0.host, type: .domain),
                                             user: $0.username, recordIdentifier: $0.itemID.uuidString)
            }
            do {
                try await store.replaceCredentialIdentities(system)
                self?.last = identities
            } catch {}
        }
    }

    /// Sends the list again even if it hasn't changed, for when Oriv was just turned on in Settings.
    func refresh(_ entries: [VaultEntry]) {
        last = nil
        update(entries)
    }

    /// Removes every suggestion, when Oriv Passwords is turned off.
    func clear() {
        pending?.cancel()
        last = nil
        pending = Task { try? await ASCredentialIdentityStore.shared.removeAllCredentialIdentities() }
    }

    /// Whether Oriv is turned on in Settings → General → AutoFill & Passwords.
    static func isProviderEnabled() async -> Bool { await ASCredentialIdentityStore.shared.state().isEnabled }
}
