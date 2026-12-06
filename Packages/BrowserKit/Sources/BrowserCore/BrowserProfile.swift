import Foundation

public enum ProfileColor: String, Codable, CaseIterable, Sendable {
    case mulberry, ocean, fern, amber, slate
}
/// The five original profile symbols. Versions of Oriv before 0.30.6 can read only these, so every
/// profile keeps one, alongside any newer `ProfileIcon`.
public enum ProfileSymbol: String, Codable, CaseIterable, Sendable {
    case person = "person.crop.circle", work = "briefcase", study = "graduationcap", travel = "globe", creative = "paintbrush"
}

/// A profile's icon: one of `ProfileIcon.symbols`, or a single emoji.
public struct ProfileIcon: Codable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case symbol(String)
        case emoji(String)
    }
    public let rawValue: String
    public let kind: Kind

    public init?(rawValue: String) {
        if Self.symbols.contains(rawValue) { kind = .symbol(rawValue) }
        else if Self.isSingleEmoji(rawValue) { kind = .emoji(rawValue) }
        else { return nil }
        self.rawValue = rawValue
    }
    public init(_ symbol: ProfileSymbol) { rawValue = symbol.rawValue; kind = .symbol(symbol.rawValue) }
    public static func emoji(_ value: String) -> ProfileIcon? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return isSingleEmoji(trimmed) ? ProfileIcon(rawValue: trimmed) : nil
    }
    public var isEmoji: Bool { if case .emoji = kind { true } else { false } }
    /// The original symbol to save for older versions, when this icon is one of them.
    public var legacySymbol: ProfileSymbol? { ProfileSymbol(rawValue: rawValue) }

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        guard let icon = ProfileIcon(rawValue: value) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown profile icon"))
        }
        self = icon
    }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer(); try container.encode(rawValue)
    }

    /// SF Symbols offered for profiles, in picker order. The first five are the original symbols.
    public static let symbols: [String] = ProfileSymbol.allCases.map(\.rawValue) + [
        "house", "building.2", "laptopcomputer", "chevron.left.forwardslash.chevron.right", "hammer",
        "book", "books.vertical", "pencil", "lightbulb", "atom",
        "heart", "star", "sparkles", "bolt", "flame",
        "leaf", "pawprint", "sun.max", "moon", "cloud",
        "airplane", "car", "map", "bag", "cart",
        "gamecontroller", "music.note", "film", "camera", "theatermasks",
        "dumbbell", "figure.run", "fork.knife", "cup.and.saucer", "gift",
        "banknote", "chart.line.uptrend.xyaxis", "stethoscope", "lock", "flag",
    ]

    /// Emoji offered first in the icon picker, in picker order. Any other single emoji works too.
    public static let suggestedEmoji: [String] = [
        "🍉", "🚀", "💼", "🎨", "🧪", "📚", "🛠️", "🌍", "🔬", "🎯",
        "⚡", "🌙", "🔥", "🧠", "📦", "🎵", "🐙", "🌸", "💡", "🏠",
        "☕", "🎮", "✈️", "🛰️", "🌿", "🐶", "💰", "🏃", "🍕", "❤️",
    ]

    /// The first suggested emoji no profile in `used` has, for a new profile.
    public static func unusedSuggestion(avoiding used: [ProfileIcon]) -> ProfileIcon {
        let taken = Set(used.map(\.rawValue))
        let value = suggestedEmoji.first { !taken.contains($0) } ?? suggestedEmoji[0]
        return ProfileIcon(rawValue: value)!
    }

    /// One character drawn as emoji: a single grapheme that has emoji presentation, by default
    /// or through a variation selector, keycap or joiner sequence.
    public static func isSingleEmoji(_ value: String) -> Bool {
        guard value.count == 1, value.unicodeScalars.count <= 16, let first = value.unicodeScalars.first else { return false }
        let scalars = value.unicodeScalars
        guard first.properties.isEmoji else { return false }
        return first.properties.isEmojiPresentation || scalars.count > 1
    }
}

