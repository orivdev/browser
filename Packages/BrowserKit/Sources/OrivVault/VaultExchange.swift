#if canImport(AuthenticationServices)
import AuthenticationServices
import Foundation

/// Credential Exchange: moving passwords between password managers without a file. Another
/// app's export arrives as `ASExportedCredentialData`, which Oriv reads like an import file, so
/// the person reviews it before anything is saved. Oriv's own export goes out the same way.
public enum VaultExchange {
    /// Oriv's identifier as an exporter, as the format asks for: a domain Oriv controls.
    public static let exporterIdentifier = "oriv.dev"

    /// Reads what another app sent. Logins, notes, verification codes and P-256 passkeys come
    /// in; cards and other kinds are counted so the review can say what was left behind.
    public static func file(from data: ASExportedCredentialData) throws -> VaultImportFile {
        var records: [VaultImportRecord] = []
        var passkeys: [VaultPasskey] = []
        var withoutPassword = 0, codes = 0, unsupported = 0
        for account in data.accounts {
            for item in account.items {
                var logins: [ASImportableCredential.BasicAuthentication] = []
                var notes: [String] = []
                var code: ASImportableCredential.TOTP?
                var hasCode = false, others = 0, heldPasskeys = 0
                for credential in item.credentials {
                    switch credential {
                    case .basicAuthentication(let login): logins.append(login)
                    case .note(let note): notes.append(note.content.value)
                    case .totp(let totp): hasCode = true; if code == nil { code = totp }
                    case .passkey(let passkey):
                        if let saved = VaultPasskey(credentialID: passkey.credentialID, relyingParty: passkey.relyingPartyIdentifier,
                                                    userName: passkey.userName, userHandle: passkey.userHandle, pkcs8: passkey.key,
                                                    createdAt: item.created ?? .now) {
                            passkeys.append(saved)
                            heldPasskeys += 1
                        } else {
                            others += 1
                        }
                    default: others += 1
                    }
                }
                let note = notes.filter { !$0.isEmpty }.joined(separator: "\n\n")
                let urls = item.scope?.urls.map(\.absoluteString) ?? []
                if logins.isEmpty {
                    if !note.isEmpty, others == 0, !hasCode {
                        records.append(VaultImportRecord(kind: .note, title: item.title, notes: note))
                    } else if hasCode, others == 0 {
                        // A verification code on its own comes in as a login without a password.
                        if let link = code.flatMap(oneTimeCodeLink), !(urls.isEmpty && item.scope?.androidApps.isEmpty == false) {
                            records.append(VaultImportRecord(title: item.title, sites: urls, username: code?.userName ?? "",
                                                             notes: note, oneTimeCode: link))
                        } else {
                            codes += 1
                        }
                    } else if heldPasskeys == 0 || others > 0 || !note.isEmpty {
                        unsupported += 1
                    }
                    continue
                }
                // A login only for Android apps has no website to fill.
                if urls.isEmpty, item.scope?.androidApps.isEmpty == false { unsupported += 1; continue }
                let link = code.flatMap(oneTimeCodeLink)
                if hasCode, link == nil { codes += 1 }
                if others > 0 { unsupported += 1 }
                for login in logins {
                    let password = login.password?.value ?? ""
                    guard !password.isEmpty || link != nil else { withoutPassword += 1; continue }
                    records.append(VaultImportRecord(title: item.title, sites: urls, username: login.userName?.value ?? "",
                                                     password: password, notes: note, oneTimeCode: link ?? ""))
                }
            }
        }
        guard !records.isEmpty || !passkeys.isEmpty || withoutPassword + codes + unsupported > 0 else { throw VaultImportError.empty }
        return VaultImportFile(format: .credentialExchange, records: records, withoutPassword: withoutPassword,
                               verificationCodes: codes, unsupported: unsupported,
                               sourceName: data.exporterDisplayName.isEmpty ? nil : data.exporterDisplayName, passkeys: passkeys)
    }
}

