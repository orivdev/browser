import Foundation

/// One login or note read from another password manager's export. Plaintext, held only while
/// the person reviews the import. Descriptions never show secrets.
public struct VaultImportRecord: Sendable, Equatable {
    public var kind: VaultItem.Kind
    public var title: String
    /// Normalized web origins.
    public var sites: [String]
    public var username: String
    public var password: String
    public var notes: String
    /// The login's verification code setup as a canonical `otpauth://` link, or empty.
    public var oneTimeCode: String

    public init(kind: VaultItem.Kind = .login, title: String = "", sites: [String] = [],
                username: String = "", password: String = "", notes: String = "", oneTimeCode: String = "") {
        self.oneTimeCode = oneTimeCode
        self.kind = kind
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sites = VaultSite.normalized(sites)
        self.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        self.password = password
        self.notes = notes
    }
}

extension VaultImportRecord: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "VaultImportRecord(\(kind.rawValue), sites: \(sites), password: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["kind": kind, "sites": sites], displayStyle: .struct) }
}

public enum VaultImportFormat: String, Sendable, Equatable {
    case applePasswords, chrome, firefox, bitwardenCSV, bitwardenJSON, csv
    /// Sent directly by another app with Credential Exchange; `VaultImportFile.sourceName` names it.
    case credentialExchange

    /// Where the file came from, for the import summary.
    public var displayName: String {
        switch self {
        case .applePasswords: "Apple Passwords"
        case .chrome: "Chrome"
        case .firefox: "Firefox"
        case .bitwardenCSV, .bitwardenJSON: "Bitwarden"
        case .csv: "CSV file"
        case .credentialExchange: "another app"
        }
    }
}

public enum VaultImportError: Error, Equatable, Sendable {
    /// A Bitwarden export protected with a password or account key.
    case encrypted
    /// Not an export Oriv knows how to read.
    case unrecognized
    /// Bigger than any real password export.
    case tooLarge
    /// The file is an export, but it has nothing to import.
    case empty
}

/// What reading an export found. Records that couldn't come in are counted, never dropped silently.
public struct VaultImportFile: Sendable, Equatable {
    public let format: VaultImportFormat
    public let records: [VaultImportRecord]
    /// Logins without a password.
    public let withoutPassword: Int
    /// Verification code setups that couldn't be read, such as counter-based or Steam codes.
    public let verificationCodes: Int
    /// Cards, identities, keys, passkeys Oriv can't use, and logins only for apps.
    public let unsupported: Int
    /// Passkeys sent with Credential Exchange, with their private keys.
    public var passkeys: [VaultPasskey] = []
    /// The app that sent a Credential Exchange import, such as "Passwords".
    public var sourceName: String? = nil

    public init(format: VaultImportFormat, records: [VaultImportRecord], withoutPassword: Int,
                verificationCodes: Int, unsupported: Int, sourceName: String? = nil, passkeys: [VaultPasskey] = []) {
        self.passkeys = passkeys
        self.format = format
        self.records = records
        self.withoutPassword = withoutPassword
        self.verificationCodes = verificationCodes
        self.unsupported = unsupported
        self.sourceName = sourceName
    }
}

/// Reads exports from Apple Passwords, Chrome and other Chromium browsers, Firefox, and
/// Bitwarden (CSV, or JSON without encryption). Other CSVs with a password column work too.
public enum VaultImporter {
    public static let maximumSize = 32 * 1024 * 1024

