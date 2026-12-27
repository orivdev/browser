import CryptoKit
import Foundation
import Observation
import Synchronization

public enum VaultError: Error, Equatable, Sendable {
    case locked
    case notFound
    case wrongKey
    /// Not a verification code setup key or `otpauth://totp/` link.
    case invalidCode
}

/// Why a secret was withheld.
public enum VaultAccessError: Error, Equatable, Sendable {
    /// Revealing or filling needs a recent Touch ID, Face ID or password check.
    case presenceRequired
    /// Agents can never read a password; they can only ask Oriv to fill one.
    case agentsCannotReadSecrets
    /// The person hasn't granted this agent access to this site.
    case agentAccessNotGranted
    /// The page isn't on a site the login belongs to.
    case siteMismatch
    case notALogin
}

/// Evidence that the person just confirmed with Touch ID, Face ID or their password.
/// Only the app layer creates one, right after LocalAuthentication succeeds.
public struct PresenceProof: Sendable {
    public let verifiedAt: Date
    public init(verifiedAt: Date) { self.verifiedAt = verifiedAt }
}

/// Who is asking for a secret. Every secret read names its requester, so the rules live here
/// rather than in each caller.
public enum VaultRequester: Sendable {
    case person(PresenceProof)
    /// An AI agent connected through Oriv's agent interface, identified by its paired ID.
    case agent(id: String)
}

/// What lists, menus and agents see: never the password or notes.
public struct VaultEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kind: VaultItem.Kind
    public let title: String
    public let username: String
    public let sites: [String]
    /// For a suggestion on another host of the same site, the host the login was saved for.
    public internal(set) var otherHost: String?
    public let hasPassword: Bool
    public let createdAt: Date
    public let modifiedAt: Date
    public let deletedAt: Date?
    public let hidesSecurityWarnings: Bool
    /// The login shows verification codes.
    public let hasOneTimeCode: Bool
    /// When Oriv put a new strong password into the website's form that isn't confirmed yet.
    public let pendingPasswordDate: Date?
    /// The login's passkey, without its private key.
    public let passkey: VaultPasskeyInfo?

    init(_ item: VaultItem) {
        id = item.id
        kind = item.kind
        title = item.title
        username = item.username
        sites = item.sites
        hasPassword = !item.password.isEmpty
        createdAt = item.createdAt
        modifiedAt = item.modifiedAt
        deletedAt = item.deletedAt
        hidesSecurityWarnings = item.hidesSecurityWarnings
        hasOneTimeCode = !item.oneTimeCode.isEmpty
        pendingPasswordDate = item.pendingPasswordDate
        passkey = item.passkey?.info
    }
}

/// What the Passwords window shows besides the entry: notes, and when passwords were replaced.
public struct VaultItemDetails: Equatable, Sendable {
    public let notes: String
    public let createdAt: Date
    /// When each password in the history was replaced, newest first.
    public let passwordChanges: [Date]
}

extension VaultItemDetails: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "VaultItemDetails(history: \(passwordChanges.count), notes: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["createdAt": createdAt], displayStyle: .struct) }
}

/// A login released for filling into one page origin. Only the page-filling code receives it.
public struct VaultCredential: Sendable, Equatable {
    public let itemID: UUID
    public let origin: String
    public let username: String
    public let password: String
}

extension VaultCredential: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "VaultCredential(\(itemID), \(origin), password: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["itemID": itemID, "origin": origin], displayStyle: .struct) }
}

/// The unlocked vault on this device. Plaintext items exist only between `unlock` and `lock`.
/// Lists expose `VaultEntry`s; passwords leave only through `reveal` and `credential`, which
/// check who is asking and, for filling, which site the page is on.
@MainActor @Observable public final class Vault {
    /// How long one Touch ID check covers revealing or filling.
    public static let presenceLifetime: TimeInterval = 60
    public nonisolated static let recentlyDeletedLifetime: TimeInterval = 30 * 24 * 60 * 60

