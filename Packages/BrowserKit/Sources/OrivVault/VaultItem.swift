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

    /// Applies an edit, stamping only the fields whose values change. A replaced password moves
    /// into the history, so an edit made on another device can always be recovered.
    public mutating func apply(_ edit: VaultEdit, at date: Date) {
        if let title = edit.title, title != self.title { self.title = title; touch(.title, date) }
        if let sites = edit.sites.map(VaultSite.normalized), sites != self.sites { self.sites = sites; touch(.sites, date) }
        if let username = edit.username, username != self.username { self.username = username; touch(.username, date) }
        if let password = edit.password, password != self.password {
            recordHistory(self.password, at: date)
            passwordHistory.removeAll { $0.password == password }
            self.password = password
            touch(.password, date)
        }
        if let notes = edit.notes, notes != self.notes { self.notes = notes; touch(.notes, date) }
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

        var history = a.passwordHistory + b.passwordHistory
        if newer(.password, a.password, b.password) {
            result.password = b.password
            take(.password)
            if a.password != b.password { history.append(PasswordRecord(password: a.password, replacedAt: b.fieldDates[.password] ?? .now)) }
        } else if a.password != b.password {
            history.append(PasswordRecord(password: b.password, replacedAt: a.fieldDates[.password] ?? .now))
        }
        result.passwordHistory = []
        for record in history.sorted(by: { ($0.replacedAt, $0.password) > ($1.replacedAt, $1.password) })
        where !record.password.isEmpty && record.password != result.password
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
        fieldDates[field] = date
        modifiedAt = max(modifiedAt, date)
    }

    private mutating func recordHistory(_ old: String, at date: Date) {
        guard !old.isEmpty else { return }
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

    public init(title: String? = nil, sites: [String]? = nil, username: String? = nil,
                password: String? = nil, notes: String? = nil) {
        self.title = title
        self.sites = sites
        self.username = username
        self.password = password
        self.notes = notes
    }
}

extension VaultEdit: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "VaultEdit(sites: \(sites.map { "\($0)" } ?? "unchanged"), password: \(password == nil ? "unchanged" : "<redacted>"))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["sites": sites as Any], displayStyle: .struct) }
}