    /// Enforce the limit while reading, including when a provider changes the file's size.
    public static func read(from url: URL) throws -> VaultImportFile {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var data = Data()
        while let chunk = try file.read(upToCount: min(256 * 1024, maximumSize + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= maximumSize else { throw VaultImportError.tooLarge }
        }
        return try read(data)
    }

    public static func read(_ data: Data) throws -> VaultImportFile {
        guard data.count <= maximumSize else { throw VaultImportError.tooLarge }
        guard var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            throw VaultImportError.unrecognized
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        // The last unquoted password can end in spaces.
        let start = text.drop(while: { $0.isWhitespace })
        let file = start.first == "{" ? try readBitwardenJSON(Data(start.utf8)) : try readCSV(String(start))
        guard !file.records.isEmpty || file.withoutPassword + file.unsupported > 0 else { throw VaultImportError.empty }
        return file
    }

    // MARK: CSV

    private static let columns: [Column: Set<String>] = [
        .title: ["title", "name"],
        .url: ["url", "login_uri", "website", "uri", "web site", "login url"],
        .username: ["username", "login_username", "user name", "login", "email"],
        .password: ["password", "login_password"],
        .notes: ["notes", "note", "extra", "comments"],
        .code: ["otpauth", "login_totp", "totp", "otp"],
        .type: ["type"],
    ]

    private enum Column { case title, url, username, password, notes, code, type }

    static func readCSV(_ text: String) throws -> VaultImportFile {
        let rows = try CSV.rows(text)
        guard let header = rows.first else { throw VaultImportError.unrecognized }
        let names = header.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        var index: [Column: Int] = [:]
        for (column, aliases) in columns {
            if let position = names.firstIndex(where: aliases.contains) { index[column] = position }
        }
        guard index[.password] != nil else { throw VaultImportError.unrecognized }
        let format = detect(names)

        var records: [VaultImportRecord] = []
        var withoutPassword = 0, codes = 0, unsupported = 0
        for row in rows.dropFirst() where row.contains(where: { !$0.isEmpty }) {
            func value(_ column: Column) -> String {
                guard let position = index[column], position < row.count else { return "" }
                return row[position]
            }
            let type = value(.type).lowercased()
            if format == .bitwardenCSV, type == "note" {
                records.append(VaultImportRecord(kind: .note, title: value(.title), notes: value(.notes)))
                continue
            }
            if format == .bitwardenCSV, !type.isEmpty, type != "login" { unsupported += 1; continue }
            // Bitwarden puts several website addresses in one cell, separated by commas.
            let urls = format == .bitwardenCSV
                ? value(.url).split(whereSeparator: { $0 == "," || $0.isNewline }).map(String.init)
                : [value(.url)]
            guard let sites = webSites(urls) else { unsupported += 1; continue }
            let password = value(.password)
            let code = oneTimeCode(value(.code))
            // A login with only a verification code still comes in, for its codes.
            guard !password.isEmpty || code?.isEmpty == false else { withoutPassword += 1; continue }
            if code == nil { codes += 1 }
            records.append(VaultImportRecord(title: value(.title), sites: sites, username: value(.username),
                                             password: password, notes: value(.notes), oneTimeCode: code ?? ""))
        }
        return VaultImportFile(format: format, records: records, withoutPassword: withoutPassword,
                               verificationCodes: codes, unsupported: unsupported)
    }

    /// A verification code setup in canonical form; "" when there's none, nil when it can't be read.
    static func oneTimeCode(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return OneTimeCodeSetup(trimmed)?.link
    }

    private static func detect(_ names: [String]) -> VaultImportFormat {
        let set = Set(names)
        if set.isSuperset(of: ["login_uri", "login_password"]) { return .bitwardenCSV }
        if set.isSuperset(of: ["httprealm", "formactionorigin"]) { return .firefox }
        if set.isSuperset(of: ["title", "url", "username", "password", "otpauth"]) { return .applePasswords }
        if names.first == "name", set.isSuperset(of: ["url", "username", "password"]) { return .chrome }
        return .csv
    }

    /// The web origins among an entry's addresses. Nil when it has addresses but none of them is
    /// a website (an Android app or a browser's own page), so the entry can't be used in Oriv.
    private static func webSites(_ urls: [String]) -> [String]? {
        let given = urls.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let sites = given.filter { url in
            // A scheme other than the web's means an app, not a website.
            guard let colon = url.range(of: "://") else { return true }
            let scheme = url[..<colon.lowerBound].lowercased()
            return scheme == "https" || scheme == "http"
        }.compactMap(VaultSite.normalize)
        return given.isEmpty || !sites.isEmpty ? sites : nil
    }

    // MARK: Bitwarden JSON

    static func readBitwardenJSON(_ data: Data) throws -> VaultImportFile {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw VaultImportError.unrecognized
        }
        if root["encrypted"] as? Bool == true || root["passwordProtected"] as? Bool == true { throw VaultImportError.encrypted }
        guard let items = root["items"] as? [[String: Any]] else { throw VaultImportError.unrecognized }
        var records: [VaultImportRecord] = []
        var withoutPassword = 0, codes = 0, unsupported = 0
        for item in items {
            let name = item["name"] as? String ?? ""
            let notes = item["notes"] as? String ?? ""
            switch item["type"] as? Int {
            case 1:
                let login = item["login"] as? [String: Any] ?? [:]
                let uris = (login["uris"] as? [[String: Any]] ?? []).compactMap { $0["uri"] as? String }
                guard let sites = webSites(uris) else { unsupported += 1; continue }
                let password = login["password"] as? String ?? ""
                let code = oneTimeCode(login["totp"] as? String ?? "")
                guard !password.isEmpty || code?.isEmpty == false else { withoutPassword += 1; continue }
                if code == nil { codes += 1 }
                records.append(VaultImportRecord(title: name, sites: sites, username: login["username"] as? String ?? "",
                                                 password: password, notes: notes, oneTimeCode: code ?? ""))
            case 2:
                records.append(VaultImportRecord(kind: .note, title: name, notes: notes))
            default:
                unsupported += 1
            }
        }
        return VaultImportFile(format: .bitwardenJSON, records: records, withoutPassword: withoutPassword,
                               verificationCodes: codes, unsupported: unsupported)
    }
}

