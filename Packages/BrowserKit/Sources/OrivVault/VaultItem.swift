import Foundation

/// One saved login or secure note. Values here are plaintext and live only inside an unlocked
/// `Vault`; storage and sync see `SealedItem`s. Descriptions and mirrors never show secrets,
/// so logging or dumping an item can't leak its password.
public struct VaultItem: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable { case login, note }

    /// Fields that sync merges one at a time. `deleted` tracks moving to and from Recently Deleted.
    public enum Field: String, Codable, CaseIterable, Sendable, CodingKeyRepresentable {
        case title, sites, username, password, notes, deleted
    }

    public struct PasswordRecord: Codable, Sendable, Equatable {
        public let password: String
        public let replacedAt: Date
    }

    /// Fields added after the first release. They live apart from `fieldDates` because Oriv
    /// 0.30.28 and earlier refuse an item whose `fieldDates` has a key they don't know, but
    /// skip unknown top-level keys. Each one still merges on its own date.
    public enum Addition: String, Codable, CaseIterable, Sendable {
        /// The secret behind a login's verification codes, as an `otpauth://` link. Empty when removed.
        case oneTimeCode = "otp"
        /// "1" when the person chose to hide this login's security warnings.
        case hidesSecurityWarnings = "hideWarnings"
        /// The login's passkey, as JSON with its private key. Empty when removed.
        case passkey
        /// A strong password Oriv put into the website's change-password form that the person
        /// hasn't confirmed yet. Kept so it can't be lost; empty once used or discarded.
        case pendingPassword
        /// When the person cleared the password history, in seconds. Passwords replaced before
        /// then stay gone, even when an older copy of the login arrives from another device.
        case historyCleared
    }

    public struct AdditionValue: Codable, Sendable, Equatable {
        public var value: String
        public var date: Date
    }

    public static let historyLimit = 20

    public let id: UUID
    public var kind: Kind
    public var title: String
    /// Web origins the login belongs to, such as `https://github.com`.
    public var sites: [String]
    public var username: String
    public var password: String
    public var notes: String
    public var createdAt: Date
    public var modifiedAt: Date
    public var fieldDates: [Field: Date]
    public var passwordHistory: [PasswordRecord]
    public var deletedAt: Date?
    /// Keyed by `Addition` raw values; unknown keys from newer versions are kept and merged.
    public var additions: [String: AdditionValue]?

    public init(id: UUID = UUID(), kind: Kind = .login, title: String = "", sites: [String] = [],
                username: String = "", password: String = "", notes: String = "", createdAt: Date = .now) {
        self.id = id
        self.kind = kind
        self.title = title
        self.sites = VaultSite.normalized(sites)
        self.username = username
        self.password = password
        self.notes = notes
        self.createdAt = createdAt
        modifiedAt = createdAt
        fieldDates = Dictionary(uniqueKeysWithValues: Field.allCases.map { ($0, createdAt) })
        passwordHistory = []
        deletedAt = nil
    }

    public var isDeleted: Bool { deletedAt != nil }

    public func value(_ addition: Addition) -> String { additions?[addition.rawValue]?.value ?? "" }

    public var oneTimeCode: String { value(.oneTimeCode) }
    public var hidesSecurityWarnings: Bool { value(.hidesSecurityWarnings) == "1" }
    public var pendingPassword: String { value(.pendingPassword) }
    /// When the unconfirmed password was put into the website's form.
    public var pendingPasswordDate: Date? {
        pendingPassword.isEmpty ? nil : additions?[Addition.pendingPassword.rawValue]?.date
    }
    var historyClearedAt: Date? {
        Double(value(.historyCleared)).map(Date.init(timeIntervalSinceReferenceDate:))
    }

    /// An edit made after seeing another device's value must win even if its clock was fast.
    private func stamp(_ now: Date, after dates: Date?...) -> Date {
        guard let previous = dates.compactMap({ $0 }).max() else { return now }
        return max(now, previous + 0.001)
    }

    mutating func clearHistory(at date: Date) {
        let date = stamp(date, after: fieldDates[.password], passwordHistory.map(\.replacedAt).max(),
                         additions?[Addition.historyCleared.rawValue]?.date, historyClearedAt)
        passwordHistory = []
        set(.historyCleared, "\(date.timeIntervalSinceReferenceDate)", at: date)
    }

    public var passkey: VaultPasskey? { VaultPasskey(encoded: value(.passkey)) }

    mutating func setPasskey(_ passkey: VaultPasskey?, at date: Date) { set(.passkey, passkey?.encoded ?? "", at: date) }

    /// Keeps a strong password used on the website until the person says it replaced the saved
    /// one. An earlier unconfirmed one moves into the history rather than disappearing.
    mutating func setPendingPassword(_ password: String, at date: Date) {
        let old = pendingPassword
        if !old.isEmpty, old != password, old != self.password { recordHistory(old, at: date) }
        set(.pendingPassword, password, at: date)
    }

    mutating func discardPendingPassword(at date: Date) {
        if pendingPassword != password { recordHistory(pendingPassword, at: date) }
        set(.pendingPassword, "", at: date)
    }

    private mutating func set(_ addition: Addition, _ value: String, at date: Date) {
        guard value != self.value(addition) else { return }
        var values = additions ?? [:]
        let date = stamp(date, after: values[addition.rawValue]?.date)
        values[addition.rawValue] = AdditionValue(value: value, date: date)
        additions = values
        modifiedAt = max(modifiedAt, date)
    }

    /// Applies an edit, stamping only the fields whose values change. A replaced password moves
    /// into the history, so an edit made on another device can always be recovered.
    public mutating func apply(_ edit: VaultEdit, at date: Date) {
        if let title = edit.title, title != self.title { self.title = title; touch(.title, date) }
        if let sites = edit.sites.map(VaultSite.normalized), sites != self.sites { self.sites = sites; touch(.sites, date) }
        if let username = edit.username, username != self.username { self.username = username; touch(.username, date) }
        if let password = edit.password, password != self.password {
            let changed = stamp(date, after: historyClearedAt, fieldDates[.password])
            recordHistory(self.password, at: changed)
            passwordHistory.removeAll { $0.password == password }
            self.password = password
            touch(.password, changed)
            if !pendingPassword.isEmpty {
                if pendingPassword != password { recordHistory(pendingPassword, at: date) }
                set(.pendingPassword, "", at: date)
            }
        }
        if let notes = edit.notes, notes != self.notes { self.notes = notes; touch(.notes, date) }
        if let code = edit.oneTimeCode { set(.oneTimeCode, code, at: date) }
        if let hides = edit.hidesSecurityWarnings { set(.hidesSecurityWarnings, hides ? "1" : "", at: date) }
        if edit.removesPasskey == true { set(.passkey, "", at: date) }
    }

    mutating func setDeleted(_ deleted: Bool, at date: Date) {
        guard deleted != isDeleted else { return }
        deletedAt = deleted ? date : nil
        touch(.deleted, date)
    }

    /// Combines two copies of the same item edited on different devices. Each field keeps its
    /// newest value; ties pick the same winner on every device, so all copies converge.
    public static func merge(_ a: VaultItem, _ b: VaultItem) -> VaultItem {
        precondition(a.id == b.id, "Only copies of one item can merge")
        var result = a
        func newer(_ field: Field, _ aValue: String, _ bValue: String) -> Bool {
            let aDate = a.fieldDates[field] ?? .distantPast
            let bDate = b.fieldDates[field] ?? .distantPast
            return bDate != aDate ? bDate > aDate : bValue > aValue
        }
        func take(_ field: Field) { result.fieldDates[field] = b.fieldDates[field] }
        if newer(.title, a.title, b.title) { result.title = b.title; take(.title) }
        if newer(.sites, a.sites.joined(separator: " "), b.sites.joined(separator: " ")) { result.sites = b.sites; take(.sites) }
        if newer(.username, a.username, b.username) { result.username = b.username; take(.username) }
        if newer(.notes, a.notes, b.notes) { result.notes = b.notes; take(.notes) }
        let aDeleted = a.deletedAt.map { "\($0.timeIntervalSinceReferenceDate)" } ?? ""
        let bDeleted = b.deletedAt.map { "\($0.timeIntervalSinceReferenceDate)" } ?? ""
        if newer(.deleted, aDeleted, bDeleted) { result.deletedAt = b.deletedAt; take(.deleted) }

        let keys = Set((a.additions ?? [:]).keys).union((b.additions ?? [:]).keys)
        if !keys.isEmpty {
            var merged: [String: AdditionValue] = [:]
            for key in keys {
                switch (a.additions?[key], b.additions?[key]) {
                case let (x?, y?): merged[key] = y.date != x.date ? (y.date > x.date ? y : x) : (y.value > x.value ? y : x)
                case let (x, y): merged[key] = x ?? y
                }
            }
            result.additions = merged
        }

        let cleared = result.historyClearedAt ?? .distantPast
        var history = a.passwordHistory + b.passwordHistory
        // The losing password stays recoverable, unless it dates from before the history was cleared.
        func keep(_ loser: VaultItem, replacedBy winner: VaultItem) {
            guard loser.password != winner.password, loser.fieldDates[.password] ?? .distantFuture > cleared else { return }
            history.append(PasswordRecord(password: loser.password, replacedAt: winner.fieldDates[.password] ?? winner.modifiedAt))
        }
        if newer(.password, a.password, b.password) {
            result.password = b.password
            take(.password)
            keep(a, replacedBy: b)
        } else {
            keep(b, replacedBy: a)
        }
        result.passwordHistory = []
        for record in history.sorted(by: { ($0.replacedAt, $0.password) > ($1.replacedAt, $1.password) })
        where !record.password.isEmpty && record.password != result.password && record.replacedAt > cleared
            && !result.passwordHistory.contains(where: { $0.password == record.password }) {
            result.passwordHistory.append(record)
        }
        result.passwordHistory = Array(result.passwordHistory.prefix(historyLimit))
        if a.kind != b.kind { result.kind = .login }
        result.createdAt = min(a.createdAt, b.createdAt)
        result.modifiedAt = max(a.modifiedAt, b.modifiedAt)
        return result
    }

    private mutating func touch(_ field: Field, _ date: Date) {
        let date = stamp(date, after: fieldDates[field])
        fieldDates[field] = date
        modifiedAt = max(modifiedAt, date)
    }

    private mutating func recordHistory(_ old: String, at date: Date) {
        guard !old.isEmpty else { return }
        let date = stamp(date, after: historyClearedAt, passwordHistory.first?.replacedAt)
        passwordHistory.removeAll { $0.password == old }
        passwordHistory.insert(PasswordRecord(password: old, replacedAt: date), at: 0)
        passwordHistory = Array(passwordHistory.prefix(Self.historyLimit))
    }
}

