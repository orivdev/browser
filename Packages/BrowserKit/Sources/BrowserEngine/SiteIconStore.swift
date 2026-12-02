import BrowserCore
import CryptoKit
import Foundation
import ImageIO
import Observation
import os
import UniformTypeIdentifiers
import WebKit

/// Already decoded off the main actor; rendering never decodes an original image.
public struct SiteIcon: @unchecked Sendable {
    public let image: CGImage
    public let png: Data
    public let analysis: FaviconAnalysis
    private let treatments = OSAllocatedUnfairLock(initialState: [FaviconBacking: FaviconTreatment]())

    public func treatment(on backing: FaviconBacking) -> FaviconTreatment {
        treatments.withLock { cache in
            if let treatment = cache[backing] { return treatment }
            let treatment = analysis.treatment(on: backing)
            if cache.count == 8 { cache.removeAll(keepingCapacity: true) }
            cache[backing] = treatment
            return treatment
        }
    }

    fileprivate init?(image: CGImage, png: Data) {
        guard let analysis = FaviconAnalysis(image: image) else { return nil }
        self.image = image
        self.png = png
        self.analysis = analysis
    }
}

public enum FaviconTreatment: Equatable, Sendable {
    case fullBleed(hairline: Bool), bare, ink, cushion(light: Bool)
}

/// Luminance bounds include the possible output of translucent sidebar material.
public struct FaviconBacking: Hashable, Sendable {
    let lower: Double
    let upper: Double
    let lightCushion: Double
    let darkCushion: Double

    public init(luminance: ClosedRange<Double>, lightCushion: Double, darkCushion: Double) {
        lower = luminance.lowerBound
        upper = luminance.upperBound
        self.lightCushion = lightCushion
        self.darkCushion = darkCushion
    }
}

public struct FaviconAnalysis: Sendable {
    public enum Kind: Sendable { case fullBleed, transparentGlyph }

    public let kind: Kind
    public let alphaCoverage: Double
    public let edgeOpacity: Double
    public let avgLuminance: Double
    public let peakLuminance: Double
    /// The 10th-percentile luminance; with `peakLuminance` it separates a
    /// single-tone glyph from artwork drawn in two tones (a dark mark on a light disc).
    public let floorLuminance: Double
    public let avgChroma: Double
    public let edgeLuminance: Double