/// RFC 4180 CSV: quoted fields may hold commas, doubled quotes and line breaks.
enum CSV {
    static func rows(_ text: String) throws -> [[String]] {
        // Even a small file of delimiters can expand to hundreds of MB of empty fields.
        var cellsLeft = VaultImporter.maximumSize / MemoryLayout<String>.stride
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var iterator = text.makeIterator()
        var pending: Character?
        while let character = pending ?? iterator.next() {
            pending = nil
            if quoted {
                if character == "\"" {
                    let next = iterator.next()
                    if next == "\"" { field.append("\"") } else { quoted = false; pending = next }
                } else {
                    field.append(character)
                }
                continue
            }
            if character == "," || character.isNewline {
                cellsLeft -= 1
                guard cellsLeft >= 0 else { throw VaultImportError.tooLarge }
            }
            switch character {
            case "\"" where field.isEmpty: quoted = true
            case ",": row.append(field); field = ""
            // "\r\n" is one Character in Swift.
            case "\n", "\r\n", "\r":
                row.append(field); field = ""
                rows.append(row); row = []
            default: field.append(character)
            }
        }
        guard !quoted else { throw VaultImportError.unrecognized }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }
}

// MARK: Planning and saving

/// What importing would do, worked out before anything is saved so the person can review it.
public struct VaultImportPlan: Sendable, Equatable {
    public struct Conflict: Sendable, Equatable {
        public let existing: UUID
        public let record: VaultImportRecord
    }

    public let file: VaultImportFile
    /// Not in the vault yet.
    public internal(set) var new: [VaultImportRecord]
    /// Already saved exactly like this, or repeated in the file.
    public let alreadySaved: Int
    /// Verification codes left out because the login already has a different one.
    public var differentCodes = 0
    /// Same account, different password.
    public internal(set) var conflicts: [Conflict]
    /// Saved logins that get the file's verification code, because they have none yet.
    public internal(set) var newCodes: [Conflict]
    /// Passkeys not saved yet.
    public var newPasskeys: [VaultPasskey] = []
    /// The saved logins as they were at the review. Only those still like this are changed.
    var reviewed: [UUID: Revision] = [:]
    /// What an attempt that stopped halfway already saved. The rest of the plan is still to do.
    public internal(set) var savedEarlier = VaultImportResult(added: 0, updated: 0)

    /// When each part of a saved login last changed. Holds no secrets.
    struct Revision: Sendable, Equatable {
        let sites: [String], username: String
        let fields: [VaultItem.Field: Date]
        let additions: [String: Date]?
        init(_ item: VaultItem) {
            sites = item.sites; username = item.username
            fields = item.fieldDates; additions = item.additions?.mapValues(\.date)
        }
    }

    /// New logins and saved ones that come in with a verification code.
    public var codesAdded: Int { new.filter { !$0.oneTimeCode.isEmpty }.count + newCodes.count }

    /// A code that comes with a new login is already part of that item.
    public func changes(replacingConflicts: Bool) -> VaultImportResult {
        VaultImportResult(added: new.count + newPasskeys.count, updated: replacingConflicts ? conflicts.count : 0,
                          codes: newCodes.count, passkeys: newPasskeys.count)
    }
}

/// Saving an import stopped before the end. What was saved stays; applying `rest` saves only what is missing.
public struct VaultImportStopped: Error {
    public let rest: VaultImportPlan
    public let reason: any Error
}

public struct VaultImportResult: Sendable, Equatable {
    public internal(set) var added: Int
    public internal(set) var updated: Int

