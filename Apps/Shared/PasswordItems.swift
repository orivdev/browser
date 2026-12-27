import Foundation
import OrivVault

extension VaultEntry {
    var displayTitle: String { title.isEmpty ? (kind == .note ? "Untitled Note" : displayHost ?? "Untitled") : title }

    var displayHost: String? {
        sites.first.flatMap(URL.init(string:))?.host(percentEncoded: false).map(OrivPasswords.SavePrompt.displayHost)
    }

    var subtitle: String {
        kind == .note ? "Secure note" : username.isEmpty ? (displayHost ?? "No user name") : username
    }

    func matches(_ search: String) -> Bool {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        return [title, username].contains { $0.localizedCaseInsensitiveContains(query) }
            || sites.contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

extension Date {
    /// “just now” for the last minute, then “5 minutes ago”, “yesterday”…
    var recency: String {
        abs(timeIntervalSinceNow) < 60 ? "just now" : formatted(.relative(presentation: .named))
    }
}

/// An item being added or edited. Nothing is saved until Done.
struct PasswordDraft: Equatable {
    let entry: VaultEntry?
    let kind: VaultItem.Kind
    var title: String
    var username: String
    var password: String
    var sites: [String]
    var notes: String
    /// A setup key or `otpauth://` link for verification codes; empty for none.
    var oneTimeCode: String
    /// Set when the person chose Remove Passkey; saving removes it from every device.
    var removesPasskey = false
    private var original: VaultEdit?

    init(kind: VaultItem.Kind) {
        entry = nil
        self.kind = kind
        title = ""; username = ""; password = ""; notes = ""; oneTimeCode = ""
        sites = kind == .login ? [""] : []
    }

    init(entry: VaultEntry, password: String, notes: String, oneTimeCode: String = "") {
        self.entry = entry
        self.oneTimeCode = oneTimeCode
        kind = entry.kind
        title = entry.title
        username = entry.username
        self.password = password
        sites = entry.sites.map(Self.display)
        if sites.isEmpty, kind == .login { sites = [""] }
        self.notes = notes
        original = fields
    }

    private var fields: VaultEdit {
        VaultEdit(title: title, sites: sites, username: username, password: password, notes: notes,
                  oneTimeCode: oneTimeCode, removesPasskey: removesPasskey)
    }
    /// The login has a passkey that stays when saved.
    var keepsPasskey: Bool { entry?.passkey != nil && !removesPasskey }
    var isNew: Bool { entry == nil }
    var isDirty: Bool {
        if let original { return fields != original }
        return [title, username, password, notes, oneTimeCode].contains { !$0.isEmpty } || sites.contains { !$0.isEmpty }
    }
    var canSave: Bool {
        kind == .note ? !(title.isBlank && notes.isBlank)
            : !(title.isBlank && username.isBlank && password.isEmpty && oneTimeCode.isBlank && sites.allSatisfy(\.isBlank))
                && !invalidCode
    }

    /// Something typed for verification codes that isn't a setup key or `otpauth://totp/` link.
    var invalidCode: Bool { !oneTimeCode.isBlank && OneTimeCodeSetup(oneTimeCode) == nil }

    /// Typed addresses that aren't websites.
    var invalidSites: [String] { sites.filter { !$0.isBlank && VaultSite.normalize($0) == nil } }

    var edit: VaultEdit {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Other devices can change a login while this draft is open.
        var edit = VaultEdit(title: title == original?.title ? nil : trimmedTitle,
                             notes: notes == original?.notes ? nil : notes)
        guard kind == .login else { return edit }
        if sites != original?.sites { edit.sites = sites.filter { !$0.isBlank } }
        if username != original?.username { edit.username = username.trimmingCharacters(in: .whitespacesAndNewlines) }
        if password != original?.password { edit.password = password }
        if oneTimeCode != original?.oneTimeCode { edit.oneTimeCode = oneTimeCode.trimmingCharacters(in: .whitespacesAndNewlines) }
        if removesPasskey { edit.removesPasskey = true }
        return edit
    }

    /// An origin as people type it: no `https://`.
    static func display(_ origin: String) -> String {
        origin.hasPrefix("https://") ? String(origin.dropFirst("https://".count)) : origin
    }
}

extension String {
    var isBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// Where an import came from: an export file the person chose, or another app that sent its
/// passwords directly with Credential Exchange ("Export Data to Another App").
enum PasswordImportSource: Equatable {
    case file(URL)
    case app(String?)

    func subtitle(_ file: VaultImportFile) -> String {
        switch self {
        case .file(let url): "From \(url.lastPathComponent) (\(file.format.displayName))"
        case .app(let name): "From \(name ?? "another app")"
        }
    }

    /// The unencrypted export to offer deleting afterwards. Nothing is left behind by an app.
    var exportFile: URL? { if case .file(let url) = self { url } else { nil } }
}

/// Words for the import review, shared by Mac and iPhone.
enum PasswordImportText {

    static func count(_ value: Int, _ one: String, _ many: String) -> String { OrivStrings.count(value, one, many) }

    static func rows(_ changes: VaultImportResult) -> [(label: String, value: Int)] {
        [("New logins and notes", changes.newItems),
         ("Passwords to replace", changes.updated),
         ("Verification codes for saved logins", changes.codes),
         ("New passkeys", changes.passkeys)].filter { $0.1 > 0 }
    }

    static func summary(_ result: VaultImportResult) -> String {
        var lines = result.total == 0 && result.leavesOut ? [] : [saved(result)]
        if !result.changedSince.isEmpty {
            lines.append(result.changedSince.count == 1 ? "1 saved login changed after you reviewed the import, so Oriv left it as it is."
                : "\(result.changedSince.count) saved logins changed after you reviewed the import, so Oriv left them as they are.")
        }
        if result.differentCodes > 0 {
            lines.append(result.differentCodes == 1 ? "1 verification code was left out, because a different one is already saved for its login."
                : "\(result.differentCodes) verification codes were left out, because different ones are already saved for their logins.")
        }
        return lines.joined(separator: " ")
    }

    /// "Import 2 Changes". One saved login can get both a password and a code, so these aren't items.
    static func action(_ changes: VaultImportResult) -> String { "Import \(count(changes.total, "Change", "Changes"))" }

    /// Whether the export still holds something Oriv Passwords doesn't, so it isn't time to delete it.
    static func needsExport(_ result: VaultImportResult, of plan: VaultImportPlan, replacingConflicts: Bool) -> Bool {
        result.leavesOut || result.fileHasMore || !skippedLines(plan).isEmpty || (!replacingConflicts && !plan.conflicts.isEmpty)
    }
    static func keepExport(_ file: URL) -> String {
        "\(file.lastPathComponent) still has what wasn’t imported. It isn’t encrypted, so delete it once you no longer need it."
    }

    private static func saved(_ result: VaultImportResult) -> String {
        var additions: [String] = []
        if result.newItems > 0 { additions.append(count(result.newItems, "item", "items")) }
        if result.codes > 0 { additions.append(count(result.codes, "verification code", "verification codes")) }
        if result.passkeys > 0 { additions.append(count(result.passkeys, "passkey", "passkeys")) }
        let updated = count(result.updated, "password", "passwords")
        if additions.isEmpty {
            return result.updated == 0 ? "Nothing needed to change." : "Updated \(updated). Previous passwords moved to history."
        }
        let added = additions.formatted(.list(type: .and))
        return result.updated == 0 ? "Added \(added) to Oriv Passwords." : "Added \(added) and updated \(updated)."
    }

    static func skippedLines(_ plan: VaultImportPlan) -> [String] {
        let file = plan.file
        var lines: [String] = []
        if plan.differentCodes > 0 {
            lines.append(plan.differentCodes == 1
                ? "The verification code for 1 login, because a different one is already saved for it. The saved one stays."
                : "Verification codes for \(plan.differentCodes) logins, because different ones are already saved for them. The saved ones stay.")
        }
        if file.withoutPassword > 0 { lines.append("\(count(file.withoutPassword, "login", "logins")) without a password") }
        if file.unsupported > 0 {
            lines.append("\(count(file.unsupported, "item", "items")) Oriv Passwords can’t hold yet, such as cards or app-only logins")
        }
        if file.verificationCodes > 0 {
            lines.append(file.verificationCodes == 1
                ? "The verification code for 1 login. The login comes in; keep using your current app for its code."
                : "Verification codes for \(file.verificationCodes) logins. The logins come in; keep using your current app for their codes.")
        }
        return lines
    }

    /// Why an import stopped, with what is saved already.
    static func stopped(_ error: any Error, replacingConflicts: Bool) -> String {
        guard let rest = (error as? VaultImportStopped)?.rest, rest.savedEarlier.total > 0 else {
            return "Oriv couldn’t save the imported passwords. Nothing was changed."
        }
        let saved = rest.savedEarlier.total, all = saved + rest.changes(replacingConflicts: replacingConflicts).total
        return "Oriv saved \(saved) of \(count(all, "change", "changes")), but couldn’t save the rest. Import again to add only what’s missing."
    }

    static func message(for error: any Error) -> String {
        switch error {
        case VaultImportError.encrypted:
            "This Bitwarden export is encrypted. Export again as unencrypted JSON or CSV, then import that file."
        case VaultImportError.empty:
            "This file doesn’t have any logins or notes to import."
        case VaultImportError.tooLarge:
            "This file is too large to be a password export."
        case VaultError.locked:
            "Unlock Oriv Passwords, then try again."
        default:
            "Oriv couldn’t read this file. Export your passwords as CSV from Apple Passwords, Chrome, Edge, Brave, Firefox or Bitwarden, or as unencrypted Bitwarden JSON."
        }
    }
}
