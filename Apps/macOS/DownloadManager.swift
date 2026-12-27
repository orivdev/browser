import AppKit
import BrowserCore
import BrowserEngine
import Darwin
import Network
import Observation
import Synchronization
import WebKit

@MainActor @Observable
final class DownloadItem: Identifiable {
    let id: UUID
    init(id: UUID = UUID()) { self.id = id }
    var name = "Preparing download…"
    var status = "Choosing destination"
    var destination: URL?
    var temporaryURL: URL?
    var isFinished = false
    var isFailed = false
    var isPaused = false
    var isCancelling = false
    /// Cancelled while pausing, so nothing is kept to resume.
    @ObservationIgnored var dropsPause = false
    var bytesReceived: Int64 = 0
    var totalBytes: Int64 = 0
    var sourceURL: URL?
    var isPrivate = false
    /// Finished after a relaunch, but the sandbox no longer allows writing to the destination
    /// chosen before it; the file waits in the profile until the user picks a location.
    var needsSaveLocation = false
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
    /// Restored from a previous launch.
    @ObservationIgnored var isRestored = false
    /// Running when Oriv quit, so it continues by itself at the next launch.
    @ObservationIgnored var resumeOnLaunch = false
    @ObservationIgnored var resumeData: Data?
    @ObservationIgnored var destinationReply: (@MainActor (URL?) -> Void)?
    @ObservationIgnored weak var destinationPanel: NSSavePanel?
    @ObservationIgnored var observations: [NSKeyValueObservation] = []
    @ObservationIgnored var scopedAccess = false
}

/// Passes on a download's progress at most once per `interval`, and always the last of it. WebKit reports
/// progress on any thread, far more often than anything can show it.
final class DownloadProgressRelay: Sendable {
    struct Progress: Equatable, Sendable {
        var received: Int64
        var total: Int64
    }
    private struct State {
        var latest: Progress?
        var isDelivering = false
    }
    private let state = Mutex(State())
    private let interval: Duration
    private let deliver: @MainActor @Sendable (Progress) -> Void

    init(interval: Duration = .milliseconds(125), deliver: @escaping @MainActor @Sendable (Progress) -> Void) {
        self.interval = interval
        self.deliver = deliver
    }