extension VaultExchange {
    static func oneTimeCodeLink(_ totp: ASImportableCredential.TOTP) -> String? {
        let algorithm: OneTimeCodeSetup.Algorithm = switch totp.algorithm {
        case .sha256: .sha256
        case .sha512: .sha512
        default: .sha1
        }
        return OneTimeCodeSetup(secret: totp.secret, algorithm: algorithm, digits: Int(totp.digits), period: Int(totp.period),
                                issuer: totp.issuer ?? "", account: totp.userName ?? "")?.link
    }

    static func credential(_ setup: OneTimeCodeSetup, username: String) -> ASImportableCredential {
        let algorithm: ASImportableCredential.TOTP.Algorithm = switch setup.algorithm {
        case .sha1: .sha1
        case .sha256: .sha256
        case .sha512: .sha512
        }
        return .totp(.init(secret: setup.secret, period: UInt16(setup.period), digits: UInt16(setup.digits),
                           userName: setup.account.isEmpty ? (username.isEmpty ? nil : username) : setup.account,
                           algorithm: algorithm, issuer: setup.issuer.isEmpty ? nil : setup.issuer))
    }
}

public extension Vault {
    /// Every login and note, with passwords, for another password manager the person chose in
    /// the system's export sheet. Only for the person, right after Touch ID or Face ID; agents
    /// are always refused. Items in Recently Deleted stay behind.
    func exchangeExport(for requester: VaultRequester, version: ASExportedCredentialData.FormatVersion = .v1,
                        now: Date = .now) throws -> ASExportedCredentialData {
        guard case .person = requester else { throw VaultAccessError.agentsCannotReadSecrets }
        var items: [ASImportableItem] = []
        for entry in entries {
            let password = try reveal(entry.id, for: requester)
            let details = try details(entry.id, for: requester)
            var credentials: [ASImportableCredential] = []
            switch entry.kind {
            case .login:
                let passkey = item(entry.id)?.passkey
                if !password.isEmpty || passkey == nil {
                    credentials.append(.basicAuthentication(.init(
                        userName: entry.username.isEmpty ? nil : .init(id: nil, fieldType: .string, value: entry.username),
                        password: .init(id: nil, fieldType: .concealedString, value: password))))
                }
                if let passkey, let key = passkey.pkcs8 {
                    credentials.append(.passkey(.init(credentialID: passkey.credentialID, relyingPartyIdentifier: passkey.relyingParty,
                                                      userName: passkey.userName, userDisplayName: passkey.userName,
                                                      userHandle: passkey.userHandle, key: key)))
                }
                if let setup = item(entry.id).flatMap({ OneTimeCodeSetup($0.oneTimeCode) }) {
                    credentials.append(VaultExchange.credential(setup, username: entry.username))
                }
                if !details.notes.isEmpty {
                    credentials.append(.note(.init(content: .init(id: nil, fieldType: .string, value: details.notes))))
                }
            case .note:
                credentials.append(.note(.init(content: .init(id: nil, fieldType: .string, value: details.notes))))
            }
            let urls = entry.sites.compactMap(URL.init(string:))
            items.append(ASImportableItem(id: Data(entry.id.uuidString.utf8), created: details.createdAt,
                                          lastModified: item(entry.id)?.modifiedAt ?? details.createdAt, title: entry.title.isEmpty ? (urls.first?.host() ?? "") : entry.title,
                                          scope: urls.isEmpty ? nil : ASImportableCredentialScope(urls: urls),
                                          credentials: credentials))
        }
        let account = ASImportableAccount(id: Data(UUID().uuidString.utf8), userName: "", email: "",
                                          collections: [], items: items)
        return ASExportedCredentialData(accounts: [account], formatVersion: version,
                                        exporterRelyingPartyIdentifier: VaultExchange.exporterIdentifier,
                                        exporterDisplayName: "Oriv", timestamp: now)
    }
}
#endif