    /// Codes added to existing logins, and passkeys included in `added`.
    public internal(set) var codes: Int
    public internal(set) var passkeys: Int
    /// Saved logins that changed after the review, so what the file had for them was left out.
    public internal(set) var changedSince: Set<UUID> = []
    /// Verification codes left out because the login already has a different one.
    public internal(set) var differentCodes = 0
    /// The file has something the vault didn't hold when the import ended, whatever the reason. Its last copy may be there.
    public internal(set) var fileHasMore = false
    public var leavesOut: Bool { !changedSince.isEmpty || differentCodes > 0 }
    public var newItems: Int { added - passkeys }
    public var total: Int { added + updated + codes }

    public init(added: Int, updated: Int, codes: Int = 0, passkeys: Int = 0) {
        self.added = added
        self.updated = updated
        self.codes = codes
        self.passkeys = passkeys
    }
}

/// A place an account can be found: one of its websites, and its username in any case.
private struct AccountPlace: Hashable {
    let site: String, username: String
    static func all(_ sites: [String], _ username: String) -> [AccountPlace] {
        let username = username.folding(options: .caseInsensitive, locale: nil)
        return (sites.isEmpty ? [""] : sites).map { AccountPlace(site: $0, username: username) }
    }
}

public extension Vault {
    func importPlan(for file: VaultImportFile) throws -> VaultImportPlan {
        guard !isLocked else { throw VaultError.locked }
        return importPlan(for: file, comparedWith: allItems.filter { !$0.isDeleted })
    }

    private func importPlan(for file: VaultImportFile, comparedWith saved: [VaultItem]) -> VaultImportPlan {
        var new: [VaultImportRecord] = []
        var conflicts: [VaultImportPlan.Conflict] = []
        var alreadySaved = 0
        var newCodes: [VaultImportPlan.Conflict] = []
        // Index the records already planned, so a large export doesn't rescan every earlier
        // password for every row. An account can have several sites, or none.
        struct SitePassword: Hashable {
            let site: String
            let password: String
        }
        // With the place in `new`, for those that aren't saved yet.
        var planned: [SitePassword: [(username: String, new: Int?)]] = [:]
        struct Note: Hashable {
            let title: String
            let contents: String
        }
        var notes = Set<Note>()
        // By username too: thousands of logins can share a website, or have none.
        var savedAccounts: [AccountPlace: [Int]] = [:]
        for (index, item) in saved.enumerated() {
            if item.kind == .note {
                notes.insert(Note(title: item.title, contents: item.notes))
            } else {
                for place in AccountPlace.all(item.sites, item.username) { savedAccounts[place, default: []].append(index) }
            }
        }
        var addingCode: [UUID: String] = [:], differentCodes = 0
        for record in file.records {
            switch record.kind {
            case .note:
                if notes.insert(Note(title: record.title, contents: record.notes)).inserted { new.append(record) }
                else { alreadySaved += 1 }
            case .login:
                let sites = record.sites.isEmpty ? [""] : record.sites
                // Keep the original traversal order for ties, even for overlapping sites.
                let matching = Set(AccountPlace.all(record.sites, record.username).flatMap { savedAccounts[$0] ?? [] })
                let logins = matching.sorted().map { saved[$0] }
                let latest = logins.max(by: { $0.modifiedAt < $1.modifiedAt })
                let keys = sites.map { SitePassword(site: $0, password: record.password) }
                let repeated = keys.lazy.compactMap { key in
                    planned[key]?.first { $0.username.compare(record.username, options: .caseInsensitive) == .orderedSame }
                }.first
                var hasDifferentCode = false
                if !record.oneTimeCode.isEmpty {
                    let row = repeated?.new
                    let held = latest.map { addingCode[$0.id] ?? $0.oneTimeCode } ?? row.map { new[$0].oneTimeCode } ?? ""
                    if let login = latest, held.isEmpty {
                        addingCode[login.id] = record.oneTimeCode
                        newCodes.append(.init(existing: login.id, record: record))
                    } else if let row, held.isEmpty {
                        // The same login twice, and only this one has its code.
                        new[row].oneTimeCode = record.oneTimeCode
                    } else if !held.isEmpty {
                        hasDifferentCode = !([held] + logins.map(\.oneTimeCode)).contains { OneTimeCodeSetup.areSame($0, record.oneTimeCode) }
                    }
                }
                if hasDifferentCode { differentCodes += 1 }
                // Without a password a row only brings its code. It never takes a saved password away.
                let onlyCode = record.password.isEmpty && latest != nil
                if repeated != nil || onlyCode || logins.contains(where: { $0.password == record.password }) {
                    if !hasDifferentCode { alreadySaved += 1 }
                    continue
                }
                for key in keys { planned[key, default: []].append((record.username, latest == nil ? new.count : nil)) }
                if let login = latest {
                    conflicts.append(.init(existing: login.id, record: record))
                } else {
                    // Two passwords for one account in the file: both come in, nothing is lost.
                    new.append(record)
                }
            }
        }
        var seen = Set<Data>()
        let newPasskeys = file.passkeys.filter { !holdsPasskey([$0.credentialID]) && seen.insert($0.credentialID).inserted }
        alreadySaved += file.passkeys.count - newPasskeys.count
        return VaultImportPlan(file: file, new: new, alreadySaved: alreadySaved, differentCodes: differentCodes, conflicts: conflicts,
                               newCodes: newCodes, newPasskeys: newPasskeys,
                               reviewed: Dictionary(uniqueKeysWithValues: saved.map { ($0.id, .init($0)) }))
    }

