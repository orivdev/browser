import AppKit
import BrowserCore
import Network
import Observation
import WebKit

@MainActor @Observable
final class DownloadItem: Identifiable {
    let id = UUID()
    var name = "Preparing download…"
    var status = "Choosing destination"
    var destination: URL?
    var temporaryURL: URL?
    var isFinished = false
    var isFailed = false
    var isPaused = false
    var isCancelling = false
    var bytesReceived: Int64 = 0
    var totalBytes: Int64 = 0
    var sourceURL: URL?
    var isPrivate = false
    var canResume: Bool { isPaused && resumeData != nil && !isCancelling }
    /// A failed download that can't be resumed can start over when it was a plain web GET.
    var canRetry: Bool { isFailed && !isPaused && !isCancelling && download == nil && retryRequest != nil }
    var fractionCompleted: Double? { totalBytes > 0 ? min(1, Double(bytesReceived) / Double(totalBytes)) : nil }
    @ObservationIgnored var download: WKDownload?
    @ObservationIgnored weak var sourceView: WKWebView?
    /// The data store the download belongs to, so it can resume or restart after its tab closes.
    @ObservationIgnored weak var dataStore: WKWebsiteDataStore?
    /// A detached web view that is resuming or retrying this download; released when it ends.
    @ObservationIgnored var host: WKWebView?
    @ObservationIgnored var retryRequest: URLRequest?
    /// A pending automatic resume after a network failure.
    @ObservationIgnored var autoResume: Task<Void, Never>?
    @ObservationIgnored var autoResumeAttempts = 0
    @ObservationIgnored var bytesAtLastFailure: Int64 = 0
    @ObservationIgnored var isWaitingForNetwork = false
    @ObservationIgnored var resumeData: Data?
    @ObservationIgnored var observations: [NSKeyValueObservation] = []
    @ObservationIgnored var scopedAccess = false
}

/// What the downloads icon shows. Progress changes in whole percents, so the icon
/// redraws at most a hundred times for a download, however fast bytes arrive.
enum DownloadIndicator: Equatable {
    case idle
    /// `percent` is nil while no running download has reported its size.
    case downloading(percent: Int?)
    /// The last running download saved its file. Shown briefly, then back to idle.
    case completed

    var accessibilityLabel: String? {
        switch self {
        case .idle: nil
        case .downloading(let percent?): "Downloads in progress, \(percent) percent"
        case .downloading(nil): "Downloads in progress"
        case .completed: "Download complete"
        }
    }
}

@MainActor @Observable
final class DownloadManager: NSObject, WKDownloadDelegate {
    var items: [DownloadItem] = []
    var hasActiveDownloads: Bool { items.contains { !$0.isFinished } }
    var indicator: DownloadIndicator {
        if hasActiveDownloads { return .downloading(percent: progressPercent) }
        return showsCompletion ? .completed : .idle
    }
    private(set) var progressPercent: Int?
    private(set) var showsCompletion = false
    @ObservationIgnored var completionHold: Duration = .seconds(2.5)
    @ObservationIgnored private var completionTask: Task<Void, Never>?
    @ObservationIgnored private var active: [ObjectIdentifier: DownloadItem] = [:]
    @ObservationIgnored var activityChanged: ((WKWebView) -> Void)?
    @ObservationIgnored var chooseDestination: ((String) async -> URL?)?
    /// Supplies a web view in the given data store when the tab that began a download is gone.
    @ObservationIgnored var makeHostWebView: ((WKWebsiteDataStore) -> WKWebView?)?
    /// How long to wait before automatic resume attempt `n` (1-based).
    @ObservationIgnored var autoResumeDelay: (Int) -> Duration = { .seconds(min(30, 1 << ($0 - 1))) }
    static let maxAutoResumeAttempts = 5
    @ObservationIgnored private let monitorsNetwork: Bool
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var isNetworkAvailable = true