    @ObservationIgnored let storage: any VaultStorage
    @ObservationIgnored let now: @Sendable () -> Date
    @ObservationIgnored private var key: VaultKey?
    private var items: [UUID: VaultItem] = [:] { didSet { knownIssues = nil; onChange?() } }
    /// Called after each change to the items, whether made here, by a website or by sync.
    @ObservationIgnored public var onChange: (() -> Void)?
    /// Stored items this key or app version can't open. They stay on disk untouched.
    public private(set) var unreadableCount = 0
    public private(set) var isLocked = true
    /// Counts locks and unlocks, so a read in the background can tell whether it was overtaken.
    /// Each stops the reads under way, however many there are.
    @ObservationIgnored private var lockChanges = 0 { didSet {
        for reading in readings.values { reading.cancel() }; readings = [:]
        stopImports()
    } }
    @ObservationIgnored private(set) var readings: [UUID: Task<Result<Opening, any Error>, Never>] = [:]
    /// These stay listed until they have really ended, as the next unlock waits for them.
    @ObservationIgnored private(set) var writings: [UUID: Task<Written, Never>] = [:]
    @ObservationIgnored private var gates: [UUID: WriteGate] = [:]
    /// Counts the times imports were stopped, so one can tell whether that happened since it began.
    @ObservationIgnored private(set) var importStops = 0
    /// The last import in line. Each waits for the one before it.
    @ObservationIgnored var lastImport: Task<VaultImportResult, any Error>?
    public var isImporting: Bool { lastImport != nil }
    /// What was saved by anything else since the import last compared itself with the vault.
    @ObservationIgnored let arrivals = Arrivals()
    /// SHA-1 hashes of passwords a leak check found, and of every password checked this session.
    /// Kept in memory only, like the passwords themselves.
    var leakedHashes: Set<String> = [] { didSet { knownIssues = nil } }
    @ObservationIgnored var checkedLeakHashes: Set<String> = []
    /// The warnings last worked out, until an item or a leak result changes. Holds no password or hash.
    @ObservationIgnored private var knownIssues: [UUID: VaultSecurityIssue]?
    #if DEBUG
    /// Passwords looked at to work out warnings, for tests that count repeated work.
    @ObservationIgnored public internal(set) var securityChecks = 0
    #endif
    /// Items removed for good on this device that iCloud still has. Sync deletes them there.
    @ObservationIgnored private(set) var removedSinceSync: Set<UUID> = []
    /// Only vaults with a sync engine queue new deletions.
    @ObservationIgnored var tracksRemovals = false
    private var removalStorage: (any VaultRemovalStorage)? { storage as? any VaultRemovalStorage }
    @ObservationIgnored private var removalsReadable = true
    /// What the person allowed agents to do, and what agents did. Grants live only while the
    /// vault is open; the log is kept by the app, sealed with the vault key.
    public internal(set) var agentGrantList: [VaultAgentGrant] = []
    public internal(set) var agentLog: [VaultAgentEvent] = []

    public init(storage: any VaultStorage, now: @escaping @Sendable () -> Date = { .now }) {
        self.storage = storage
        self.now = now
    }

    /// What one read of the storage opened.
    struct Opening: Sendable {
        var items: [UUID: VaultItem] = [:]
        var skipped = 0
        var otherKey = 0

        /// `check` can stop the read by throwing. Only a read in the background may be stopped: an ordinary
        /// unlock must finish, even in a task that was cancelled meanwhile.
        init(_ storage: any VaultStorage, key: VaultKey, checking check: () throws -> Void = {}) throws {
            for sealed in try storage.loadAll(checking: check) {
                try check()
                do { items[sealed.id] = try sealed.open(with: key) }
                catch VaultCryptoError.wrongKey { otherKey += 1 }
                catch { skipped += 1 }
            }
        }
    }

    public func unlock(with key: VaultKey, readOnly: Bool = false) throws {
        try open(Opening(storage, key: key), with: key, readOnly: readOnly)
    }