    /// Saves a reviewed import. With `replacingConflicts`, the imported password becomes current
    /// and the saved one moves to the login's history; otherwise saved passwords stay as they are.
    /// New items are written off the main actor. What joins a saved login is changed here, where
    /// sync and pages change it too. Throws `VaultImportStopped` if not everything could be saved.
    /// Imports run one after the other, and locking stops those still waiting as well.
    @discardableResult
    func apply(_ plan: VaultImportPlan, replacingConflicts: Bool) async throws -> VaultImportResult {
        guard !isLocked else { throw VaultError.locked }
        let stops = importStops, before = lastImport
        let task = Task {
            _ = await before?.result
            return try await save(plan, replacingConflicts: replacingConflicts, unlessStoppedSince: stops)
        }
        lastImport = task
        defer { if lastImport == task { lastImport = nil; arrivals.removeAll() } }
        return try await task.value
    }

    private func save(_ plan: VaultImportPlan, replacingConflicts: Bool, unlessStoppedSince stops: Int) async throws -> VaultImportResult {
        guard !isLocked, importStops == stops else { throw VaultError.locked }
        defer { arrivals.removeAll() }
        var rest = plan
        enum Match: Hashable {
            case login(Set<String>, String, String, String)
            case note(String, String)
        }
        var compared = plan.reviewed
        /// Looks at what was saved or changed since the review, or since the last look: by a failed attempt, another
        /// import, a website or another device. Rows found there exactly are done, once each, so every row kept by
        /// the review still gets a place.
        func compareAgain() {
            arrivals.removeAll()
            var arrived = allItems.filter { !$0.isDeleted && compared[$0.id] != .init($0) }
            var saved: [Match: [UUID]] = [:]
            for item in arrived {
                compared[item.id] = .init(item)
                let key: Match = item.kind == .note ? .note(item.title, item.notes)
                    : .login(Set(item.sites), item.username, item.password, item.oneTimeCode)
                saved[key, default: []].append(item.id)
            }
            var found = Set<UUID>()
            rest.new.removeAll { record in
                let key: Match = record.kind == .note ? .note(record.title, record.notes)
                    : .login(Set(record.sites), record.username, record.password, record.oneTimeCode)
                guard let id = saved[key]?.popLast() else { return false }
                found.insert(id)
                return true
            }
            // The others are compared like at the review. A different password for one of them was never reviewed, so it stays out.
            arrived.removeAll { found.contains($0.id) }
            guard !arrived.isEmpty, !rest.new.isEmpty else { return }
            let again = importPlan(for: VaultImportFile(format: plan.file.format, records: rest.new, withoutPassword: 0,
                                                        verificationCodes: 0, unsupported: 0), comparedWith: arrived)
            rest.new = again.new
            rest.differentCodes += again.differentCodes
            rest.savedEarlier.changedSince.formUnion(again.conflicts.map(\.existing))
            for code in again.newCodes where !rest.savedEarlier.changedSince.contains(code.existing) {
                if plan.reviewed[code.existing] == nil {
                    rest.newCodes.append(code)
                    rest.reviewed[code.existing] = again.reviewed[code.existing]
                } else { rest.savedEarlier.changedSince.insert(code.existing) }
            }
        }
        // Lets clicks and drawing through between changes, so each one looks at the vault as it is by then.
        var changes = 0
        func pause() async throws {
            changes += 1
            if changes.isMultiple(of: 20) { try? await Task.sleep(for: .milliseconds(1)) }
            guard importStops == stops else { throw VaultError.locked }
        }
        /// Changes a saved login only while it's the one that was reviewed. False if it was left as it is.
        func change(_ id: UUID, with edit: VaultEdit, unless isDone: (VaultItem) -> Bool) throws -> Bool {
            let saved = item(id).flatMap { $0.isDeleted ? nil : $0 }
            if let saved, isDone(saved) { return false }
            guard let saved, rest.reviewed[id] == .init(saved) else { rest.savedEarlier.changedSince.insert(id); return false }
            try update(id, with: edit)
            rest.reviewed[id] = item(id).map { .init($0) }
            return true
        }
        do {
            while !rest.new.isEmpty {
                guard importStops == stops else { throw VaultError.locked }
                compareAgain()
                let new = try rest.new.map { record in
                    try newItem(VaultEdit(title: record.title, sites: record.sites, username: record.username,
                                          password: record.password, notes: record.notes,
                                          oneTimeCode: record.oneTimeCode.isEmpty ? nil : record.oneTimeCode), kind: record.kind)
                }
                let written = await addInBackground(new)
                for (index, item) in new.prefix(written.count).enumerated() where !written.arrived.contains(index) {
                    rest.savedEarlier.added += 1
                    rest.reviewed[item.id] = .init(item); compared[item.id] = .init(item)
                }
                rest.new = written.arrived.sorted().map { rest.new[$0] } + rest.new.dropFirst(written.count)
                if let failure = written.failure { throw failure }
            }
            arrivals.removeAll()
            for passkey in plan.newPasskeys {
                try await pause()
                if !holdsPasskey([passkey.credentialID]) {
                    // It can join a login that gets more from this import. Only our own change counts as reviewed.
                    let home = home(for: passkey).flatMap { rest.reviewed[$0.id] == .init($0) ? $0.id : nil }
                    try adopt(passkey)
                    if let home { rest.reviewed[home] = item(home).map { .init($0) } }
                    rest.savedEarlier.added += 1
                    rest.savedEarlier.passkeys += 1
                }
                rest.newPasskeys.removeFirst()
            }
            for code in rest.newCodes {
                try await pause()
                if try change(code.existing, with: VaultEdit(oneTimeCode: code.record.oneTimeCode),
                              unless: { OneTimeCodeSetup.areSame($0.oneTimeCode, code.record.oneTimeCode) }) { rest.savedEarlier.codes += 1 }
                rest.newCodes.removeFirst()
            }
            for conflict in replacingConflicts ? plan.conflicts : [] {
                try await pause()
                if try change(conflict.existing, with: VaultEdit(password: conflict.record.password),
                              unless: { $0.password == conflict.record.password }) { rest.savedEarlier.updated += 1 }
                rest.conflicts.removeFirst()
            }
        } catch { throw VaultImportStopped(rest: rest, reason: error) }
        rest.savedEarlier.differentCodes = rest.differentCodes
        rest.savedEarlier.fileHasMore = !holdsEverything(in: plan.file)
        return rest.savedEarlier
    }

    /// Compares the whole file with the vault once more. Sync, pages and people change logins after the review too,
    /// and the review itself doesn't look at a login's notes, or at every website of one.
    private func holdsEverything(in file: VaultImportFile) -> Bool {
        let saved = allItems.filter { !$0.isDeleted }, missing = importPlan(for: file, comparedWith: saved)
        guard missing.new.isEmpty, missing.newCodes.isEmpty, missing.differentCodes == 0, missing.newPasskeys.isEmpty,
              missing.conflicts.allSatisfy({ conflict in
                  item(conflict.existing)?.passwordHistory.contains { $0.password == conflict.record.password } == true
              }) else { return false }
        var notes: [AccountPlace: Set<String>] = [:]
        for login in saved where login.kind == .login {
            for place in AccountPlace.all(login.sites, login.username) { notes[place, default: []].insert(login.notes) }
        }
        return file.records.allSatisfy { record in
            guard record.kind == .login else { return true }
            let places = AccountPlace.all(record.sites, record.username)
            return places.allSatisfy { notes[$0] != nil }
                && (record.notes.isEmpty || places.contains { notes[$0]?.contains(record.notes) == true })
        }
    }
}