    private static func contrast(_ a: Double, _ b: Double) -> Double {
        (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    fileprivate func treatment(on backing: FaviconBacking) -> FaviconTreatment {
        func contrastAcrossBacking(_ ink: Double) -> Double {
            let closest = min(backing.upper, max(backing.lower, ink))
            return Self.contrast(ink, closest)
        }
        if kind == .fullBleed {
            return .fullBleed(hairline: contrastAcrossBacking(edgeLuminance) < 1.35)
        }
        // Transparent single-tone icons follow the ink of the row or active pill.
        // A grey icon drawn in two tones keeps its own pixels: tinting it would
        // flood the inner mark into one solid shape.
        let twoTone = Self.contrast(floorLuminance, peakLuminance) >= 3
        if avgChroma < 0.08 && !twoTone { return .ink }
        let detail = twoTone ? contrastAcrossBacking(floorLuminance) * 0.85 : 0
        if max(contrastAcrossBacking(avgLuminance), contrastAcrossBacking(peakLuminance) * 0.85, detail) >= 3 {
            return .bare
        }
        func effectiveContrast(_ surface: Double) -> Double {
            max(Self.contrast(avgLuminance, surface), Self.contrast(peakLuminance, surface) * 0.85)
        }
        return .cushion(light: effectiveContrast(backing.lightCushion) >= effectiveContrast(backing.darkCushion))
    }

    /// Bounded, sRGB decode-time analysis on the cache actor.
    fileprivate init?(image: CGImage) {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let rendered = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8,
                    bytesPerRow: side * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return false }
            let scale = Double(side) / Double(max(image.width, image.height))
            let width = Double(image.width) * scale, height = Double(image.height) * scale
            context.draw(image, in: CGRect(x: (Double(side) - width) / 2, y: (Double(side) - height) / 2,
                                           width: width, height: height))
            return true
        }
        guard rendered else { return nil }

        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        var covered = 0, edgeCount = 0, opaqueEdgeCount = 0
        var totalAlpha = 0.0, luminanceSum = 0.0, chromaSum = 0.0, edgeLuminanceSum = 0.0
        var histogram = [Double](repeating: 0, count: 64)
        for index in 0..<(side * side) {
            let x = index % side, y = index / side
            let dx = min(x, side - 1 - x), dy = min(y, side - 1 - y)
            let edge = min(dx, dy) < 2 && max(dx, dy) >= 4
            if edge { edgeCount += 1 }
            let offset = index * 4
            let alpha = Double(pixels[offset + 3]) / 255
            if alpha > 0.25 { covered += 1 }
            guard alpha > 0 else { continue }
            let red = min(1, Double(pixels[offset]) / 255 / alpha)
            let green = min(1, Double(pixels[offset + 1]) / 255 / alpha)
            let blue = min(1, Double(pixels[offset + 2]) / 255 / alpha)
            let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
            luminanceSum += luminance * alpha
            chromaSum += (max(red, green, blue) - min(red, green, blue)) * alpha
            totalAlpha += alpha
            histogram[Int((luminance * Double(histogram.count - 1)).rounded())] += alpha
            if edge && alpha > 0.80 {
                opaqueEdgeCount += 1
                edgeLuminanceSum += luminance
            }
        }
        guard totalAlpha > 0 else { return nil }

        alphaCoverage = Double(covered) / Double(side * side)
        edgeOpacity = Double(opaqueEdgeCount) / Double(edgeCount)
        kind = alphaCoverage >= 0.72 && edgeOpacity >= 0.60 ? .fullBleed : .transparentGlyph
        avgLuminance = luminanceSum / totalAlpha
        avgChroma = chromaSum / totalAlpha
        edgeLuminance = opaqueEdgeCount == 0 ? avgLuminance : edgeLuminanceSum / Double(opaqueEdgeCount)
        func percentile(_ fraction: Double) -> Double {
            var cumulativeAlpha = 0.0
            let bin = histogram.firstIndex {
                cumulativeAlpha += $0
                return cumulativeAlpha >= totalAlpha * fraction
            } ?? histogram.count - 1
            return Double(bin) / Double(histogram.count - 1)
        }
        peakLuminance = percentile(0.9)
        floorLuminance = percentile(0.1)
    }
}

/// Which icons a page declared, as a digest, and when Oriv fetched one of them.
struct SiteIconProvenance: Sendable {
    let source: String?
    let fetchedAt: Date

    func covers(_ source: String, now: Date = Date()) -> Bool {
        self.source == source && now.timeIntervalSince(fetchedAt) < Self.lifetime
    }

    static let lifetime: TimeInterval = 7 * 86_400
}