extension VaultItem: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "VaultItem(\(id), \(kind.rawValue), sites: \(sites), password: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror {
        Mirror(self, children: ["id": id, "kind": kind, "sites": sites, "modifiedAt": modifiedAt], displayStyle: .struct)
    }
}

extension VaultItem.PasswordRecord: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "PasswordRecord(replacedAt: \(replacedAt), password: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["replacedAt": replacedAt], displayStyle: .struct) }
}

/// A change to an item. `nil` leaves a field as it is.
public struct VaultEdit: Sendable, Equatable {
    public var title: String?
    public var sites: [String]?
    public var username: String?
    public var password: String?
    public var notes: String?
    public var oneTimeCode: String?
    public var hidesSecurityWarnings: Bool?
    /// True removes the login's passkey. Passkeys are only ever created by a website's request.
    public var removesPasskey: Bool?

    public init(title: String? = nil, sites: [String]? = nil, username: String? = nil,
                password: String? = nil, notes: String? = nil, oneTimeCode: String? = nil,
                hidesSecurityWarnings: Bool? = nil, removesPasskey: Bool? = nil) {
        self.title = title
        self.sites = sites
        self.username = username
        self.password = password
        self.notes = notes
        self.oneTimeCode = oneTimeCode
        self.hidesSecurityWarnings = hidesSecurityWarnings
        self.removesPasskey = removesPasskey
    }
}

extension VaultEdit: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "VaultEdit(sites: \(sites.map { "\($0)" } ?? "unchanged"), password: \(password == nil ? "unchanged" : "<redacted>"), code: \(oneTimeCode == nil ? "unchanged" : "<redacted>"))"
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["sites": sites as Any], displayStyle: .struct) }
}
