#if os(macOS)
import BrowserCore
import CryptoKit
import Foundation

/// An extension Oriv has tested, pinned to the exact file its maker published.
/// Oriv runs nothing outside this list, so dropping a version here also stops it.
public struct ListedExtension: Identifiable, Equatable, Sendable {
    public enum Reach: Equatable, Sendable {
        case everySite
        case sites([String])
    }
    public let id: String
    public let name: String
    public let maker: String
    public let summary: String
    /// What it can see, in the words shown before it's added.
    public let access: String
    public let reach: Reach
    public let version: String
    public let homepage: URL
    let download: URL
    let size: Int
    let sha256: String

    public func reaches(_ url: URL) -> Bool {
        guard AddressResolver.isWebURL(url), let host = url.host()?.lowercased() else { return false }
        return switch reach {
        case .everySite: true
        case .sites(let sites): sites.contains { host == $0 || host.hasSuffix("." + $0) }
        }
    }

    public static let all: [ListedExtension] = [
        .init(id: "dark-reader", name: "Dark Reader", maker: "Dark Reader Ltd",
              summary: "Gives bright websites a dark look you can adjust.",
              access: "Reads and changes every page you open outside private tabs, including what you type. Gets its news from darkreader.org.",
              reach: .everySite, version: "4.9.138", homepage: URL(string: "https://darkreader.org/")!,
              download: URL(string: "https://github.com/darkreader/darkreader/releases/download/v4.9.138/darkreader-chrome-mv3.zip")!,
              size: 858_868, sha256: "78670b6509aa75776e21d85d9587cb8e9c77450df98dc17d46f05e4c2ed1ab19"),
        .init(id: "sponsorblock", name: "SponsorBlock", maker: "Ajay Ramachandran",
              summary: "Skips sponsor messages inside YouTube videos.",
              access: "Reads and changes YouTube pages, and asks sponsor.ajay.app about the videos you watch.",
              reach: .sites(["youtube.com", "youtube-nocookie.com"]), version: "6.1.7", homepage: URL(string: "https://sponsor.ajay.app/")!,
              download: URL(string: "https://github.com/ajayyy/SponsorBlock/releases/download/6.1.7/SafariExtension.zip")!,
              size: 1_843_696, sha256: "f2f4d67467ca61161f38d65668539cbda0ada0df179459038a52fd4007a11b17"),
        .init(id: "obsidian-web-clipper", name: "Obsidian Web Clipper", maker: "Obsidian",
              summary: "Saves articles and highlights to your Obsidian notes.",
              access: "Reads and changes every page you open outside private tabs, including what you type. It can get more about a page you save from the web.",
              reach: .everySite, version: "1.8.6", homepage: URL(string: "https://obsidian.md/clipper")!,
              download: URL(string: "https://github.com/obsidianmd/obsidian-clipper/releases/download/1.8.6/obsidian-web-clipper-1.8.6-safari.zip")!,
              size: 4_440_935, sha256: "39723a1c9f060ef14e00a9d2bf7615a12a39b1b5bb8f2ec33fd6770c80a0145a"),
    ]
}

/// Downloads, checks, unpacks and finds listed extensions in a profile's folder.
enum ExtensionStore {
    private static let marker = ".oriv-installed"

    /// Anonymous: nothing about the person or the profile goes with the request.
    static func fetch(_ url: URL) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        let (data, response) = try await URLSession(configuration: configuration).data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    /// Unpacks `archive` only when it is exactly the file Oriv tested.
    static func install(_ archive: Data, _ item: ListedExtension, into directory: URL) throws -> URL {
        guard archive.count == item.size,
              SHA256.hash(data: archive).map({ String(format: "%02x", $0) }).joined() == item.sha256 else {
            throw ExtensionArchiveError.changed
        }
        let files = try ZipArchive.entries(archive)
        guard files.contains(where: { $0.path == "manifest.json" }) else { throw ExtensionArchiveError.invalidArchive("no manifest") }
        let manager = FileManager.default
        let root = directory.appendingPathComponent(item.id, isDirectory: true)
        let staging = root.appendingPathComponent(".new-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: staging) }
        for file in files {
            let destination = staging.appendingPathComponent(file.path)
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.data.write(to: destination)
        }
        // Written last, so an interrupted copy never counts as added.
        try Data(item.version.utf8).write(to: staging.appendingPathComponent(marker))
        let folder = root.appendingPathComponent(item.version, isDirectory: true)
        if manager.fileExists(atPath: folder.path) { try manager.removeItem(at: folder) }
        try manager.moveItem(at: staging, to: folder)
        for other in (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            where other.lastPathComponent != item.version { try? manager.removeItem(at: other) }
        return folder
    }

    /// The version of `item` in this profile, and where it is.
    static func installed(_ item: ListedExtension, in directory: URL) -> (version: String, folder: URL)? {
        let root = directory.appendingPathComponent(item.id, isDirectory: true)
        for folder in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(marker)),
                  let version = String(data: data, encoding: .utf8), version == folder.lastPathComponent else { continue }
            return (version, folder)
        }
        return nil
    }

    static func remove(_ item: ListedExtension, from directory: URL) throws {
        let root = directory.appendingPathComponent(item.id, isDirectory: true)
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }
}
#endif
