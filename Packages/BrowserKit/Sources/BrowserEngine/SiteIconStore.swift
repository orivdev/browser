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
    public func read(_ key: String) -> SiteIcon? {
        let filename = digest(key) + ".png"
        let paths = [file(key), directory?.appendingPathComponent(filename)].compactMap { $0 }
        for file in paths {
            if let icon = readFile(file) { return icon }
        }
        return nil
    }
    private func readFile(_ file: URL) -> SiteIcon? {
        guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let date = values.contentModificationDate, Date().timeIntervalSince(date) < 7 * 86_400,
              (values.fileSize ?? .max) <= 128 * 1_024, let data = try? Data(contentsOf: file) else { return nil }
        return Self.decode(data)
    }
    public func write(_ icon: SiteIcon, key: String) {
        guard let directory, let file = file(key) else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try icon.png.write(to: file, options: .atomic)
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
    private static func decode(_ data: Data) -> SiteIcon? {
        guard data.count <= 1_048_576, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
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
    @ObservationIgnored private var requests: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var requestTokens: [String: UUID] = [:]
    @ObservationIgnored private var cacheGeneration = 0
    @ObservationIgnored private var misses = SiteIconMissCache()
    @ObservationIgnored private var privateGeneration = 0
    @ObservationIgnored private let disk: SiteIconDiskCache
    @ObservationIgnored private var forgettingSites = Set<BrowserSite>()
    @ObservationIgnored private var startupHydrationDeferred = false
    @ObservationIgnored private var startupDeferralWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    @ObservationIgnored private var startupDeferralTimer: Task<Void, Never>?
    /// Returns only an already instantiated, loaded page. Looking up an icon
    /// must never restore a sleeping tab or navigate a bookmark/history entry.
    @ObservationIgnored public var document: ((URL, Bool) -> WKWebView?)?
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
    nonisolated static func regularSite(for key: String) -> BrowserSite? {
        guard key.hasPrefix("regular:"), let url = URL(string: String(key.dropFirst("regular:".count))) else { return nil }
        return BrowserSite(url: url)
    }
    public func icon(for url: URL?, isPrivate: Bool) -> SiteIcon? {
        _ = revision
        guard let url, let key = Self.key(url, isPrivate: isPrivate) else { return nil }
        return icons[key]
    }
    public func load(_ url: URL, isPrivate: Bool) async {
        #if os(macOS) && ORIV_BENCH
        guard !BenchmarkOptions.disabled.contains("site-icons") else { return }
        #endif
        guard let key = Self.key(url, isPrivate: isPrivate) else { return }
        if !isPrivate, !forgettingSites.isEmpty, let site = BrowserSite(url: url), forgettingSites.contains(site) { return }
        if icons[key] != nil { touch(key); return }
        if let request = requests[key] { await request.value; return }
        if misses.contains(key) { return }
        guard requests.count < 16 else { return }
        let generation = privateGeneration
        let cacheGeneration = self.cacheGeneration
        let token = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if requestTokens[key] == token { requests[key] = nil; requestTokens[key] = nil }
            }
            var attemptedPage: DiscoveryPage?
            var icon = isPrivate ? nil : await disk.read(key)
            let cacheHit = icon != nil
            if icon == nil, !Task.isCancelled, let page = discoveryPage(for: url, isPrivate: isPrivate) {
                attemptedPage = page
                icon = await fetch(in: page)
            }
            guard !Task.isCancelled, cacheGeneration == self.cacheGeneration, !isPrivate || generation == privateGeneration else { return }
            if let icon {
                publish(icon, key: key)
                if !isPrivate && !cacheHit { await disk.write(icon, key: key) }
            } else if let attemptedPage, currentView(for: attemptedPage) != nil {
                misses.record(key)
            }
        }
        requestTokens[key] = token
        requests[key] = task
        await task.value
    }
    /// Hydrate sleeping regular tabs without inspecting or creating a document.
    /// Disk reads do not occupy discovery slots or swallow a racing didFinish.
    public func loadCached(_ url: URL) async {
        guard let key = Self.key(url, isPrivate: false) else { return }
        if !forgettingSites.isEmpty, let site = BrowserSite(url: url), forgettingSites.contains(site) { return }
        if icons[key] != nil { touch(key); return }
        await waitForStartupHydration()
        guard !Task.isCancelled else { return }
        if !forgettingSites.isEmpty, let site = BrowserSite(url: url), forgettingSites.contains(site) { return }
        if icons[key] != nil { touch(key); return }
        let generation = cacheGeneration
        guard let icon = await disk.read(key), !Task.isCancelled,
              generation == cacheGeneration, icons[key] == nil else { return }
        publish(icon, key: key)
    }
    private func publish(_ icon: SiteIcon, key: String) {
        icons[key] = icon; touch(key)
        while order.count > Self.memoryLimit { icons[order.removeFirst()] = nil }
        revision += 1
    }
    private func touch(_ key: String) { order.removeAll { $0 == key }; order.append(key) }
    public func endPrivateSession() {
        privateGeneration += 1
        for key in Array(requests.keys) where key.hasPrefix("private:") { requests.removeValue(forKey: key)?.cancel(); requestTokens[key] = nil }
        icons = icons.filter { !$0.key.hasPrefix("private:") }
        misses.remove(isPrivate: true)
        order.removeAll { $0.hasPrefix("private:") }; revision += 1
    }
    public func shutdown() { endStartupHydrationDeferral(); cacheGeneration += 1; requests.values.forEach { $0.cancel() }; requests = [:]; requestTokens = [:]; document = nil; endPrivateSession() }
    public func clear() async {
        cacheGeneration += 1
        requests.values.forEach { $0.cancel() }; requests = [:]; requestTokens = [:]; endPrivateSession()
        icons = [:]; order = []; misses = SiteIconMissCache(); revision += 1
        await disk.clear()
    }
    func clearRegular() async {
        cacheGeneration += 1
        for key in Array(requests.keys) {
            requests.removeValue(forKey: key)?.cancel()
            requestTokens[key] = nil
        }
        icons = icons.filter { $0.key.hasPrefix("private:") }
        misses.remove(isPrivate: false)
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
        for key in order where Self.regularSite(for: key) == site { icons[key] = nil }
        order.removeAll { Self.regularSite(for: $0) == site }
        misses.remove(site: site)
        revision += 1
        try await disk.forget(site)
    }
    private final class DiscoveryPage {
        weak var view: WKWebView?
        let url: URL
        let isPrivate: Bool

        init(view: WKWebView, url: URL, isPrivate: Bool) {
            self.view = view
            self.url = url
            self.isPrivate = isPrivate
        }
    }

    private func discoveryPage(for url: URL, isPrivate: Bool) -> DiscoveryPage? {
        guard let view = document?(url, isPrivate), let pageURL = view.url,
              Self.key(pageURL, isPrivate: isPrivate) == Self.key(url, isPrivate: isPrivate) else { return nil }
        return DiscoveryPage(view: view, url: pageURL, isPrivate: isPrivate)
    }

    private func currentView(for page: DiscoveryPage) -> WKWebView? {
        guard !Task.isCancelled, let view = page.view, !view.isLoading, view.url == page.url,
              document?(page.url, page.isPrivate) === view else { return nil }
        return view
    }

    private func fetch(in page: DiscoveryPage) async -> SiteIcon? {
        #if os(macOS) && ORIV_BENCH
        guard !BenchmarkOptions.disabled.contains("site-icons") else { return nil }
        #endif
        guard let metadata = await readIconCandidates(in: page), let userAgent = metadata.first,
              !userAgent.isEmpty, currentView(for: page) != nil else { return nil }
        var candidates = metadata.dropFirst().compactMap(URL.init(string:))
        if let fallback = URL(string: "/favicon.ico", relativeTo: page.url)?.absoluteURL { candidates.append(fallback) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpAdditionalHeaders = ["User-Agent": userAgent]
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 5; configuration.timeoutIntervalForResource = 8
        let transport = IconTransport(securePage: page.url.scheme == "https")
        let session = URLSession(configuration: configuration, delegate: transport, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        for url in candidates.prefix(9) {
            guard currentView(for: page) != nil else { return nil }
            var data: Data?
            if url.scheme == "data", url.absoluteString.utf8.count < 1_400_000 { data = Self.dataURL(url) }
            else if transport.allows(url) {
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
    private func readIconCandidates(in page: DiscoveryPage) async -> [String]? {
        guard let view = currentView(for: page) else { return nil }
        // The site's own DOM supplies candidates. No history URL is probed.
        return (try? await view.callAsyncJavaScript("""
            const icons = [];
            for (const link of document.querySelectorAll('link[rel][href]')) {
                const rel = link.rel.toLowerCase().trim().split(/\\s+/);
                if (link.media && !matchMedia(link.media).matches) continue;
                let rank;
                if (rel.includes('icon')) rank = rel.includes('alternate') ? 2 : 0;
                else if (rel.includes('apple-touch-icon') || rel.includes('apple-touch-icon-precomposed')) rank = 4;
                else if (rel.includes('mask-icon')) rank = 6;
                else continue;
                icons.push({url:link.href, rank:rank + (link.media ? 0 : 1)});
            }
            icons.sort((a,b) => a.rank - b.rank);
            return [navigator.userAgent, ...new Set(icons.map(icon => icon.url))].slice(0, 9);
            """, arguments: [:], in: nil, contentWorld: .world(name: "OrivSiteIcon"))) as? [String]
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
private final class IconTransport: NSObject, URLSessionTaskDelegate {
    let securePage: Bool

    init(securePage: Bool) { self.securePage = securePage }

    func allows(_ url: URL) -> Bool {
        AddressResolver.isWebURL(url) && (!securePage || url.scheme == "https") &&
            url.user() == nil && url.password() == nil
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