/// The only disk writer. Regular profiles have separate directories; private
/// requests never call it. Entries are 64px PNGs, at most 256 files / 4 MiB.
public actor SiteIconDiskCache {
    public static let maximumEntries = 256
    public static let maximumBytes = 4 * 1_024 * 1_024
    private let directory: URL?
    public init(directory: URL?) { self.directory = directory }
    private func digest(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func file(_ key: String) -> URL? {
        guard let site = SiteIconStore.regularSite(for: key) else { return nil }
        return directory?.appendingPathComponent(digest(site.domain) + "-" + digest(key) + ".png")
    }
    /// A saved icon, with where it came from and when it was fetched.
    struct Entry: Sendable { let icon: SiteIcon; let provenance: SiteIconProvenance }

    public func read(_ key: String) -> SiteIcon? { entry(key)?.icon }

    func entry(_ key: String) -> Entry? {
        let filename = digest(key) + ".png"
        let paths = [file(key), directory?.appendingPathComponent(filename)].compactMap { $0 }
        for file in paths {
            if let entry = readFile(file) { return entry }
        }
        return nil
    }
    private func readFile(_ file: URL) -> Entry? {
        guard let values = try? file.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey]),
              let used = values.contentModificationDate, Date().timeIntervalSince(used) < Self.unusedLifetime,
              (values.fileSize ?? .max) <= 128 * 1_024, let data = try? Data(contentsOf: file),
              let icon = Self.decode(data) else { return nil }
        // The modification date records use, so icons still on show outlive ones nobody sees.
        if Date().timeIntervalSince(used) > 86_400 {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        }
        return Entry(icon: icon, provenance: SiteIconProvenance(source: Self.source(of: file), fetchedAt: values.creationDate ?? used))
    }

    /// Icons not shown for this long are dropped.
    static let unusedLifetime: TimeInterval = 90 * 86_400
    private static let sourceAttribute = "dev.oriv.icon-source"

    private static func source(of file: URL) -> String? {
        var buffer = [UInt8](repeating: 0, count: 64)
        let count = getxattr(file.path, sourceAttribute, &buffer, buffer.count, 0, 0)
        return count == buffer.count ? String(bytes: buffer, encoding: .utf8) : nil
    }

    public func write(_ icon: SiteIcon, key: String) { write(icon, key: key, source: nil) }

    func write(_ icon: SiteIcon, key: String, source: String?) {
        guard let directory, let file = file(key) else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // A new file, so its creation date is when the icon was fetched.
            try? FileManager.default.removeItem(at: file)
            try icon.png.write(to: file, options: .atomic)
            if let source { _ = Array(source.utf8).withUnsafeBytes { setxattr(file.path, Self.sourceAttribute, $0.baseAddress, $0.count, 0, 0) } }
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])
                .filter { $0.pathExtension == "png" }
                .map { ($0, try $0.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])) }
                .sorted { ($0.1.contentModificationDate ?? .distantPast) > ($1.1.contentModificationDate ?? .distantPast) }
            var bytes = 0
            for (index, item) in files.enumerated() {
                bytes += item.1.fileSize ?? 0
                if index >= Self.maximumEntries || bytes > Self.maximumBytes { try? FileManager.default.removeItem(at: item.0) }
            }
        } catch { /* A cache failure never interrupts browsing. */ }
    }
    func remove(_ key: String) {
        if let file = file(key) { try? FileManager.default.removeItem(at: file) }
    }
    public func clear() { if let directory { try? FileManager.default.removeItem(at: directory) } }
    func forget(_ site: BrowserSite) throws {
        guard let directory, FileManager.default.fileExists(atPath: directory.path) else { return }
        let prefix = digest(site.domain) + "-"
        // Older cache entries were keyed by an irreversible origin hash.
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where file.pathExtension == "png" {
            let name = file.deletingPathExtension().lastPathComponent
            if name.hasPrefix(prefix) || name.utf8.count == 64 { try FileManager.default.removeItem(at: file) }
        }
    }
    public func decode(_ data: Data) -> SiteIcon? { Self.decode(data) }
    /// An .ico file holds several sizes, often the smallest first. Takes the smallest that
    /// fills 64 pixels, or else the largest.
    private static func bestIndex(in source: CGImageSource) -> Int {
        let count = min(CGImageSourceGetCount(source), 32)
        guard count > 1 else { return 0 }
        let widths = (0..<count).map { index in
            (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])?[kCGImagePropertyPixelWidth] as? Int ?? 0
        }
        if let enough = widths.filter({ $0 >= 64 }).min() { return widths.firstIndex(of: enough) ?? 0 }
        return widths.firstIndex(of: widths.max() ?? 0) ?? 0
    }
    private static func decode(_ data: Data) -> SiteIcon? {
        guard data.count <= 1_048_576, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, bestIndex(in: source), [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 64,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return SiteIcon(image: image, png: output as Data)
    }
}

/// A failed discovery suppresses retries briefly. Retrying an expired miss
/// moves it to the end; cache hits do not extend its retry deadline.
struct SiteIconMissCache {
    private var entries: [(key: String, recordedAt: Date)] = []

    func contains(_ key: String, now: Date = Date()) -> Bool {
        entries.contains { $0.key == key && now.timeIntervalSince($0.recordedAt) < 30 }
    }

    mutating func record(_ key: String, now: Date = Date()) {
        entries.removeAll { $0.key == key }
        entries.append((key, now))
        if entries.count > SiteIconStore.memoryLimit { entries.removeFirst() }
    }

    mutating func remove(isPrivate: Bool) {
        entries.removeAll { $0.key.hasPrefix("private:") == isPrivate }
    }
    mutating func remove(site: BrowserSite) {
        entries.removeAll { SiteIconStore.regularSite(for: $0.key) == site }
    }
}