    /// `monitorsNetwork` is off only in tests, which drive `networkChanged(_:)` themselves.
    init(monitorsNetwork: Bool = true) {
        self.monitorsNetwork = monitorsNetwork
        super.init()
    }

    func begin(_ download: WKDownload) {
        let item = DownloadItem()
        item.sourceView = download.webView
        item.isPrivate = download.webView?.configuration.websiteDataStore.isPersistent == false
        item.dataStore = download.webView?.configuration.websiteDataStore
        item.sourceURL = download.originalRequest?.url
        item.retryRequest = download.originalRequest.flatMap(Self.retryableRequest)
        items.insert(item, at: 0)
        attach(download, to: item)
    }

    private func attach(_ download: WKDownload, to item: DownloadItem) {
        item.download = download; item.isFinished = false; item.isFailed = false; item.isPaused = false
        active[ObjectIdentifier(download)] = item
        download.delegate = self
        endCompletion()
        notifyActivity(for: item)
        let progress = download.progress
        item.observations = [progress.observe(\.completedUnitCount, options: [.initial, .new]) { [weak self, weak item] value, _ in
            let received = value.completedUnitCount, total = value.totalUnitCount
            Task { @MainActor in item?.bytesReceived = received; item?.totalBytes = total; self?.refreshProgress() }
        }, progress.observe(\.totalUnitCount, options: [.initial, .new]) { [weak self, weak item] value, _ in
            let total = value.totalUnitCount
            Task { @MainActor in item?.totalBytes = total; self?.refreshProgress() }
        }]
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping @MainActor (URL?) -> Void) {
        guard let item = active[ObjectIdentifier(download)] else { completionHandler(nil); return }
        // A retry writes to the destination already chosen instead of asking again.
        let chosen = item.destination
        if chosen == nil { item.name = Self.safeFilename(suggestedFilename) }
        Task { @MainActor in
            let url: URL?
            if let chosen { url = chosen }
            else if let chooseDestination { url = await chooseDestination(item.name) }
            else {
                let panel = NSSavePanel(); panel.nameFieldStringValue = item.name; panel.title = "Save download"
                panel.canCreateDirectories = true
                url = await panel.begin() == .OK ? panel.url : nil
            }
            guard let url, active[ObjectIdentifier(download)] === item, !item.isCancelling else {
                completionHandler(nil); item.status = "Cancelled"; item.isFinished = true; finish(download); return
            }
            item.scopedAccess = url.startAccessingSecurityScopedResource()
            item.destination = url
            let temporaryURL = FileManager.default.temporaryDirectory.appendingPathComponent("oriv-download-\(UUID().uuidString)")
            item.temporaryURL = temporaryURL; item.status = "Downloading"
            completionHandler(temporaryURL)
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let item = active[ObjectIdentifier(download)] else { return }
        if let temporary = item.temporaryURL, let destination = item.destination {
            do {
                // Keep Gatekeeper metadata even when WebKit used a temporary destination.
                try Self.markDownloadedFile(temporary, source: item.isPrivate ? nil : item.sourceURL)
                if FileManager.default.fileExists(atPath: destination.path) {
                    _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
                } else { try FileManager.default.moveItem(at: temporary, to: destination) }
                item.status = "Completed"
            } catch { item.status = "Could not save file: \(error.localizedDescription)"; item.isFailed = true }
        } else { item.status = "No download destination was selected."; item.isFailed = true }
        item.isFinished = true; finish(download)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let item = active[ObjectIdentifier(download)], !item.isCancelling else { return }
        item.status = error.localizedDescription; item.isFailed = true; item.isFinished = true
        item.resumeData = resumeData; item.isPaused = resumeData != nil
        finish(download, preservingPartial: resumeData != nil)
        // An attempt that got further than the last one earns a fresh set of automatic tries.
        if item.bytesReceived > item.bytesAtLastFailure { item.autoResumeAttempts = 0 }
        item.bytesAtLastFailure = item.bytesReceived
        if resumeData != nil, Self.isTransientNetworkFailure(error), item.autoResumeAttempts < Self.maxAutoResumeAttempts {
            scheduleAutoResume(item)
        }
    }

    func pause(_ item: DownloadItem) {
        guard let download = item.download, !item.isCancelling, item.temporaryURL != nil else { return }
        item.isCancelling = true; item.status = "Pausing…"
        download.cancel { [weak self] data in
            item.isCancelling = false; item.isFinished = true; item.resumeData = data; item.isPaused = data != nil
            item.status = data == nil ? "Stopped — this server does not support resuming" : "Paused"
            self?.finish(download, preservingPartial: data != nil)
        }
    }
    func resume(_ item: DownloadItem) { resume(item, automatic: false) }
    private func resume(_ item: DownloadItem, automatic: Bool) {
        guard item.canResume, let data = item.resumeData else { return }
        stopAutoResume(item)
        if !automatic { item.autoResumeAttempts = 0 }
        guard let view = hostView(for: item) else {
            // Only a private download whose private windows have all closed lands here.
            cleanup(item); item.isPaused = false; item.retryRequest = nil
            item.status = "Can’t resume after its private window closed"
            return
        }
        item.resumeData = nil; item.isPaused = false; item.isFinished = false; item.status = "Resuming…"
        view.resumeDownload(fromResumeData: data) { [weak self] download in
            guard let self, !item.isFinished else { download.cancel { _ in }; return }
            self.attach(download, to: item); item.status = "Downloading"
        }
    }
    func retry(_ item: DownloadItem) {
        guard item.canRetry, let request = item.retryRequest else { return }
        guard let view = hostView(for: item) else {
            item.retryRequest = nil; item.status = "Can’t retry after its private window closed"
            return
        }
        item.isFailed = false; item.isFinished = false; item.bytesReceived = 0; item.totalBytes = 0
        item.status = "Retrying…"
        view.startDownload(using: request) { [weak self] download in
            guard let self, !item.isFinished else { download.cancel { _ in }; return }
            self.attach(download, to: item)
        }
    }
    func cancel(_ item: DownloadItem) {
        guard !item.isCancelling else { return }
        item.isCancelling = true
        if let download = item.download {
            download.cancel { [weak self] _ in
                item.isCancelling = false; item.status = "Cancelled"; item.isFinished = true
                self?.finish(download)
            }
        } else {
            cleanup(item); item.isCancelling = false; item.isPaused = false; item.isFinished = true; item.status = "Cancelled"
        }
    }
    func removeFinished() {
        for item in items where item.isFinished && !item.isPaused { cleanup(item) }
        items.removeAll { $0.isFinished && !$0.isPaused }
    }
    func shutdown() {
        pathMonitor?.cancel(); pathMonitor = nil
        for item in items { if let download = item.download { download.cancel { _ in } }; cleanup(item) } }

    private func finish(_ download: WKDownload, preservingPartial: Bool = false) {
        guard let item = active.removeValue(forKey: ObjectIdentifier(download)) else { return }
        item.observations = []; item.download = nil
        if !preservingPartial { cleanup(item) }
        refreshProgress()
        if item.isFinished && !item.isFailed && item.status == "Completed" && active.isEmpty { showCompletion() }
        notifyActivity(for: item)
        if item.host != nil { item.host = nil; item.sourceView = nil }
    }
    private func scheduleAutoResume(_ item: DownloadItem) {
        startMonitoringNetwork()
        item.autoResumeAttempts += 1
        guard isNetworkAvailable else { waitForNetwork(item); return }
        item.status = "Connection interrupted — resuming automatically…"
        let delay = autoResumeDelay(item.autoResumeAttempts)
        item.autoResume = Task { @MainActor [weak self, weak item] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, let item else { return }
            item.autoResume = nil
            if self.isNetworkAvailable { self.resume(item, automatic: true) } else { self.waitForNetwork(item) }
        }
    }
    private func waitForNetwork(_ item: DownloadItem) {
        item.isWaitingForNetwork = true; item.status = "Waiting for a network connection…"
    }
    private func stopAutoResume(_ item: DownloadItem) {
        item.autoResume?.cancel(); item.autoResume = nil; item.isWaitingForNetwork = false
    }
    /// Resumes downloads that were waiting for the network once it comes back.
    func networkChanged(_ available: Bool) {
        isNetworkAvailable = available
        guard available else { return }
        for item in items where item.isWaitingForNetwork && item.canResume { resume(item, automatic: true) }
    }
    private func startMonitoringNetwork() {
        guard monitorsNetwork, pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(available) }
        }
        monitor.start(queue: DispatchQueue(label: "dev.oriv.downloads.network", qos: .utility))
        pathMonitor = monitor
    }
    /// Failures a working connection would fix, worth resuming without asking.
    static func isTransientNetworkFailure(_ error: Error) -> Bool {
        let error = error as NSError
        guard error.domain == NSURLErrorDomain else { return false }
        return [NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut,
                NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
                NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff].contains(error.code)
    }
    /// The tab that began the download when it is still open, otherwise a detached view in
    /// the same data store, kept alive by the item until the download ends.
    private func hostView(for item: DownloadItem) -> WKWebView? {
        if let view = item.sourceView { return view }
        guard let store = item.dataStore, let view = makeHostWebView?(store) else { return nil }
        item.host = view; item.sourceView = view
        return view
    }

    /// Combined progress of running downloads whose size is known, in whole percents.
    func refreshProgress() {
        var received: Int64 = 0, total: Int64 = 0
        for item in active.values where item.totalBytes > 0 {
            received += min(max(item.bytesReceived, 0), item.totalBytes); total += item.totalBytes
        }
        let percent = total > 0 ? Int(Double(received) * 100 / Double(total)) : nil
        if percent != progressPercent { progressPercent = percent }
    }
    private func showCompletion() {
        completionTask?.cancel()
        showsCompletion = true
        let hold = completionHold
        completionTask = Task { [weak self] in
            try? await Task.sleep(for: hold)
            guard !Task.isCancelled else { return }
            self?.showsCompletion = false
        }
    }
    private func endCompletion() {
        completionTask?.cancel(); completionTask = nil
        if showsCompletion { showsCompletion = false }
    }
    private func notifyActivity(for item: DownloadItem) {
        if let view = item.sourceView { activityChanged?(view) }
    }
    private func cleanup(_ item: DownloadItem) {
        if let temporary = item.temporaryURL { try? FileManager.default.removeItem(at: temporary) }
        stopAutoResume(item)
        item.temporaryURL = nil; item.resumeData = nil
        if item.scopedAccess { item.destination?.stopAccessingSecurityScopedResource(); item.scopedAccess = false }
    }
    /// Only a plain web GET can be fetched again without the page that started it: a POST
    /// would resubmit a form, and blob: or data: URLs belong to the original page.
    static func retryableRequest(_ request: URLRequest) -> URLRequest? {
        guard let url = request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              (request.httpMethod ?? "GET").uppercased() == "GET",
              request.httpBody == nil, request.httpBodyStream == nil else { return nil }
        return request
    }
    static func safeFilename(_ value: String) -> String {
        let name = (value.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
            .components(separatedBy: .controlCharacters).joined().replacingOccurrences(of: ":", with: "-")
        return name.isEmpty || name == "." || name == ".." ? "Download" : String(name.prefix(200))
    }
    static func markDownloadedFile(_ url: URL, source: URL?) throws {
        var properties: [String: Any] = ["LSQuarantineType": "LSQuarantineTypeWebDownload", "LSQuarantineAgentName": AppIdentity.name, "LSQuarantineTimeStamp": Date()]
        if let source, AddressResolver.isWebURL(source) { properties["LSQuarantineDataURL"] = source }
        try (url as NSURL).setResourceValue(properties, forKey: .quarantinePropertiesKey)
    }
}
