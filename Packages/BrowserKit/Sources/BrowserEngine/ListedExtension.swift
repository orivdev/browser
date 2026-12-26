#if os(macOS)
import BrowserCore
import CryptoKit
import Foundation

/// An extension Oriv has tested, pinned to the exact file its maker published.
/// Oriv runs nothing outside this list, so changing a version or dropping one here also stops the old one.
public struct ListedExtension: Identifiable, Equatable, Sendable {
    public enum Reach: Equatable, Sendable {
        case everySite
        case sites([String])
    }
    public let id: String
    public let name: String
    public let maker: String
    public let summary: String
    /// What it can see and contact, in the words shown before it's added. New words mean asking again.
    public let access: String
    /// The kinds of links to other apps it may ask to open, such as `obsidian`.
    var apps: Set<String> = []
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
              access: "Reads and changes every page you open outside private tabs, including what you type. It gets styles and pictures from those sites again, news from darkreader.org, and fixes for sites from GitHub if you turn that on.",
              reach: .everySite, version: "4.9.138", homepage: URL(string: "https://darkreader.org/")!,
              download: URL(string: "https://github.com/darkreader/darkreader/releases/download/v4.9.138/darkreader-chrome-mv3.zip")!,
              size: 858_868, sha256: "78670b6509aa75776e21d85d9587cb8e9c77450df98dc17d46f05e4c2ed1ab19"),
        .init(id: "sponsorblock", name: "SponsorBlock", maker: "Ajay Ramachandran",
              summary: "Skips sponsor messages inside YouTube videos.",
              access: "Reads and changes YouTube pages outside private tabs, and asks sponsor.ajay.app about the videos you watch.",
              reach: .sites(["youtube.com", "youtube-nocookie.com"]), version: "6.1.7", homepage: URL(string: "https://sponsor.ajay.app/")!,
              download: URL(string: "https://github.com/ajayyy/SponsorBlock/releases/download/6.1.7/SafariExtension.zip")!,
              size: 1_843_696, sha256: "f2f4d67467ca61161f38d65668539cbda0ada0df179459038a52fd4007a11b17"),
        .init(id: "obsidian-web-clipper", name: "Obsidian Web Clipper", maker: "Obsidian",
              summary: "Saves articles and highlights to your Obsidian notes.",
              access: "Reads and changes every page you open outside private tabs, including what you type. It passes a page to Obsidian through your clipboard. It can contact the site you save from, fxtwitter.com for posts on X, GitHub for a list of AI services, and an AI service if you set one up.",
              apps: ["obsidian"],
              reach: .everySite, version: "1.8.6", homepage: URL(string: "https://obsidian.md/clipper")!,
              download: URL(string: "https://github.com/obsidianmd/obsidian-clipper/releases/download/1.8.6/obsidian-web-clipper-1.8.6-safari.zip")!,
              size: 4_440_935, sha256: "39723a1c9f060ef14e00a9d2bf7615a12a39b1b5bb8f2ec33fd6770c80a0145a"),
    ]
}

/// Downloads, checks, unpacks and finds listed extensions in a profile's folder. The tested archive
/// is kept, and checked again each time before anything from it runs.
enum ExtensionStore {
    /// What the person agreed to when they added one.
    struct Record: Codable, Equatable {
        let version: String
        let access: String
        /// The permissions and addresses its manifest declares.
        let asks: Set<String>
        /// New each time it's added, and kept through updates. What it saves goes by this.
        var addition = UUID()
        func covers(_ new: Record) -> Bool { access == new.access && asks.isSuperset(of: new.asks) }
    }
    private static let archiveName = "extension.zip", recordName = "added.json", filesName = "files"

