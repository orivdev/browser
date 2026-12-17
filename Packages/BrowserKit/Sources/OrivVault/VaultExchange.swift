#if canImport(AuthenticationServices)
import AuthenticationServices
import Foundation

/// Credential Exchange: moving passwords between password managers without a file. Another
/// app's export arrives as `ASExportedCredentialData`, which Oriv reads like an import file, so
/// the person reviews it before anything is saved. Oriv's own export goes out the same way.
public enum VaultExchange {
    /// Oriv's identifier as an exporter, as the format asks for: a domain Oriv controls.
    public static let exporterIdentifier = "oriv.dev"

    /// Reads what another app sent. Logins and notes come in; codes, passkeys, cards and other
    /// kinds are counted so the review can say what was left behind.
    public static func file(from data: ASExportedCredentialData) throws -> VaultImportFile {
        var records: [VaultImportRecord] = []
        var withoutPassword = 0, codes = 0, unsupported = 0
        for account in data.accounts {
            for item in account.items {
                var logins: [ASImportableCredential.BasicAuthentication] = []
                var notes: [String] = []
                var hasCode = false, others = 0
                for credential in item.credentials {
                    switch credential {
                    case .basicAuthentication(let login): logins.append(login)
                    case .note(let note): notes.append(note.content.value)
                    case .totp: hasCode = true
                    default: others += 1
                    }
                }
                let note = notes.filter { !$0.isEmpty }.joined(separator: "\n\n")
                let urls = item.scope?.urls.map(\.absoluteString) ?? []
                if logins.isEmpty {
                    if !note.isEmpty, others == 0, !hasCode {
                        records.append(VaultImportRecord(kind: .note, title: item.title, notes: note))
                    } else if hasCode, others == 0 {
                        codes += 1
                    } else {
                        unsupported += 1
                    }
                    continue
                }
                // A login only for Android apps has no website to fill.
                if urls.isEmpty, item.scope?.androidApps.isEmpty == false { unsupported += 1; continue }
                if hasCode { codes += 1 }
                if others > 0 { unsupported += 1 }
                for login in logins {
                    let password = login.password?.value ?? ""
                    guard !password.isEmpty else { withoutPassword += 1; continue }
                    records.append(VaultImportRecord(title: item.title, sites: urls, username: login.userName?.value ?? "",
                                                     password: password, notes: note))
                }
            }
        }
        guard !records.isEmpty || withoutPassword + codes + unsupported > 0 else { throw VaultImportError.empty }
        return VaultImportFile(format: .credentialExchange, records: records, withoutPassword: withoutPassword,
                               verificationCodes: codes, unsupported: unsupported,
                               sourceName: data.exporterDisplayName.isEmpty ? nil : data.exporterDisplayName)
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
                credentials.append(.basicAuthentication(.init(
                    userName: entry.username.isEmpty ? nil : .init(id: nil, fieldType: .string, value: entry.username),
                    password: .init(id: nil, fieldType: .concealedString, value: password))))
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