@MainActor @Observable public final class SiteIconStore {
    public nonisolated static let memoryLimit = 128
    public private(set) var revision = 0
    @ObservationIgnored private var icons: [String: SiteIcon] = [:]
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var provenance: [String: SiteIconProvenance] = [:]
    @ObservationIgnored private var requests: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var requestTokens: [String: UUID] = [:]
    @ObservationIgnored private var cacheGeneration = 0
    @ObservationIgnored private var misses = SiteIconMissCache()
    /// Pages whose declared icons were just compared with the saved one.
    @ObservationIgnored private var checked = SiteIconMissCache()
    /// Sites whose icon was taken before the page finished, and may still change.
    @ObservationIgnored private var provisional = Set<String>()
    @ObservationIgnored private var privateGeneration = 0
    @ObservationIgnored private let disk: SiteIconDiskCache
    @ObservationIgnored private var forgettingSites = Set<BrowserSite>()
    @ObservationIgnored private var startupHydrationDeferred = false
    @ObservationIgnored private var startupDeferralWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    @ObservationIgnored private var startupDeferralTimer: Task<Void, Never>?
    /// Returns only an already instantiated, loaded page. Looking up an icon
    /// must never restore a sleeping tab or navigate a bookmark/history entry.
    @ObservationIgnored public var document: ((URL, Bool) -> WKWebView?)?
    /// Like `document`, for a page that has drawn but is still loading.
    @ObservationIgnored var paintedDocument: ((URL, Bool) -> WKWebView?)?
    /// Other sites a page may keep its icon on. Tests let a local server stand in for one.
    @ObservationIgnored var allowsOtherSite: @Sendable (URL) -> Bool = SiteIconStore.isPublicHTTPS
    public init(directory: URL? = nil) { disk = SiteIconDiskCache(directory: directory) }