    /// Unlocks like `unlock`, but reads and decrypts off the main actor. An import that locking stopped may
    /// still be writing one item, so it waits for that. Otherwise nothing can change the stored items while
    /// the vault is locked. If it was locked or unlocked during the read, what was read may be out of date
    /// or no longer wanted, so it stops, what it has is dropped and the answer is false.
    public func unlockInBackground(with key: VaultKey) async throws -> Bool {
        guard isLocked else { return false }
        let started = lockChanges, storage = storage, id = UUID()
        let writings = Array(writings.values)
        let reading = Task.detached(priority: .userInitiated) {
            for writing in writings { _ = await writing.value }
            return Result { try Opening(storage, key: key, checking: Task.checkCancellation) }
        }
        readings[id] = reading
        defer { readings[id] = nil }
        let read = await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
        guard lockChanges == started, !Task.isCancelled else { return false }
        try open(read.get(), with: key, readOnly: false)
        return true
    }

    private func open(_ opening: Opening, with key: VaultKey, readOnly: Bool) throws {
        var opened = opening.items
        let (skipped, otherKey) = (opening.skipped, opening.otherKey)
        if opened.isEmpty && otherKey > 0 { throw VaultError.wrongKey }
        // A crash can leave both a pending removal and the old file. Only finish removing
        // readable items still in Recently Deleted. A restored active item wins.
        if !readOnly, let removalStorage {
            let pending = try? removalStorage.pendingRemovals()
            removalsReadable = pending != nil
            removedSinceSync = pending ?? []
            for id in removedSinceSync {
                guard let item = opened[id] else { continue }
                if item.isDeleted {
                    try storage.remove(id: id)
                    opened[id] = nil
                } else {
                    try cancelRemovals([id])
                }
            }
        }
        self.key = key
        items = opened
        unreadableCount = skipped + otherKey
        isLocked = false
        lockChanges += 1
    }

    public func lock() {
        key = nil
        items = [:]
        unreadableCount = 0
        leakedHashes = []
        checkedLeakHashes = []
        removedSinceSync = []
        agentGrantList = []
        agentLog = []
        isLocked = true
        lockChanges += 1
        arrivals.removeAll()
    }

    // MARK: Lists

    public var entries: [VaultEntry] { sorted(items.values.filter { !$0.isDeleted }) }
    public var recentlyDeleted: [VaultEntry] { sorted(items.values.filter(\.isDeleted)) }

    /// Warnings for every login in the list, keyed by item. Logins the person hid warnings for,
    /// items in Recently Deleted, and notes have none. Views read this many times per redraw, so
    /// it's worked out once per change.
    public var securityIssues: [UUID: VaultSecurityIssue] {
        // A view that gets the kept answer must still hear about the next change.
        access(keyPath: \.items)
        access(keyPath: \.leakedHashes)
        if let knownIssues { return knownIssues }
        let issues = findSecurityIssues()
        knownIssues = issues
        return issues
    }

    public func entry(_ id: UUID) -> VaultEntry? { items[id].map(VaultEntry.init) }

    /// Logins to offer on a page: exact-host matches first, then the most recently changed.
    public func entries(for page: URL) -> [VaultEntry] {
        items.values
            .filter { $0.kind == .login && !$0.isDeleted }
            .compactMap { item in VaultSite.suggestion(item.sites, page: page).map { (item, $0) } }
            .sorted { ($0.1.match, $0.0.modifiedAt) > ($1.1.match, $1.0.modifiedAt) }
            .map { item, match in
                var entry = VaultEntry(item)
                entry.otherHost = match.otherHost
                return entry
            }
    }

    // MARK: Changes

    @discardableResult
    public func add(_ edit: VaultEdit, kind: VaultItem.Kind = .login) throws -> VaultEntry {
        try requireUnlocked()
        let item = try newItem(edit, kind: kind)
        try persist(item)
        return VaultEntry(item)
    }