public struct BrowserProfile: Identifiable, Codable, Equatable, Sendable {
    public static let personalID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    public let id: UUID
    public var name: String
    public var color: ProfileColor
    /// The original symbol. Older versions read this; newer ones show `icon` when it is set.
    public var symbol: ProfileSymbol
    /// Added in 0.30.6. An unreadable value is ignored rather than failing the whole profile list.
    public var icon: ProfileIcon?
    public let createdAt: Date
    public var archivedAt: Date?
    public var isPersonal: Bool { id == Self.personalID }
    /// What to draw for this profile.
    public var displayIcon: ProfileIcon { icon ?? ProfileIcon(symbol) }
    public init(id: UUID = UUID(), name: String, color: ProfileColor = .mulberry, symbol: ProfileSymbol = .person) {
        self.id = id; self.name = name; self.color = color; self.symbol = symbol; createdAt = .now
    }
    public init(id: UUID = UUID(), name: String, color: ProfileColor = .mulberry, icon: ProfileIcon) {
        self.init(id: id, name: name, color: color, symbol: .person)
        setIcon(icon)
    }
    /// Sets the icon, and the original symbol when the icon is one of them. Other icons keep the
    /// previous original symbol, so older versions show what they showed before. The icon is
    /// always stored, so a synced change back to an original symbol replaces an emoji.
    public mutating func setIcon(_ icon: ProfileIcon) {
        if let legacy = icon.legacySymbol { symbol = legacy }
        self.icon = icon
    }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        color = try container.decode(ProfileColor.self, forKey: .color)
        symbol = try container.decode(ProfileSymbol.self, forKey: .symbol)
        icon = try? container.decodeIfPresent(ProfileIcon.self, forKey: .icon)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        archivedAt = try container.decodeIfPresent(Date.self, forKey: .archivedAt)
    }
    public static var personal: BrowserProfile { BrowserProfile(id: personalID, name: "Personal") }
    public func directory(in root: URL) -> URL {
        isPersonal ? root : root.appendingPathComponent("Profiles", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
    }
    public func defaultsName(bundleID: String) -> String? { isPersonal ? nil : "\(bundleID).profile.\(id.uuidString)" }

}

public struct ProfileRegistry: Codable, Equatable, Sendable {
    public var version = 1
    public var profiles: [BrowserProfile]
    public var activeID: UUID
    public init(profiles: [BrowserProfile] = [.personal], activeID: UUID = BrowserProfile.personalID) {
        self.profiles = profiles; self.activeID = activeID
    }
    public func validated() throws -> Self {
        guard version == 1 else { throw ProfileError.unsupportedVersion }
        guard !profiles.isEmpty, profiles.count <= 100,
              Set(profiles.map(\.id)).count == profiles.count,
              profiles.contains(where: { $0.isPersonal && $0.archivedAt == nil }),
              profiles.contains(where: { $0.id == activeID && $0.archivedAt == nil }),
              profiles.allSatisfy({ Self.validName($0.name) }),
              Set(profiles.map { $0.name.lowercased() }).count == profiles.count else { throw ProfileError.invalidRegistry }
        return self
    }
    public static func validName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 40 && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
            && name.rangeOfCharacter(from: .controlCharacters) == nil
    }
}
public enum ProfileError: LocalizedError {
    case invalidRegistry, unsupportedVersion, invalidName, duplicateName, missing, protectedProfile
    public var errorDescription: String? {
        switch self {
        case .invalidRegistry: "The profile list couldn’t be read. Its files have been preserved. Profile changes are paused."
        case .unsupportedVersion: "These profiles need a newer version of Oriv. Their files have been preserved."
        case .invalidName: "Use a profile name of 1–40 characters without line breaks."
        case .duplicateName: "A profile already uses this name. Choose another name, including archived profiles."
        case .missing: "This profile is unavailable. Restore it from Profiles if it is archived."
        case .protectedProfile: "Switch away from this profile before archiving it. The original Personal profile is always retained."
        }
    }
}

/// Only metadata is stored here. Existing Personal data stays at its legacy paths.
public struct ProfileRegistryStore: Sendable {
    public let fileURL: URL
    public var backupURL: URL { fileURL.appendingPathExtension("backup") }
    public init(fileURL: URL) { self.fileURL = fileURL }
    public func load() throws -> (registry: ProfileRegistry, recovered: Bool) {
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            if FileManager.default.fileExists(atPath: backupURL.path) { return (try read(backupURL), true) }
            return (ProfileRegistry(), false)
        }
        do { return (try read(fileURL), false) }
        catch ProfileError.unsupportedVersion { throw ProfileError.unsupportedVersion }
        catch {
            if let backup = try? read(backupURL) { return (backup, true) }
            throw ProfileError.invalidRegistry
        }
    }
    public func save(_ registry: ProfileRegistry, preservingPrevious: Bool = true) throws {
        _ = try registry.validated()
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !preservingPrevious { try write(registry, to: backupURL) }
        else if let old = try? read(fileURL) { try write(old, to: backupURL) }
        try write(registry, to: fileURL)
    }
    private func read(_ url: URL) throws -> ProfileRegistry {
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 1_000_000 else { throw ProfileError.invalidRegistry }
        return try JSONDecoder().decode(ProfileRegistry.self, from: Data(contentsOf: url)).validated()
    }
    private func write(_ value: ProfileRegistry, to url: URL) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
