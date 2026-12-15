import Foundation

/// Sites where Oriv leaves ad and tracker blocking off unless the person turns it on.
/// Some streaming services lock accounts, stop playback or forbid blocking in their
/// terms when they see blocked ads or missing playback reports. The list is bundled
/// data (`Resources/Privacy/site-compatibility.json`) and ships with app updates.
public enum SiteCompatibility {
    public enum Reason: String, Decodable, Sendable {
        case accountLock = "account-lock", terms, playback
    }

    public struct Site: Decodable, Sendable, Equatable {
        public let domain: String
        public let name: String
        public let reason: Reason

        public var note: String {
            switch reason {
            case .accountLock: "Off by default: \(name) can lock accounts that block its ads or playback reports."
            case .terms: "Off by default: \(name)'s terms don't allow blocking its ads."
            case .playback: "Off by default: \(name) can stop playback when it detects blocking."
            }
        }
    }

    private struct Dataset: Decodable { let sites: [Site] }

    public static let sites: [Site] = {
        guard let url = Bundle.module.url(forResource: "site-compatibility", withExtension: "json", subdirectory: "Privacy"),
              let data = try? Data(contentsOf: url),
              let dataset = try? JSONDecoder().decode(Dataset.self, from: data) else { return [] }
        return dataset.sites.filter { !$0.domain.isEmpty && $0.domain == $0.domain.lowercased() }
    }()

    private static let byDomain = Dictionary(sites.map { ($0.domain, $0) }, uniquingKeysWith: { first, _ in first })

    /// The listed site for a host or any of its parent domains.
    public static func site(forHost host: String?) -> Site? {
        guard var candidate = host?.lowercased(), !candidate.isEmpty else { return nil }
        while true {
            if let site = byDomain[candidate] { return site }
            guard let dot = candidate.firstIndex(of: ".") else { return nil }
            candidate = String(candidate[candidate.index(after: dot)...])
        }
    }
}