    func newItem(_ edit: VaultEdit, kind: VaultItem.Kind) throws -> VaultItem {
        let date = now()
        var item = VaultItem(kind: kind, createdAt: date)
        item.apply(try Self.normalized(edit), at: date)
        if item.title.isEmpty, let host = item.sites.first.flatMap(URL.init(string:))?.host {
            item.title = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return item
    }

    /// How many items were dealt with, in order, and what stopped the rest.
    struct Written: Sendable {
        var count = 0
        /// Positions of those that arrived from elsewhere meanwhile, so they weren't added.
        var arrived: Set<Int> = []
        var failure: (any Error)?
    }

    /// Accounts and notes, to notice when an import and something else add the same one.
    final class Arrivals: Sendable {
        private enum Name: Hashable { case login(site: String, username: String), note(title: String, text: String) }
        private let names = Mutex<Set<Name>>([])

        private static func names(of item: VaultItem) -> [Name] {
            guard item.kind == .login else { return [.note(title: item.title, text: item.notes)] }
            let username = item.username.folding(options: .caseInsensitive, locale: nil)
            return (item.sites.isEmpty ? [""] : item.sites).map { .login(site: $0, username: username) }
        }
        func insert(_ item: VaultItem) { names.withLock { $0.formUnion(Self.names(of: item)) } }
        func contains(_ item: VaultItem) -> Bool { names.withLock { names in Self.names(of: item).contains { names.contains($0) } } }
        func removeAll() { names.withLock { $0 = [] } }
        var isEmpty: Bool { names.withLock { $0.isEmpty } }
    }

    /// Stops the import under way and those waiting. What is saved stays, and nothing is written after this.
    public func stopImports() {
        importStops += 1
        for writing in writings.values { writing.cancel() }
        for gate in gates.values { gate.close() }
    }

    /// Lets an import be stopped between two writes.
    private final class WriteGate: @unchecked Sendable {
        private let condition = NSCondition()
        private var closing: Date?, isWriting = false

        func write(_ save: () throws -> Void) throws {
            guard condition.withLock({ isWriting = closing == nil; return isWriting }) else { throw VaultError.locked }
            defer { condition.withLock { isWriting = false; condition.broadcast() } }
            try save()
        }
        /// Waits for the one small file being written. Only a disk that hangs takes longer, and doesn't hang Oriv.
        /// Locking again doesn't wait again.
        func close() {
            condition.withLock {
                let limit = closing ?? Date(timeIntervalSinceNow: 0.25)
                closing = limit
                while isWriting, condition.wait(until: limit) {}
            }
        }
    }

    /// Encrypts and writes new items off the main actor, then shows them all at once. Nothing else knows
    /// a new item yet, so nothing else can change or remove it meanwhile. Locking stops it. What was
    /// written by then stays, and is there after the next unlock. It ends early at an item that just arrived
    /// from elsewhere, and takes back one that arrived while it was being written.
    func addInBackground(_ new: [VaultItem]) async -> Written {
        guard let key else { return Written(failure: VaultError.locked) }
        guard !new.isEmpty else { return Written() }
        let started = lockChanges, storage = storage, id = UUID(), gate = WriteGate(), arrivals = arrivals
        let writing = Task.detached(priority: .userInitiated) {
            var written = Written()
            do {
                for item in new {
                    if arrivals.contains(item) { break }
                    let sealed = try SealedItem.seal(item, with: key)
                    try gate.write { try storage.save(sealed) }
                    written.count += 1
                }
            } catch { written.failure = error }
            return written
        }
        writings[id] = writing; gates[id] = gate
        var written = await writing.value
        writings[id] = nil; gates[id] = nil
        guard lockChanges == started else { written.failure = VaultError.locked; return written }
        for (index, item) in new.prefix(written.count).enumerated() where arrivals.contains(item) {
            if (try? storage.remove(id: item.id)) != nil { written.arrived.insert(index) }
        }
        let added = new.prefix(written.count).enumerated().filter { !written.arrived.contains($0.offset) }
        items.merge(added.map { ($0.element.id, $0.element) }) { current, _ in current }
        return written
    }

    public func update(_ id: UUID, with edit: VaultEdit) throws {
        var item = try existing(id)
        item.apply(try Self.normalized(edit), at: now())
        try persist(item)
    }

    /// Stores verification codes in one canonical form, and refuses ones that can't work.
    static func normalized(_ edit: VaultEdit) throws -> VaultEdit {
        guard let code = edit.oneTimeCode, !code.isEmpty else { return edit }
        guard let setup = OneTimeCodeSetup(code) else { throw VaultError.invalidCode }
        var edit = edit
        edit.oneTimeCode = setup.link
        return edit
    }

    public func moveToRecentlyDeleted(_ id: UUID) throws {
        var item = try existing(id)
        item.setDeleted(true, at: now())
        try persist(item)
    }

    public func restore(_ id: UUID) throws {
        var item = try existing(id)
        item.setDeleted(false, at: now())
        try persist(item)
        try cancelRemovals([id])
    }

    /// Removes an item for good. Only items already in Recently Deleted can go, and with `deletedAt`
    /// only while that is still the deletion meant: another device can recover, change and delete it again.
    /// Returns whether it went.
    @discardableResult
    public func deletePermanently(_ id: UUID, deletedAt: Date? = nil) throws -> Bool {
        let item = try existing(id)
        guard item.isDeleted, deletedAt == nil || item.deletedAt == deletedAt else { return false }
        try removePermanently([id])
        return true
    }

    /// Removes everything in Recently Deleted for good, or only the given items whose deletion is
    /// still the one given. Returns how many went.
    @discardableResult
    public func emptyRecentlyDeleted(_ deletions: [UUID: Date]? = nil) throws -> Int {
        let deleted = recentlyDeleted.filter { deletions == nil || deletions?[$0.id] == $0.deletedAt }.map(\.id)
        try removePermanently(deleted)
        return deleted.count
    }

    /// Removes items that have been in Recently Deleted for 30 days. Returns how many went.
    @discardableResult
    public func purgeExpired() throws -> Int { try purgeExpiredIDs().count }

    func purgeExpiredIDs() throws -> [UUID] {
        try requireUnlocked()
        let expired = items.values.filter(isExpired).map(\.id)
        try removePermanently(expired)
        return expired
    }

    private func removePermanently(_ ids: [UUID]) throws {
        guard !ids.isEmpty else { return }
        if tracksRemovals {
            guard removalsReadable else { throw CocoaError(.fileReadCorruptFile) }
            let pending = removedSinceSync.union(ids)
            try removalStorage?.savePendingRemovals(pending)
            removedSinceSync = pending
        }
        for id in ids { try removeLocally(id) }
    }

    /// Only a confirmed iCloud deletion or a deliberate restore cancels a removal.
    func cancelRemovals(_ ids: Set<UUID>) throws {
        guard !removedSinceSync.isDisjoint(with: ids) else { return }
        let pending = removedSinceSync.subtracting(ids)
        try removalStorage?.savePendingRemovals(pending)
        removedSinceSync = pending
    }

    func isExpired(_ item: VaultItem) -> Bool {
        (item.deletedAt ?? .distantFuture) <= now().addingTimeInterval(-Self.recentlyDeletedLifetime)
    }

    /// Takes in a copy of an item from another device, merging it field by field with ours.
    public func receive(_ sealed: SealedItem) throws {
        guard let key else { throw VaultError.locked }
        let incoming = try sealed.open(with: key)
        try persist(items[incoming.id].map { VaultItem.merge($0, incoming) } ?? incoming)
    }

    /// The sealed form of an item, for upload.
    public func sealed(_ id: UUID) throws -> SealedItem {
        guard let key else { throw VaultError.locked }
        return try SealedItem.seal(existing(id), with: key)
    }

    // MARK: Sync support

    var itemIDs: Set<UUID> { Set(items.keys) }
    var keyIdentifier: String? { key?.identifier }

    /// Seals the agent log with the vault key, bound to its purpose.
    func sealAgentLog(_ plaintext: Data) throws -> Data {
        guard let key else { throw VaultError.locked }
        let box = try AES.GCM.seal(plaintext, using: key.key, authenticating: Data("oriv.vault.agent-log|\(key.identifier)".utf8))
        guard let combined = box.combined else { throw VaultCryptoError.damaged }
        return combined
    }

    func openAgentLog(_ data: Data) throws -> Data {
        guard let key else { throw VaultError.locked }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key.key,
                                authenticating: Data("oriv.vault.agent-log|\(key.identifier)".utf8))
    }

