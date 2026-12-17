import AuthenticationServices
import OrivVault

/// Keeps the system's AutoFill list in step with Oriv Passwords: a website and a user name per
/// login, a website and a label per login with verification codes, and each passkey's website,
/// user name and credential ID, never a secret. The system shows them above the keyboard in Safari and other apps,
/// and asks Oriv's AutoFill extension for the password only after the person picks one.
@MainActor final class PasswordsAutoFillIdentities {
    private var pending: Task<Void, Never>?
    private var last: List?

    private struct List: Equatable {
        var logins: [VaultAutoFill.Identity]
        var codes: [VaultAutoFill.CodeIdentity]
        var passkeys: [VaultAutoFill.PasskeyIdentity]
    }

    /// Replaces the list shortly after the vault changes. Does nothing while Oriv isn't turned on
    /// as a password provider in Settings.
    func update(_ entries: [VaultEntry]) {
        let identities = List(logins: VaultAutoFill.identities(for: entries), codes: VaultAutoFill.codeIdentities(for: entries),
                              passkeys: VaultAutoFill.passkeyIdentities(for: entries))
        guard identities != last else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            let store = ASCredentialIdentityStore.shared
            guard await store.state().isEnabled else { return }
            let logins: [any ASCredentialIdentity] = identities.logins.map {
                ASPasswordCredentialIdentity(serviceIdentifier: ASCredentialServiceIdentifier(identifier: $0.host, type: .domain),
                                             user: $0.username, recordIdentifier: $0.itemID.uuidString)
            }
            let codes: [any ASCredentialIdentity] = identities.codes.map {
                ASOneTimeCodeCredentialIdentity(serviceIdentifier: ASCredentialServiceIdentifier(identifier: $0.host, type: .domain),
                                                label: $0.label, recordIdentifier: $0.itemID.uuidString)
            }
            let passkeys: [any ASCredentialIdentity] = identities.passkeys.map {
                ASPasskeyCredentialIdentity(relyingPartyIdentifier: $0.relyingParty, userName: $0.userName,
                                            credentialID: $0.credentialID, userHandle: $0.userHandle,
                                            recordIdentifier: $0.itemID.uuidString)
            }
            let system = logins + codes + passkeys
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