    func send(_ progress: Progress) {
        let starts = state.withLock { state in
            state.latest = progress
            defer { state.isDelivering = true }
            return !state.isDelivering
        }
        guard starts else { return }
        Task { @MainActor in
            while let progress = next() {
                deliver(progress)
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// The newest progress not yet passed on, or nil, which ends the delivery until there is more.
    private func next() -> Progress? {
        state.withLock { state in
            defer { state.latest = nil }
            if state.latest == nil { state.isDelivering = false }
            return state.latest
        }
    }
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
    func needsStore(_ store: WKWebsiteDataStore) -> Bool { items.contains { $0.dataStore === store && (!$0.isFinished || $0.isPaused) } }
    var hasPrivateDownloads: Bool { items.contains { $0.isPrivate && (!$0.isFinished || $0.isPaused) } }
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
    /// A download ended, so what it needed can go.
    @ObservationIgnored var ended: (() -> Void)?
    /// How long to wait before automatic resume attempt `n` (1-based).
    @ObservationIgnored var autoResumeDelay: (Int) -> Duration = DownloadRecovery.delay(forAttempt:)
    /// How long after launch a download that was running at quit continues.
    @ObservationIgnored var launchResumeDelay: Duration = .seconds(2)
    /// A new download has a place to go and has begun.
    @ObservationIgnored var started: ((DownloadItem) -> Void)?
    @ObservationIgnored private let monitorsNetwork: Bool
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var isNetworkAvailable = true
    /// The profile's folder for partial downloads and the list of paused ones. Without it
    /// (tests, private-only windows) partial files are temporary and nothing is kept.
    @ObservationIgnored private let storageDirectory: URL?
    @ObservationIgnored private var hasRestored = false
    @ObservationIgnored private var unreadableRecords = false
    @ObservationIgnored private var isShutDown = false
    private static let recordsName = "downloads.plist"
    private static let cannotResume = "Can’t resume after its private window closed"

    /// `monitorsNetwork` is off only in tests, which drive `networkChanged(_:)` themselves.
    init(monitorsNetwork: Bool = true, storageDirectory: URL? = nil) {
        self.monitorsNetwork = monitorsNetwork
        self.storageDirectory = storageDirectory
        super.init()
    }

    /// `tab` is where it began. A tab can close before WebKit reports its download, whose web view is then
    /// gone, so the tab is asked first. When nobody knows where it began, it counts as private.
    func begin(_ download: WKDownload, from tab: BrowserTab? = nil) {
        guard !isShutDown else { return }  // Left unclaimed, WebKit declines it.
        let item = DownloadItem()
        item.sourceView = download.webView
        let store = download.webView?.configuration.websiteDataStore
        item.isPrivate = tab?.isPrivate ?? store.map { !$0.isPersistent } ?? true
        item.dataStore = store
        item.sourceURL = download.originalRequest?.url
        item.retryRequest = download.originalRequest.flatMap(DownloadRecovery.retryableRequest)
        items.insert(item, at: 0)
        attach(download, to: item)
    }

    private func attach(_ download: WKDownload, to item: DownloadItem) {
        item.download = download; item.isFinished = false; item.isFailed = false; item.isPaused = false
        active[ObjectIdentifier(download)] = item
        download.delegate = self
        endCompletion()
        notifyActivity(for: item)
        let identity = ObjectIdentifier(download)
        let relay = DownloadProgressRelay { [weak self, weak item] progress in
            guard let self, let item, active[identity] === item else { return }
            item.bytesReceived = progress.received; item.totalBytes = progress.total
            refreshProgress()
        }
        let report: @Sendable (Progress) -> Void = { relay.send(.init(received: $0.completedUnitCount, total: $0.totalUnitCount)) }
        item.observations = [
            download.progress.observe(\.completedUnitCount, options: .initial) { progress, _ in report(progress) },
            download.progress.observe(\.totalUnitCount) { progress, _ in report(progress) }
        ]
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping @MainActor (URL?) -> Void) {
        guard let item = active[ObjectIdentifier(download)], item.destinationReply == nil, !item.isCancelling else {
            completionHandler(nil); return
        }
        item.destinationReply = completionHandler
        // A retry writes to the destination already chosen instead of asking again.
        let chosen = item.destination
        if chosen == nil { item.name = Self.safeFilename(suggestedFilename) }
        Task { @MainActor in
            guard active[ObjectIdentifier(download)] === item, item.destinationReply != nil else { return }
            let url: URL?
            if let chosen { url = chosen } else { url = await askForDestination(item, in: nil) }
            guard active[ObjectIdentifier(download)] === item, let reply = item.destinationReply else { return }
            item.destinationReply = nil
            guard let url else {
                item.status = "Cancelled"; item.isFinished = true; finish(download)
                reply(nil); return
            }
            item.scopedAccess = url.startAccessingSecurityScopedResource()
            item.destination = url
            let temporaryURL = partialFileURL(isPrivate: item.isPrivate)
            item.temporaryURL = temporaryURL; item.status = "Downloading"
            reply(temporaryURL)
            // A retry was asked for in the Downloads list, which shows it.
            if chosen == nil { started?(item) }
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let item = active[ObjectIdentifier(download)] else { return }
        if let temporary = item.temporaryURL, let destination = item.destination {
            do {
                // Keep Gatekeeper metadata even when WebKit used a temporary destination.
                try Self.markDownloadedFile(temporary, source: item.isPrivate ? nil : item.sourceURL)
            } catch {
                // Never hand over a file Gatekeeper wouldn't check.
                item.status = "\(OrivStrings.couldNot("save file")): \(error.localizedDescription)"; item.isFailed = true
                item.isFinished = true; finish(download); return
            }
            do {
                try Self.place(temporary, at: destination)
                item.status = "Completed"
            } catch {
                // The sandbox forgets a chosen location when Oriv quits, and a folder can
                // disappear or become read-only. Keep the finished file and ask where to save it.
                item.needsSaveLocation = true
                item.status = item.isRestored ? "Downloaded. Choose where to save it."
                    : "Couldn’t save to that folder. Choose where to save it."
                item.isFinished = true; finish(download, preservingPartial: true); return
            }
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
        if resumeData != nil, DownloadRecovery.isTransientNetworkFailure(error), item.autoResumeAttempts < DownloadRecovery.maxAutomaticAttempts {
            scheduleAutoResume(item)
        }
    }

    func pause(_ item: DownloadItem) {
        guard let download = item.download, !item.isCancelling, item.temporaryURL != nil else { return }
        item.isCancelling = true; item.status = "Pausing…"
        download.cancel { [weak self] data in
            let data = item.dropsPause ? nil : data
            item.isCancelling = false; item.isFinished = true; item.resumeData = data; item.isPaused = data != nil
            item.status = item.dropsPause ? "Cancelled" : data == nil ? "Stopped — this server does not support resuming" : "Paused"
            self?.finish(download, preservingPartial: data != nil)
        }
    }
    func resume(_ item: DownloadItem) { resume(item, automatic: false) }
    private func resume(_ item: DownloadItem, automatic: Bool) {
        guard item.canResume, let data = item.resumeData else { return }
        stopAutoResume(item); item.resumeOnLaunch = false
        if !automatic { item.autoResumeAttempts = 0 }
        guard let view = hostView(for: item) else {
            // Only a private download whose private windows have all closed lands here.
            cleanup(item); item.isPaused = false; item.retryRequest = nil
            item.status = Self.cannotResume
            persist()
            return
        }
        item.resumeData = nil; item.isPaused = false; item.isFailed = false; item.isFinished = false; item.status = "Resuming…"
        persist()
        let partial = item.temporaryURL
        view.resumeDownload(fromResumeData: data) { [weak self] download in
            guard let self, !item.isFinished else { Self.drop(download, partial: partial); return }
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
            guard let self, !item.isFinished else { return }  // Left unclaimed, WebKit declines it.
            self.attach(download, to: item)
        }
    }
    /// WebKit is waiting for a destination. Decline it before asking WebKit to cancel anything else.
    private func declineDestination(_ item: DownloadItem) -> Bool {
        guard let reply = item.destinationReply, let download = item.download else { return false }
        item.destinationReply = nil
        item.destinationPanel?.cancel(nil)
        item.status = "Cancelled"; item.isFinished = true
        finish(download)
        reply(nil)
        return true
    }
    func cancel(_ item: DownloadItem) {
        guard !item.isCancelling else { item.dropsPause = true; return }
        guard !declineDestination(item) else { return }
        item.isCancelling = true
        if let download = item.download {
            download.cancel { [weak self] _ in
                item.isCancelling = false; item.status = "Cancelled"; item.isFinished = true
                self?.finish(download)
            }
        } else {
            cleanup(item); item.isCancelling = false; item.isPaused = false; item.needsSaveLocation = false
            item.isFinished = true; item.status = "Cancelled"
            persist()
            ended?()
        }
    }
    /// Private browsing has ended, so nothing private goes on or starts again. A whole file that still
    /// needs a place to be saved stays.
    func endPrivate() {
        for item in items where item.isPrivate {
            let wasPaused = item.isPaused
            if !item.isFinished || wasPaused { cancel(item) }
            if wasPaused { item.isFailed = false; item.status = Self.cannotResume }
            item.host = nil; item.sourceView = nil
        }
    }
    private func isRemovable(_ item: DownloadItem) -> Bool { item.isFinished && !item.isPaused && !item.needsSaveLocation }
    var canRemoveFinished: Bool { items.contains(where: isRemovable) }
    func removeFinished() {
        for item in items where isRemovable(item) { cleanup(item) }
        items.removeAll(where: isRemovable)
    }
    /// Saves a download finished after a relaunch, once the user picks where it goes.
    func chooseSaveLocation(_ item: DownloadItem) {
        guard item.needsSaveLocation, let temporary = item.temporaryURL else { return }
        Task { @MainActor in
            guard let url = await askForDestination(item, in: item.destination?.deletingLastPathComponent()),
                  !isShutDown, item.needsSaveLocation else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                try Self.markDownloadedFile(temporary, source: item.isPrivate ? nil : item.sourceURL)
                try Self.place(temporary, at: url)
                item.destination = url; item.temporaryURL = nil; item.needsSaveLocation = false; item.status = "Completed"
            } catch { item.status = "\(OrivStrings.couldNot("save file")): \(error.localizedDescription)" }
            persist()
        }
    }
    /// Before quitting: pauses running downloads so they continue at the next launch.
    /// Private ones, and ones still waiting for a destination, stop as before.
    func suspendForQuit() async {
        for item in items { _ = declineDestination(item) }
        let running = items.filter { $0.download != nil && !$0.isCancelling }
        guard !running.isEmpty else { return }
        let pending = QuitBarrier(count: running.count)
        for item in running {
            guard let download = item.download else { pending.arrive(); continue }
            let keep = !item.isPrivate && item.temporaryURL != nil && isStored(item.temporaryURL)
            item.isCancelling = true
            download.cancel { [weak self] data in
                item.isCancelling = false; item.isFinished = true
                let resumable = keep && data != nil
                item.resumeData = resumable ? data : nil; item.isPaused = resumable; item.resumeOnLaunch = resumable
                item.status = resumable ? "Paused" : "Stopped"
                self?.finish(download, preservingPartial: resumable)
                pending.arrive()
            }
        }
        await pending.wait(timeout: .seconds(3))
        persist()
    }
    func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        pathMonitor?.cancel(); pathMonitor = nil
        persist()
        for item in items {
            if declineDestination(item) { continue }
            item.destinationPanel?.cancel(nil)
            if let download = item.download, !item.isCancelling { Self.drop(download, partial: item.temporaryURL) }
            item.isFinished = true
            if item.download == nil, isKept(item) {
                // Its partial file stays for the next launch; only release this launch's access.
                stopAutoResume(item)
                if item.scopedAccess { item.destination?.stopAccessingSecurityScopedResource(); item.scopedAccess = false }
            } else { cleanup(item) }
        }
        ended?()
    }
    /// WebKit can still write the partial file until it has stopped.
    private static func drop(_ download: WKDownload, partial: URL?) {
        download.cancel { _ in if let partial { try? FileManager.default.removeItem(at: partial) } }
    }

    /// Brings back downloads paused in an earlier launch, deleting partial files nothing
    /// refers to. Ones that were running at quit continue after `launchResumeDelay`.
    func restore(dataStore: WKWebsiteDataStore) {
        guard let storageDirectory, !hasRestored else { return }
        hasRestored = true
        let index = storageDirectory.appendingPathComponent(Self.recordsName)
        let records: [SavedDownload]
        do {
            let data = try Data(contentsOf: index)
            do {
                records = try PropertyListDecoder().decode([SavedDownload].self, from: data)
            } catch {
                // Skip orphan cleanup this launch. An atomic rename keeps the original on
                // failure and lets new downloads use the usual index on success.
                let damaged = storageDirectory.appendingPathComponent("downloads.damaged.plist")
                unreadableRecords = Darwin.rename(index.path, damaged.path) != 0
                return
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            records = []
        } catch {
            // No reliable list of orphans. Preserve both the index and its files, including at quit.
            unreadableRecords = true
            return
        }
        var kept: Set<String> = [Self.recordsName]
        for record in records where isStored(record.partial) && FileManager.default.fileExists(atPath: record.partial.path)
            && !items.contains(where: { $0.id == record.id }) {
            let item = DownloadItem(id: record.id)
            item.name = record.name; item.destination = record.destination; item.temporaryURL = record.partial
            item.sourceURL = record.sourceURL; item.retryRequest = record.retryURL.map { URLRequest(url: $0) }
            item.bytesReceived = record.bytesReceived; item.totalBytes = record.totalBytes
            item.dataStore = dataStore; item.isRestored = true; item.isFinished = true
            if let data = record.resumeData {
                item.resumeData = data; item.isPaused = true; item.status = "Paused"
            } else {
                item.needsSaveLocation = true; item.status = "Downloaded. Choose where to save it."
            }
            items.append(item); kept.insert(record.partial.lastPathComponent)
            if record.resumeOnLaunch, item.isPaused {
                item.status = "Continuing shortly…"
                let delay = launchResumeDelay
                item.autoResume = Task { @MainActor [weak self, weak item] in
                    try? await Task.sleep(for: delay)
                    guard !Task.isCancelled, let self, let item else { return }
                    item.autoResume = nil; self.resume(item, automatic: true)
                }
            }
        }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: storageDirectory.path)) ?? []
        for name in files where name.hasPrefix("oriv-download-") && !kept.contains(name) {
            try? FileManager.default.removeItem(at: storageDirectory.appendingPathComponent(name))
        }
        persist()
    }

    private func finish(_ download: WKDownload, preservingPartial: Bool = false) {
        guard let item = active.removeValue(forKey: ObjectIdentifier(download)) else { return }
        let reply = item.destinationReply
        item.destinationReply = nil
        if reply != nil { item.destinationPanel?.cancel(nil) }
        item.observations = []; item.download = nil
        // The last progress may still be waiting its turn.
        item.bytesReceived = max(item.bytesReceived, download.progress.completedUnitCount)
        item.totalBytes = max(item.totalBytes, download.progress.totalUnitCount)
        reply?(nil)
        if !preservingPartial { cleanup(item) }
        persist()
        refreshProgress()
        if item.isFinished && !item.isFailed && item.status == "Completed" && active.isEmpty { showCompletion() }
        notifyActivity(for: item)
        releaseHost(item)
        ended?()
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
    private func askForDestination(_ item: DownloadItem, in directory: URL?) async -> URL? {
        if let chooseDestination { return await chooseDestination(item.name) }
        let panel = NSSavePanel()
        item.destinationPanel = panel
        panel.nameFieldStringValue = item.name; panel.title = "Save download"
        panel.canCreateDirectories = true
        if let directory { panel.directoryURL = directory }
        return await panel.begin() == .OK ? panel.url : nil
    }
    /// Where WebKit writes a download in progress. Regular downloads use the profile's folder
    /// so a paused one survives quitting; private ones stay temporary.
    private func partialFileURL(isPrivate: Bool) -> URL {
        let name = "oriv-download-\(UUID().uuidString)"
        if !isPrivate, let storageDirectory,
           (try? FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)) != nil {
            return storageDirectory.appendingPathComponent(name)
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent(name)
    }
    private func isStored(_ url: URL?) -> Bool {
        guard let url, let storageDirectory else { return false }
        return url.deletingLastPathComponent().standardizedFileURL.path == storageDirectory.standardizedFileURL.path
    }
    /// Kept across launches: a regular download that is paused with resume data, or finished
    /// and waiting for a save location, whose file is in the profile's folder.
    private func isKept(_ item: DownloadItem) -> Bool {
        !item.isPrivate && isStored(item.temporaryURL) && ((item.isPaused && item.resumeData != nil) || item.needsSaveLocation)
    }
    /// Writes the list of kept downloads, or removes it when there are none.
    private func persist() {
        guard let storageDirectory else { return }
        let url = storageDirectory.appendingPathComponent(Self.recordsName)
        let records = items.filter(isKept).compactMap { item in
            item.temporaryURL.map { SavedDownload(
                id: item.id, name: item.name, destination: item.destination, partial: $0,
                resumeData: item.needsSaveLocation ? nil : item.resumeData, sourceURL: item.sourceURL,
                retryURL: item.retryRequest?.url, bytesReceived: item.bytesReceived, totalBytes: item.totalBytes,
                resumeOnLaunch: item.resumeOnLaunch || item.autoResume != nil || item.isWaitingForNetwork) }
        }
        if records.isEmpty {
            if !unreadableRecords { try? FileManager.default.removeItem(at: url) }
            return
        }
        do {
            guard !unreadableRecords else { throw CocoaError(.fileReadCorruptFile) }
            try PropertyListEncoder().encode(records).write(to: url, options: .atomic)
        } catch {
            for item in items where isKept(item) {
                item.status = "Oriv couldn’t save this download for later. Finish it before you quit."
            }
        }
    }
    static func place(_ file: URL, at destination: URL) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: destination.path) else { try files.moveItem(at: file, to: destination); return }
        do {
            _ = try files.replaceItemAt(destination, withItemAt: file)
        } catch where ((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError).map({ $0.domain == NSPOSIXErrorDomain && $0.code == Int(EXDEV) }) == true {
            // Replacing works only within a volume: copy next to the old file first.
            let staged = destination.deletingLastPathComponent()
                .appendingPathComponent(".oriv-\(UUID().uuidString)-\(destination.lastPathComponent)")
            try files.moveItem(at: file, to: staged)
            do { _ = try files.replaceItemAt(destination, withItemAt: staged) }
            catch { try? files.moveItem(at: staged, to: file); throw error }
        }
    }
    /// The tab that began the download when it is still open, otherwise a detached view in
    /// the same data store, kept alive by the item until the download ends.
    private func hostView(for item: DownloadItem) -> WKWebView? {
        if let view = item.sourceView { return view }
        guard let store = item.dataStore, let view = makeHostWebView?(store) else { return nil }
        item.host = view; item.sourceView = view
        return view
    }

    private func releaseHost(_ item: DownloadItem) {
        if item.host != nil { item.host = nil; item.sourceView = nil }
    }

    /// Combined progress of running downloads whose size is known, in whole percents.
    func refreshProgress() {
        var received = 0.0, total = 0.0
        for item in active.values where item.totalBytes > 0 {
            received += Double(min(max(item.bytesReceived, 0), item.totalBytes)); total += Double(item.totalBytes)
        }
        let percent = total > 0 ? Int(received * 100 / total) : nil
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
        stopAutoResume(item); releaseHost(item)
        item.temporaryURL = nil; item.resumeData = nil
        if item.scopedAccess { item.destination?.stopAccessingSecurityScopedResource(); item.scopedAccess = false }
    }
    static func safeFilename(_ value: String) -> String {
        let name = (value.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
            .components(separatedBy: .controlCharacters).joined().replacingOccurrences(of: ":", with: "-")
        var bounded = ""
        for character in name.prefix(200) {
            guard bounded.utf16.count + character.utf16.count <= 255 else { break }
            bounded.append(character)
        }
        return ["", ".", "..", "/"].contains(bounded) ? "Download" : bounded
    }
    static func markDownloadedFile(_ url: URL, source: URL?) throws {
        var properties: [String: Any] = ["LSQuarantineType": "LSQuarantineTypeWebDownload", "LSQuarantineAgentName": AppIdentity.name, "LSQuarantineTimeStamp": Date()]
        if let source, AddressResolver.isWebURL(source) { properties["LSQuarantineDataURL"] = source }
        try (url as NSURL).setResourceValue(properties, forKey: .quarantinePropertiesKey)
    }
}

/// A download kept across launches, in the profile's `downloads.plist`.
struct SavedDownload: Codable {
    var id: UUID
    var name: String
    var destination: URL?
    var partial: URL
    /// Nil once the file is complete and only waits for a save location.
    var resumeData: Data?
    var sourceURL: URL?
    var retryURL: URL?
    var bytesReceived: Int64
    var totalBytes: Int64
    var resumeOnLaunch: Bool
}

/// Waits until every download paused for quitting has reported back, or the timeout passes.
@MainActor private final class QuitBarrier {
    private var remaining: Int
    private var continuation: CheckedContinuation<Void, Never>?
    init(count: Int) { remaining = count }
    func arrive() { remaining -= 1; if remaining <= 0 { release() } }
    func wait(timeout: Duration) async {
        guard remaining > 0 else { return }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            Task { @MainActor [weak self] in try? await Task.sleep(for: timeout); self?.release() }
        }
    }
    private func release() { continuation?.resume(); continuation = nil }
}