    /// Defer sidebar/start-page disk-cache hydration briefly during app launch so
    /// favicon decoding and SwiftUI invalidations do not compete with first paint.
    public func deferStartupHydration(for duration: Duration = .milliseconds(400)) {
        startupHydrationDeferred = true
        startupDeferralTimer?.cancel()
        startupDeferralTimer = Task(priority: .utility) { @MainActor [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            self?.endStartupHydrationDeferral()
        }
    }

    public func endStartupHydrationDeferral() {
        startupDeferralTimer?.cancel()
        startupDeferralTimer = nil
        guard startupHydrationDeferred else { return }
        startupHydrationDeferred = false
        let waiters = startupDeferralWaiters
        startupDeferralWaiters.removeAll()
        for continuation in waiters.values {
            continuation.resume()
        }
    }

    private func waitForStartupHydration() async {
        guard startupHydrationDeferred, !Task.isCancelled else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if !startupHydrationDeferred || Task.isCancelled {
                    continuation.resume()
                } else {
                    startupDeferralWaiters[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.startupDeferralWaiters.removeValue(forKey: id)?.resume()
            }
        }
    }
    public nonisolated static func key(_ url: URL, isPrivate: Bool) -> String? {
        guard AddressResolver.isWebURL(url), let host = url.host?.lowercased() else { return nil }
        let authority = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return (isPrivate ? "private:" : "regular:") + (url.scheme ?? "https") + "://" + authority + (url.port.map { ":\($0)" } ?? "")
    }
    /// Some sites show a different icon in each section, such as Google's Docs and Sheets.
    /// Names that section by the first part of the path, or nil at the top of the site.
    nonisolated static func sectionKey(_ url: URL, isPrivate: Bool) -> String? {
        guard let key = key(url, isPrivate: isPrivate),
              let section = url.path(percentEncoded: true).split(separator: "/", maxSplits: 1).first, section.count <= 128 else { return nil }
        return key + "/" + section
    }

    /// An address on the open internet by name, never a local-network device.
    nonisolated static func isPublicHTTPS(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host(percentEncoded: false)?.lowercased(),
              !host.contains(":"), let last = host.split(separator: ".").last, host.contains("."),
              !last.allSatisfy(\.isNumber) else { return false }
        return !["local", "localhost", "internal", "lan", "home", "corp", "arpa"].contains(String(last))
    }

    nonisolated static func regularSite(for key: String) -> BrowserSite? {
        guard key.hasPrefix("regular:"), let url = URL(string: String(key.dropFirst("regular:".count))) else { return nil }
        return BrowserSite(url: url)
    }
    public func icon(for url: URL?, isPrivate: Bool) -> SiteIcon? {
        _ = revision
        guard let url, let key = Self.key(url, isPrivate: isPrivate) else { return nil }
        if let section = Self.sectionKey(url, isPrivate: isPrivate), let icon = icons[section] { return icon }
        return icons[key]
    }
    public func load(_ url: URL, isPrivate: Bool) async { await load(url, isPrivate: isPrivate, whileLoading: false) }

    /// Shows a site's icon as soon as its first page draws. Sites with a saved icon wait for the
    /// page to finish, when `load` checks whether that icon is still right.
    func loadEarly(_ url: URL, isPrivate: Bool) async { await load(url, isPrivate: isPrivate, whileLoading: true) }

    private func load(_ url: URL, isPrivate: Bool, whileLoading: Bool) async {
        guard let key = Self.key(url, isPrivate: isPrivate) else { return }
        let section = Self.sectionKey(url, isPrivate: isPrivate)
        if !isPrivate, !forgettingSites.isEmpty, let site = BrowserSite(url: url), forgettingSites.contains(site) { return }
        let page = section ?? key
        let request = page + (whileLoading ? "#early" : "")
        if let running = requests[request] { await running.value; return }
        if !whileLoading, let early = requests[page + "#early"] {
            await early.value
            if let running = requests[request] { await running.value; return }
        }
        touch(section); touch(key)
        if icons[key] != nil, whileLoading || checked.contains(page) { return }
        if icons[key] == nil, isPrivate, misses.contains(page) { return }
        guard requests.count < 16 else { return }
        let generation = privateGeneration
        let cacheGeneration = self.cacheGeneration
        let token = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if requestTokens[request] == token { requests[request] = nil; requestTokens[request] = nil }
            }
            @MainActor func isCurrent() -> Bool {
                guard !Task.isCancelled, cacheGeneration == self.cacheGeneration else { return false }
                return !isPrivate || generation == self.privateGeneration
            }
            if !isPrivate {
                await hydrate([section, key])
                guard isCurrent() else { return }
            }
            guard !misses.contains(page), !whileLoading || icons[key] == nil,
                  let document = discoveryPage(for: url, isPrivate: isPrivate, whileLoading: whileLoading),
                  let declared = await readIconCandidates(in: document), isCurrent() else { return }
            if !whileLoading { checked.record(page) }
            // Without a link, wait: the page may still add one before it finishes.
            if whileLoading, declared.icons.isEmpty { return }
            let source = Self.digest(declared.icons)
            let wasProvisional = !whileLoading && provisional.remove(key) != nil
            // The icon on show is the one this page asks for, and recent.
            if provenance[key]?.covers(source) == true { drop(section, isPrivate: isPrivate); return }
            if let section, icons[section] != nil, provenance[section]?.covers(source) == true { return }
            guard let icon = await fetch(declared, in: document) else {
                if isCurrent(), !whileLoading, currentView(for: document) != nil { misses.record(page) }
                return
            }
            guard isCurrent() else { return }
            let known = provenance[key]?.source
            let isOld = provenance[key].map { Date().timeIntervalSince($0.fetchedAt) >= SiteIconProvenance.lifetime } ?? true
            let isSites = icons[key] == nil || section == nil || known == nil || known == source || wasProvisional
                || icons[key]?.png == icon.png || (isOld && section.map { icons[$0] == nil } == true)
            let target = isSites ? key : page
            if whileLoading { provisional.insert(key) }
            publish(icon, key: target, provenance: SiteIconProvenance(source: source, fetchedAt: Date()))
            if isSites { drop(section, isPrivate: isPrivate) }
            if !isPrivate { await disk.write(icon, key: target, source: source) }
        }
        requestTokens[request] = token
        requests[request] = task
        await task.value
    }

    private nonisolated static func digest(_ icons: [String]) -> String {
        SHA256.hash(data: Data(icons.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Hydrate sleeping regular tabs without inspecting or creating a document.
    /// Disk reads do not occupy discovery slots or swallow a racing didFinish.
    public func loadCached(_ url: URL) async {
        guard let key = Self.key(url, isPrivate: false) else { return }
        await waitForStartupHydration()
        guard !Task.isCancelled else { return }
        if !forgettingSites.isEmpty, let site = BrowserSite(url: url), forgettingSites.contains(site) { return }
        let section = Self.sectionKey(url, isPrivate: false)
        touch(section); touch(key)
        await hydrate([section, key])
    }
    private func hydrate(_ keys: [String?]) async {
        let generation = cacheGeneration
        for key in keys.compactMap({ $0 }) where icons[key] == nil {
            guard let entry = await disk.entry(key), !Task.isCancelled,
                  generation == cacheGeneration, icons[key] == nil else { continue }
            publish(entry.icon, key: key, provenance: entry.provenance)
        }
    }
    private func publish(_ icon: SiteIcon, key: String, provenance: SiteIconProvenance) {
        let changed = icons[key]?.png != icon.png
        self.provenance[key] = provenance
        if changed { icons[key] = icon }
        order.removeAll { $0 == key }; order.append(key)
        while order.count > Self.memoryLimit {
            let oldest = order.removeFirst()
            icons[oldest] = nil; self.provenance[oldest] = nil
        }
        if changed { revision += 1 }
    }
    /// The section went back to the site's own icon.
    private func drop(_ section: String?, isPrivate: Bool) {
        guard let section, icons[section] != nil else { return }
        icons[section] = nil; provenance[section] = nil
        order.removeAll { $0 == section }
        revision += 1
        if !isPrivate { Task { [disk] in await disk.remove(section) } }
    }
    private func touch(_ key: String?) {
        guard let key, icons[key] != nil else { return }
        order.removeAll { $0 == key }; order.append(key)
    }
    public func endPrivateSession() {
        privateGeneration += 1
        for key in Array(requests.keys) where key.hasPrefix("private:") { requests.removeValue(forKey: key)?.cancel(); requestTokens[key] = nil }
        icons = icons.filter { !$0.key.hasPrefix("private:") }
        provenance = provenance.filter { !$0.key.hasPrefix("private:") }
        provisional = provisional.filter { !$0.hasPrefix("private:") }
        misses.remove(isPrivate: true); checked.remove(isPrivate: true)
        order.removeAll { $0.hasPrefix("private:") }; revision += 1
    }
    public func shutdown() { endStartupHydrationDeferral(); cacheGeneration += 1; requests.values.forEach { $0.cancel() }; requests = [:]; requestTokens = [:]; document = nil; paintedDocument = nil; endPrivateSession() }
    public func clear() async {
        cacheGeneration += 1
        requests.values.forEach { $0.cancel() }; requests = [:]; requestTokens = [:]; endPrivateSession()
        icons = [:]; provenance = [:]; order = []; misses = SiteIconMissCache(); checked = SiteIconMissCache(); revision += 1
        await disk.clear()
    }
    func clearRegular() async {
        cacheGeneration += 1
        for key in Array(requests.keys) {
            requests.removeValue(forKey: key)?.cancel()
            requestTokens[key] = nil
        }
        icons = icons.filter { $0.key.hasPrefix("private:") }
        provenance = provenance.filter { $0.key.hasPrefix("private:") }
        misses.remove(isPrivate: false); checked.remove(isPrivate: false)
        order.removeAll { !$0.hasPrefix("private:") }
        revision += 1
        await disk.clear()
    }
    func forget(_ site: BrowserSite) async throws {
        guard forgettingSites.insert(site).inserted else { return }
        defer { forgettingSites.remove(site) }
        cacheGeneration += 1
        for key in Array(requests.keys) where Self.regularSite(for: key) == site {
            requests.removeValue(forKey: key)?.cancel()
            requestTokens[key] = nil
        }
        for key in order where Self.regularSite(for: key) == site { icons[key] = nil; provenance[key] = nil }
        order.removeAll { Self.regularSite(for: $0) == site }
        misses.remove(site: site); checked.remove(site: site)
        revision += 1
        try await disk.forget(site)
    }
    private final class DiscoveryPage {
        weak var view: WKWebView?
        let url: URL
        let isPrivate: Bool
        let whileLoading: Bool

        init(view: WKWebView, url: URL, isPrivate: Bool, whileLoading: Bool) {
            self.view = view
            self.url = url
            self.isPrivate = isPrivate
            self.whileLoading = whileLoading
        }
    }

    /// The icons a page declares, best first, and the browser identity to fetch them with.
    private struct DeclaredIcons { let userAgent: String; let icons: [String] }

    private func discoveryPage(for url: URL, isPrivate: Bool, whileLoading: Bool) -> DiscoveryPage? {
        guard let view = (whileLoading ? paintedDocument : document)?(url, isPrivate), let pageURL = view.url,
              Self.key(pageURL, isPrivate: isPrivate) == Self.key(url, isPrivate: isPrivate),
              Self.sectionKey(pageURL, isPrivate: isPrivate) == Self.sectionKey(url, isPrivate: isPrivate) else { return nil }
        return DiscoveryPage(view: view, url: pageURL, isPrivate: isPrivate, whileLoading: whileLoading)
    }

    private func currentView(for page: DiscoveryPage) -> WKWebView? {
        guard !Task.isCancelled, let view = page.view, page.whileLoading || !view.isLoading, view.url == page.url,
              (page.whileLoading ? paintedDocument : document)?(page.url, page.isPrivate) === view else { return nil }
        return view
    }

    private func fetch(_ declared: DeclaredIcons, in page: DiscoveryPage) async -> SiteIcon? {
        guard currentView(for: page) != nil else { return nil }
        let userAgent = declared.userAgent
        var candidates = declared.icons.compactMap(URL.init(string:))
        if let fallback = URL(string: "/favicon.ico", relativeTo: page.url)?.absoluteURL { candidates.append(fallback) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpAdditionalHeaders = ["User-Agent": userAgent]
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 5; configuration.timeoutIntervalForResource = 8
        let transport = IconTransport(page: page.url)
        let session = URLSession(configuration: configuration, delegate: transport, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        for url in candidates.prefix(9) {
            guard currentView(for: page) != nil else { return nil }
            var data: Data?
            if url.scheme == "data", url.absoluteString.utf8.count < 1_400_000 { data = Self.dataURL(url) }
            else if transport.isOwn(url) {
                data = await Self.download(url, session: session)
            } else if !page.isPrivate, allowsOtherSite(url), transport.isSafe(url), let site = BrowserSite(url: url),
                      await pageLoads(url, in: page) {
                transport.allow(site)
                data = await Self.download(url, session: session)
            }
            guard let data else { continue }
            let decoded = await disk.decode(data)
            guard currentView(for: page) != nil else { return nil }
            if let decoded { return decoded }
            let png = await rasterize(data, in: page)
            if let png, let url = URL(string: png), let data = Self.dataURL(url), let icon = await disk.decode(data) { return icon }
        }
        return nil
    }
    /// Asks the page to load an icon kept on another site. This goes through WebKit like any
    /// image on the page, so an address its content blockers refuse is never fetched by Oriv.
    private func pageLoads(_ url: URL, in page: DiscoveryPage) async -> Bool {
        guard let view = currentView(for: page) else { return false }
        return (try? await view.callAsyncJavaScript("""
            const image = new Image();
            image.referrerPolicy = 'no-referrer';
            const loaded = new Promise(resolve => {
                image.onload = () => resolve(true);
                image.onerror = () => resolve(false);
                setTimeout(() => resolve(false), 5000);
            });
            image.src = source;
            return await loaded;
            """, arguments: ["source": url.absoluteString], in: nil, contentWorld: .world(name: "OrivSiteIcon"))) as? Bool == true
    }

    private func readIconCandidates(in page: DiscoveryPage) async -> DeclaredIcons? {
        guard let view = currentView(for: page) else { return nil }
        // The site's own DOM supplies candidates. No history URL is probed.
        let found = (try? await view.callAsyncJavaScript("""
            const icons = [];
            // Rows draw icons at up to 44 pixels, so a 16-pixel file looks soft: a scalable or
            // large enough one comes first, and an app icon beats one that's too small.
            function detail(link) {
                if (/svg/i.test(link.type) || /\\.svg([?#]|$)/i.test(link.href) || /any/i.test(link.sizes?.value ?? '')) return 0;
                const side = Math.max(0, ...Array.from(link.sizes?.value?.matchAll(/(\\d+)x\\d+/gi) ?? [], match => Number(match[1])));
                return side >= 44 ? 0.1 : side >= 32 ? 0.2 : side ? 4.5 : 0.3;
            }
            for (const link of document.querySelectorAll('link[rel][href]')) {
                const rel = link.rel.toLowerCase().trim().split(/\\s+/);
                if (link.media && !matchMedia(link.media).matches) continue;
                let rank;
                if (rel.includes('icon')) rank = (rel.includes('alternate') ? 2 : 0) + detail(link);
                else if (rel.includes('apple-touch-icon') || rel.includes('apple-touch-icon-precomposed')) rank = 4;
                else if (rel.includes('mask-icon')) rank = 6;
                else continue;
                icons.push({url:link.href, rank:rank + (link.media ? 0 : 1)});
            }
            icons.sort((a,b) => a.rank - b.rank);
            return [navigator.userAgent, ...new Set(icons.map(icon => icon.url))].slice(0, 9);
            """, arguments: [:], in: nil, contentWorld: .world(name: "OrivSiteIcon"))) as? [String]
        guard let found, let userAgent = found.first, !userAgent.isEmpty else { return nil }
        return DeclaredIcons(userAgent: userAgent, icons: Array(found.dropFirst()))
    }

    private func rasterize(_ data: Data, in page: DiscoveryPage) async -> String? {
        guard let view = currentView(for: page) else { return nil }
        // WebKit can rasterize SVG / ICO types ImageIO doesn't accept. The
        // bytes are supplied, so this fallback performs no extra network load.
        return try? await view.callAsyncJavaScript("""
            const image = new Image(); image.src = source;
            await image.decode();
            const canvas = document.createElement('canvas'); canvas.width = canvas.height = 64;
            const scale = Math.min(64/image.naturalWidth, 64/image.naturalHeight);
            canvas.getContext('2d').drawImage(image, 0, 0, image.naturalWidth*scale, image.naturalHeight*scale);
            return canvas.toDataURL('image/png');
            """, arguments: ["source": "data:image/svg+xml;base64," + data.base64EncodedString()], in: nil, contentWorld: .world(name: "OrivSiteIcon")) as? String
    }

    private nonisolated static func download(_ url: URL, session: URLSession) async -> Data? {
        do {
            var request = URLRequest(url: url)
            request.httpShouldHandleCookies = false
            let (bytes, response) = try await session.bytes(for: request)
            guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
                  response.expectedContentLength <= 1_048_576 else { return nil }
            var result = Data()
            for try await byte in bytes {
                guard !Task.isCancelled, result.count < 1_048_576 else { return nil }
                result.append(byte)
            }
            return result
        } catch { return nil }
    }
    private static func dataURL(_ url: URL) -> Data? {
        let parts = url.absoluteString.split(separator: ",", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        return parts[0].hasSuffix(";base64") ? Data(base64Encoded: String(parts[1])) : String(parts[1]).removingPercentEncoding?.data(using: .utf8)
    }
}

/// Anonymous transport for both discovered URLs and redirected favicon requests.
/// These requests bypass WebKit's content blockers, so an icon URL could otherwise reach a
/// tracker or a device on the local network. They go only to the page's own site, and to
/// another site once the page itself has loaded the icon from there.
private final class IconTransport: NSObject, URLSessionTaskDelegate {
    let securePage: Bool
    let site: BrowserSite?
    private let others = OSAllocatedUnfairLock(initialState: Set<BrowserSite>())

    init(page: URL) { securePage = page.scheme == "https"; site = BrowserSite(url: page) }

    func allow(_ site: BrowserSite) { others.withLock { _ = $0.insert(site) } }

    func isSafe(_ url: URL) -> Bool {
        AddressResolver.isWebURL(url) && (!securePage || url.scheme == "https") && url.user() == nil && url.password() == nil
    }

    func isOwn(_ url: URL) -> Bool { isSafe(url) && site != nil && BrowserSite(url: url) == site }

    func allows(_ url: URL) -> Bool {
        guard isSafe(url), let target = BrowserSite(url: url) else { return false }
        return target == site || others.withLock { $0.contains(target) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let url = request.url, allows(url) else { return nil }
        var request = request
        request.httpShouldHandleCookies = false
        for header in ["Cookie", "Authorization", "Proxy-Authorization", "Referer"] {
            request.setValue(nil, forHTTPHeaderField: header)
        }
        return request
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
                    -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        disposition(for: challenge)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge) async
                    -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        disposition(for: challenge)
    }

    private func disposition(for challenge: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            return (.performDefaultHandling, nil)
        }
        return (.cancelAuthenticationChallenge, nil)
    }
}