    /// Anonymous: nothing about the person or the profile goes with the request.
    static func fetch(_ url: URL) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        let (data, response) = try await URLSession(configuration: configuration).data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    /// What is in `archive`, only when it is exactly the file Oriv tested.
    static func verified(_ archive: Data, _ item: ListedExtension) throws -> (files: [ZipArchive.Entry], record: Record) {
        guard archive.count == item.size,
              SHA256.hash(data: archive).map({ String(format: "%02x", $0) }).joined() == item.sha256 else {
            throw ExtensionArchiveError.changed
        }
        let files = try ZipArchive.entries(archive)
        guard let manifest = files.first(where: { $0.path == "manifest.json" }),
              let fields = try? JSONSerialization.jsonObject(with: manifest.data) as? [String: Any] else {
            throw ExtensionArchiveError.invalidArchive("no manifest")
        }
        var asks = Set<String>()
        for key in ["permissions", "host_permissions"] { asks.formUnion(fields[key] as? [String] ?? []) }
        asks.formUnion((fields["externally_connectable"] as? [String: Any])?["matches"] as? [String] ?? [])
        for script in fields["content_scripts"] as? [[String: Any]] ?? [] { asks.formUnion(script["matches"] as? [String] ?? []) }
        return (files, Record(version: item.version, access: item.access, asks: asks))
    }

    /// Keeps `archive` for this profile and unpacks it.
    static func install(_ archive: Data, _ item: ListedExtension, into directory: URL, addition: UUID = UUID()) throws -> URL {
        var (files, record) = try verified(archive, item)
        record.addition = addition
        let root = root(item.id, directory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // The record is written last, so an interrupted copy never counts as added.
        try archive.write(to: root.appendingPathComponent(archiveName), options: .atomic)
        let folder = try unpack(files, in: root)
        // Added again after a removal that couldn't be finished, or was missed when Oriv opened.
        let mark = Self.root(removedPrefix + item.id, directory)
        if FileManager.default.fileExists(atPath: mark.path) { try FileManager.default.removeItem(at: mark) }
        try JSONEncoder().encode(record).write(to: root.appendingPathComponent(recordName), options: .atomic)
        return folder
    }

    /// The unpacked copy of the listed version. Files that aren't exactly the archive's are replaced.
    static func open(_ item: ListedExtension, in directory: URL) throws -> URL {
        let root = root(item.id, directory)
        let (files, _) = try verified(Data(contentsOf: root.appendingPathComponent(archiveName)), item)
        let folder = root.appendingPathComponent(filesName, isDirectory: true)
        let found = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])?
            .compactMap { $0 as? URL }.map { ($0, try? $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])) } ?? []
        let intact = !found.contains { $0.1?.isSymbolicLink != false } && found.count(where: { $0.1?.isDirectory != true }) == files.count
            && files.allSatisfy { (try? Data(contentsOf: folder.appendingPathComponent($0.path))) == $0.data }
        return intact ? folder : try unpack(files, in: root)
    }

    private static func unpack(_ files: [ZipArchive.Entry], in root: URL) throws -> URL {
        let manager = FileManager.default
        let staging = root.appendingPathComponent(".new-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: staging) }
        for file in files {
            let destination = staging.appendingPathComponent(file.path)
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.data.write(to: destination)
        }
        let folder = root.appendingPathComponent(filesName, isDirectory: true)
        if (try? folder.checkResourceIsReachable()) == true { try manager.removeItem(at: folder) }
        try manager.moveItem(at: staging, to: folder)
        return folder
    }

    static func record(_ id: String, in directory: URL) -> Record? {
        (try? Data(contentsOf: root(id, directory).appendingPathComponent(recordName))).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
    }
    private static func names(in directory: URL) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] }
    /// Everything with files here, listed or not.
    static func present(in directory: URL) -> Set<String> { Set(names(in: directory).filter { !$0.hasPrefix(removedPrefix) }) }

    private static let removedPrefix = ".removed-"
    /// The ones the person removed whose files may still be here. They never start again.
    static func removed(in directory: URL) -> Set<String> {
        Set(names(in: directory).filter { $0.hasPrefix(removedPrefix) }.map { String($0.dropFirst(removedPrefix.count)) })
    }
    /// Written before anything is deleted, so an extension stays away even if deleting fails or Oriv quits halfway.
    static func markRemoved(_ id: String, in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data().write(to: root(removedPrefix + id, directory))
    }

    static func remove(_ id: String, from directory: URL) throws {
        // The mark goes last. One left behind would remove the extension again after it's added.
        for item in [root(id, directory), root(removedPrefix + id, directory)] where FileManager.default.fileExists(atPath: item.path) {
            try FileManager.default.removeItem(at: item)
        }
    }
    private static func root(_ id: String, _ directory: URL) -> URL { directory.appendingPathComponent(id, isDirectory: true) }
}
#endif
