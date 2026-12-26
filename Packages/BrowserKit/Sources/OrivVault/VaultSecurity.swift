import CryptoKit
import Foundation

/// What's wrong with a login's password. Worked out inside the vault, so no password or hash of
/// one leaves it; callers see only these flags.
public struct VaultSecurityIssue: Equatable, Sendable {
    public var isWeak = false
    /// How many other logins use the same password.
    public var reusedWith = 0
    /// The password appears in a known data leak. Only set after a leak check the person turned on.
    public var isLeaked = false

    public init(isWeak: Bool = false, reusedWith: Int = 0, isLeaked: Bool = false) {
        self.isWeak = isWeak
        self.reusedWith = reusedWith
        self.isLeaked = isLeaked
    }

    public var isReused: Bool { reusedWith > 0 }
    public var isEmpty: Bool { !isWeak && !isReused && !isLeaked }
    /// Leaked first, then reused, then weak, like Apple Passwords.
    public var severity: Int { isLeaked ? 3 : isReused ? 2 : isWeak ? 1 : 0 }
}

/// Spots passwords that are easy to guess: short, common, a run like `abcd1234`, or built from
/// only a few kinds of character. It errs toward calling a password weak.
public enum PasswordStrength {
    /// Rough bits of entropy below which a password counts as weak.
    static let weakBits = 45.0

    public static func isWeak(_ password: String) -> Bool {
        guard !password.isEmpty else { return false }
        let characters = Array(password)
        if characters.count < 8 { return true }
        if Set(characters).count <= max(3, characters.count / 4) { return true }
        let lower = password.lowercased()
        let core = String(lower.trimmingCharacters(in: CharacterSet.letters.inverted))
        if common.contains(lower) || (core.count >= 4 && common.contains(core)) { return true }
        if isPattern(lower) { return true }
        return bits(password) < weakBits
    }

    /// Length times the size of the alphabet it draws from.
    static func bits(_ password: String) -> Double {
        var pool = 0
        if password.contains(where: \.isLowercase) { pool += 26 }
        if password.contains(where: \.isUppercase) { pool += 26 }
        if password.contains(where: \.isNumber) { pool += 10 }
        if password.contains(where: { !$0.isLetter && !$0.isNumber }) { pool += 33 }
        return Double(password.count) * log2(Double(max(pool, 2)))
    }

    /// The whole password is a keyboard row, an alphabet or number run, or one short piece repeated.
    static func isPattern(_ password: String) -> Bool {
        let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm", "1234567890", "abcdefghijklmnopqrstuvwxyz", "0987654321"]
        if rows.contains(where: { $0.contains(password) || String($0.reversed()).contains(password) }) { return true }
        let characters = Array(password)
        for size in 1...max(1, characters.count / 2) where characters.count % size == 0 {
            let piece = characters[0..<size]
            if stride(from: 0, to: characters.count, by: size).allSatisfy({ characters[$0..<$0 + size] == piece }) { return true }
        }
        // Mostly one ascending or descending run, like `abcd1234` or `98765432`.
        let scalars = password.unicodeScalars.map(\.value)
        let steps = zip(scalars, scalars.dropFirst()).filter { abs(Int($1) - Int($0)) == 1 }.count
        return Double(steps) >= Double(scalars.count - 1) * 0.75
    }

