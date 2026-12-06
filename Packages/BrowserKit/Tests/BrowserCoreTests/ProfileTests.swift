import Foundation
import Testing
@testable import BrowserCore

struct ProfileTests {
    @Test func personalKeepsLegacyPathsAndNewProfilesHaveDisjointNamespaces() {
        let root = URL(fileURLWithPath: "/synthetic/Oriv"), personal = BrowserProfile.personal
        let work = BrowserProfile(name: "Work"), study = BrowserProfile(name: "Study")
        #expect(personal.directory(in: root) == root)
        #expect(personal.defaultsName(bundleID: "test.oriv") == nil)
        #expect(work.directory(in: root) != study.directory(in: root))
        #expect(work.defaultsName(bundleID: "test.oriv") != study.defaultsName(bundleID: "test.oriv"))
    }
    @Test func invalidRegistriesCannotSilentlySelectAnotherProfile() throws {
        var registry = ProfileRegistry()
        registry.activeID = UUID()
        #expect(throws: ProfileError.self) { try registry.validated() }
        registry = ProfileRegistry(); registry.profiles[0].archivedAt = .now
        #expect(throws: ProfileError.self) { try registry.validated() }
        registry = ProfileRegistry(); registry.profiles.append(registry.profiles[0])
        #expect(throws: ProfileError.self) { try registry.validated() }
        #expect(!ProfileRegistry.validName("Name\nother"))
        #expect(!ProfileRegistry.validName(String(repeating: "a", count: 41)))
    }
    @Test func registryRecoveryAndFutureFormatsPreserveOriginalData() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProfileRegistryStore(fileURL: root.appendingPathComponent("profiles.json"))
        try store.save(ProfileRegistry())
        var next = ProfileRegistry(); next.profiles.append(BrowserProfile(name: "Research"))
        try store.save(next)
        try Data("broken".utf8).write(to: store.fileURL)
        #expect(try store.load().recovered)
        #expect(try store.load().registry.profiles.count == 1)
        next.version = 100
        let future = try JSONEncoder().encode(next)
        try future.write(to: store.fileURL)
        #expect(throws: ProfileError.self) { try store.load() }
        #expect(try Data(contentsOf: store.fileURL) == future)
    }
    @Test func profileIconsAcceptOfferedSymbolsAndSingleEmojiOnly() throws {
        #expect(ProfileIcon.symbols.count == Set(ProfileIcon.symbols).count)
        #expect(Array(ProfileIcon.symbols.prefix(5)) == ProfileSymbol.allCases.map(\.rawValue))
        #expect(ProfileIcon(rawValue: "house")?.kind == .symbol("house"))
        #expect(ProfileIcon(rawValue: "trash") == nil)
        for emoji in ["🦊", "👩🏽‍💻", "🏳️‍🌈", "❤️", "1️⃣", "🇮🇳"] {
            #expect(ProfileIcon.emoji(emoji)?.kind == .emoji(emoji), "\(emoji)")
        }
        for text in ["", "a", "1", "#", "🦊🦊", "ab", "❤"] {
            #expect(ProfileIcon.emoji(text) == nil, "\(text)")
        }
        #expect(ProfileIcon.emoji(" 🦊\n") == ProfileIcon(rawValue: "🦊"))
    }
    @Test func suggestedEmojiAreSingleEmojiAndNewProfilesGetAnUnusedOne() throws {
        #expect(ProfileIcon.suggestedEmoji.count == Set(ProfileIcon.suggestedEmoji).count)
        for emoji in ProfileIcon.suggestedEmoji {
            #expect(ProfileIcon(rawValue: emoji)?.kind == .emoji(emoji), "\(emoji)")
        }
        let first = try #require(ProfileIcon(rawValue: ProfileIcon.suggestedEmoji[0]))
        let second = try #require(ProfileIcon(rawValue: ProfileIcon.suggestedEmoji[1]))
        #expect(ProfileIcon.unusedSuggestion(avoiding: [ProfileIcon(.person)]) == first)
        #expect(ProfileIcon.unusedSuggestion(avoiding: [first, ProfileIcon(.work)]) == second)
        let all = ProfileIcon.suggestedEmoji.compactMap(ProfileIcon.init(rawValue:))
        #expect(ProfileIcon.unusedSuggestion(avoiding: all) == first)
    }
    @Test func newIconsKeepAnOriginalSymbolForOlderVersions() throws {
        var profile = BrowserProfile(name: "Travel", symbol: .travel)
        profile.setIcon(try #require(ProfileIcon.emoji("🦊")))
        #expect(profile.symbol == .travel)
        #expect(profile.displayIcon.kind == .emoji("🦊"))
        profile.setIcon(ProfileIcon(.work))
        #expect(profile.symbol == .work)
        #expect(profile.displayIcon == ProfileIcon(.work))

        // What an older version stored still loads, and shows its symbol.
        var registry = ProfileRegistry(); registry.profiles.append(BrowserProfile(name: "Old", symbol: .study))
        let old = try JSONEncoder().encode(registry)
        let loaded = try JSONDecoder().decode(ProfileRegistry.self, from: old)
        #expect(loaded.profiles[1].displayIcon == ProfileIcon(.study))

        // An older version reads the new format: the "icon" key is ignored and the symbol remains valid.
        registry.profiles[1].setIcon(try #require(ProfileIcon.emoji("🎒")))
        let encoded = try JSONEncoder().encode(registry)
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let stored = try #require((json["profiles"] as? [[String: Any]])?.last)
        #expect(stored["symbol"] as? String == ProfileSymbol.study.rawValue)
        #expect(stored["icon"] as? String == "🎒")
        #expect(try JSONDecoder().decode(ProfileRegistry.self, from: encoded) == registry)

        // An icon this version can't show is dropped, not the whole profile list.
        let unknown = String(decoding: encoded, as: UTF8.self).replacingOccurrences(of: "\"🎒\"", with: "\"future.symbol\"")
        let recovered = try JSONDecoder().decode(ProfileRegistry.self, from: Data(unknown.utf8))
        #expect(recovered.profiles[1].icon == nil)
        #expect(recovered.profiles[1].displayIcon == ProfileIcon(.study))
    }
}