    func open(_ sealed: SealedItem) throws -> VaultItem {
        guard let key else { throw VaultError.locked }
        return try sealed.open(with: key)
    }

    func item(_ id: UUID) -> VaultItem? { items[id] }
    var allItems: Dictionary<UUID, VaultItem>.Values { items.values }

    /// A keyed digest of an item's whole content, so sync can tell which items changed since
    /// they were last uploaded without keeping plaintext or a guessable hash.
    func fingerprint(of item: VaultItem) -> String? {
        guard let key else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(item) else { return nil }
        let macKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: key.key, info: Data("oriv.vault.fingerprint".utf8), outputByteCount: 32)
        return Data(HMAC<SHA256>.authenticationCode(for: data, using: macKey)).base64EncodedString()
    }

    /// Drops an item from this device only, when another device removed it for good.
    func removeLocally(_ id: UUID) throws {
        try requireUnlocked()
        try storage.remove(id: id)
        items[id] = nil
    }

    // MARK: Secrets

    /// Shows a password to the person. Agents are always refused.
    public func reveal(_ id: UUID, for requester: VaultRequester) throws -> String {
        let item = try existing(id)
        switch requester {
        case .agent: throw VaultAccessError.agentsCannotReadSecrets
        case .person(let proof): try requireFresh(proof)
        }
        return item.password
    }

    /// Notes and history dates for the person's Passwords window, which they unlocked with
    /// Touch ID. Agents are always refused. History passwords stay behind `revealHistory`.
    public func details(_ id: UUID, for requester: VaultRequester) throws -> VaultItemDetails {
        let item = try existing(id)
        guard case .person = requester else { throw VaultAccessError.agentsCannotReadSecrets }
        return VaultItemDetails(notes: item.notes, createdAt: item.createdAt,
                                passwordChanges: item.passwordHistory.map(\.replacedAt))
    }

    /// Shows a replaced password from a login's history, newest first. Same rules as `reveal`.
    public func revealHistory(_ id: UUID, at index: Int, for requester: VaultRequester) throws -> String {
        let item = try existing(id)
        switch requester {
        case .agent: throw VaultAccessError.agentsCannotReadSecrets
        case .person(let proof): try requireFresh(proof)
        }
        guard item.passwordHistory.indices.contains(index) else { throw VaultError.notFound }
        return item.passwordHistory[index].password
    }

    /// Forgets a login's replaced passwords, on every device it syncs to. The current password stays.
    public func clearHistory(_ id: UUID) throws {
        var item = try existing(id)
        guard !item.passwordHistory.isEmpty else { return }
        item.clearHistory(at: now())
        try persist(item)
    }

    /// Shows the strong password waiting to be confirmed. Same rules as `reveal`.
    public func revealPending(_ id: UUID, for requester: VaultRequester) throws -> String {
        let item = try existing(id)
        switch requester {
        case .agent: throw VaultAccessError.agentsCannotReadSecrets
        case .person(let proof): try requireFresh(proof)
        }
        guard !item.pendingPassword.isEmpty else { throw VaultError.notFound }
        return item.pendingPassword
    }

    /// The website took the new password: it becomes the login's password, and the old one
    /// moves into the history.
    public func confirmPending(_ id: UUID) throws {
        let item = try existing(id)
        guard !item.pendingPassword.isEmpty else { throw VaultError.notFound }
        try update(id, with: VaultEdit(password: item.pendingPassword))
    }

    /// The website didn't take the new password. It moves into the history, so a wrong answer
    /// can still be undone.
    public func discardPending(_ id: UUID) throws {
        var item = try existing(id)
        guard !item.pendingPassword.isEmpty else { return }
        item.discardPendingPassword(at: now())
        try persist(item)
    }

    /// The current verification code, for the person's open Passwords window. Agents are refused.
    public func oneTimeCode(_ id: UUID, for requester: VaultRequester) throws -> VaultOneTimeCode? {
        let item = try existing(id)
        guard case .person = requester else { throw VaultAccessError.agentsCannotReadSecrets }
        return Self.code(for: item, at: now())
    }

    /// The setup link, to edit or move a login's codes. Same rules as `reveal`.
    public func oneTimeCodeLink(_ id: UUID, for requester: VaultRequester) throws -> String {
        let item = try existing(id)
        switch requester {
        case .agent: throw VaultAccessError.agentsCannotReadSecrets
        case .person(let proof): try requireFresh(proof)
        }
        return item.oneTimeCode
    }

    /// Logins with verification codes to offer on a page, best match first.
    public func codeEntries(for page: URL) -> [VaultEntry] {
        entries(for: page).filter(\.hasOneTimeCode)
    }

    /// Releases a verification code for filling into `page`: the same site and presence rules
    /// as `credential`, and agents are refused until per-site agent grants exist.
    public func oneTimeCode(_ id: UUID, for page: URL, requester: VaultRequester) throws -> VaultOneTimeCode {
        let item = try existing(id)
        guard item.kind == .login, !item.isDeleted else { throw VaultAccessError.notALogin }
        guard VaultSite.bestMatch(item.sites, page: page) != nil else { throw VaultAccessError.siteMismatch }
        switch requester {
        case .agent(let agent): try requireGrant(agent, page: page, item: item, action: .filledCode)
        case .person(let proof): try requireFresh(proof)
        }
        guard let code = Self.code(for: item, at: now()) else { throw VaultError.notFound }
        return code
    }

    /// How long to wait before asking for a login's code to fill, or nil when it can be filled now.
    public func codeFillDelay(_ id: UUID) -> TimeInterval? {
        guard let item = item(id), let code = Self.code(for: item, at: now()) else { return nil }
        return code.fillDelay(at: now())
    }

    private static func code(for item: VaultItem, at date: Date) -> VaultOneTimeCode? {
        guard let setup = OneTimeCodeSetup(item.oneTimeCode) else { return nil }
        let code = setup.code(at: date)
        guard !code.isEmpty else { return nil }
        return VaultOneTimeCode(code: code, expiresAt: setup.expiry(after: date), period: setup.period)
    }

    /// Releases a login for filling into `page`, only if the page is on one of its sites.
    /// Agent fills are refused until per-site agent grants exist.
    public func credential(_ id: UUID, for page: URL, requester: VaultRequester) throws -> VaultCredential {
        let item = try existing(id)
        guard item.kind == .login, !item.isDeleted else { throw VaultAccessError.notALogin }
        guard VaultSite.bestMatch(item.sites, page: page) != nil, let origin = VaultSite.origin(of: page) else {
            throw VaultAccessError.siteMismatch
        }
        switch requester {
        // Oriv fills the login into the agent's page itself; the agent is only told it worked.
        case .agent(let agent): try requireGrant(agent, page: page, item: item, action: .filled)
        case .person(let proof): try requireFresh(proof)
        }
        return VaultCredential(itemID: id, origin: origin, username: item.username, password: item.password)
    }

    // MARK: Private

    func requireUnlocked() throws { if isLocked { throw VaultError.locked } }

    func existing(_ id: UUID) throws -> VaultItem {
        try requireUnlocked()
        guard let item = items[id] else { throw VaultError.notFound }
        return item
    }

    func requireFresh(_ proof: PresenceProof) throws {
        let age = now().timeIntervalSince(proof.verifiedAt)
        guard age >= -5, age <= Self.presenceLifetime else { throw VaultAccessError.presenceRequired }
    }

    /// Writes first, then updates memory, so a failed write never leaves the two different.
    func persist(_ item: VaultItem) throws {
        guard let key else { throw VaultError.locked }
        try storage.save(SealedItem.seal(item, with: key))
        items[item.id] = item
        if isImporting, !item.isDeleted { arrivals.insert(item) }
    }

    private func sorted(_ values: some Sequence<VaultItem>) -> [VaultEntry] {
        values.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }.map(VaultEntry.init)
    }
}