    /// The most common passwords and the words they're built on.
    static let common: Set<String> = [
        "password", "passw0rd", "p@ssword", "p@ssw0rd", "123456", "12345678", "123456789", "1234567890", "qwerty",
        "qwertyuiop", "abc123", "111111", "123123", "letmein", "welcome", "monkey", "dragon", "iloveyou", "admin",
        "administrator", "login", "master", "sunshine", "princess", "football", "baseball", "soccer", "hockey",
        "starwars", "superman", "batman", "trustno1", "shadow", "michael", "jennifer", "jordan", "hunter", "ranger",
        "harley", "charlie", "freedom", "whatever", "qazwsx", "zaq12wsx", "computer", "internet", "secret",
        "summer", "winter", "spring", "autumn", "changeme", "default", "guest", "hello", "access", "flower",
        "cheese", "cookie", "chocolate", "pokemon", "minecraft", "fortnite", "liverpool", "chelsea", "arsenal",
        "samsung", "google", "apple", "iphone", "facebook", "instagram", "linkedin", "twitter", "youtube",
        "mustang", "corvette", "ferrari", "porsche", "matrix", "killer", "pepper", "ginger", "buster", "tigger",
        "love", "lovely", "angel", "baby", "family", "forever", "india", "london", "paris", "america", "canada",
        "qwerty123", "1q2w3e4r", "1qaz2wsx", "asdfgh", "asdfghjkl", "zxcvbnm", "passport", "mypassword",
        "password1", "password123", "welcome1", "letmein1", "test", "testing", "demo", "user", "root", "oracle",
    ]
}

extension Vault {
    /// Looks at every login's password. Read `securityIssues`, which keeps the answer.
    func findSecurityIssues() -> [UUID: VaultSecurityIssue] {
        let logins = activeLogins
        var groups: [String: Int] = [:]
        for item in logins { groups[item.password, default: 0] += 1 }
        var issues: [UUID: VaultSecurityIssue] = [:]
        for item in logins where !item.hidesSecurityWarnings {
            #if DEBUG
            securityChecks += 1
            #endif
            var issue = VaultSecurityIssue()
            issue.isWeak = PasswordStrength.isWeak(item.password)
            issue.reusedWith = (groups[item.password] ?? 1) - 1
            issue.isLeaked = !leakedHashes.isEmpty && leakedHashes.contains(Self.leakHash(item.password))
            if !issue.isEmpty { issues[item.id] = issue }
        }
        return issues
    }

    /// The 5-character SHA-1 prefixes to ask a leak service about. Each prefix is shared by
    /// hundreds of thousands of passwords, so the service learns nothing about which one is
    /// here (k-anonymity). Prefixes already checked this session are left out unless `all`.
    public func leakCheckPrefixes(all: Bool = false) -> Set<String> {
        Set(activeLogins.map { Self.leakHash($0.password) }
            .filter { all || !checkedLeakHashes.contains($0) }
            .map { String($0.prefix(5)) })
    }

    /// Records what the leak service returned for each prefix: the hash suffixes it knows.
    /// Matching happens here, so full hashes never leave the vault.
    public func recordLeakCheck(_ ranges: [String: Set<String>]) {
        var leaked = leakedHashes
        var checked = checkedLeakHashes
        for hash in Set(activeLogins.map { Self.leakHash($0.password) }) {
            let prefix = String(hash.prefix(5))
            guard let suffixes = ranges[prefix] else { continue }
            checked.insert(hash)
            if suffixes.contains(String(hash.dropFirst(5))) { leaked.insert(hash) } else { leaked.remove(hash) }
        }
        leakedHashes = leaked
        checkedLeakHashes = checked
    }

    /// Forgets leak results, for when the person turns the check off.
    public func clearLeakCheck() {
        leakedHashes = []
        checkedLeakHashes = []
    }

    private var activeLogins: [VaultItem] {
        allItems.filter { $0.kind == .login && !$0.isDeleted && !$0.password.isEmpty }
    }

    static func leakHash(_ password: String) -> String {
        Insecure.SHA1.hash(data: Data(password.utf8)).map { String(format: "%02X", $0) }.joined()
    }
}

/// Reads a range response from a Pwned Passwords–style service: lines of `SUFFIX:COUNT`.
/// Padding lines with a count of 0 are dropped.
public enum LeakRangeResponse {
    public static func suffixes(from text: String) -> Set<String> {
        Set(text.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: ":")
            guard parts.count == 2, let count = Int(parts[1].trimmingCharacters(in: .whitespaces)), count > 0 else { return nil }
            return parts[0].trimmingCharacters(in: .whitespaces).uppercased()
        })
    }
}
