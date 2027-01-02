import BrowserCore
import BrowserEngine
import UIKit
import WebKit
import Observation
import os

@MainActor final class MobileWebDelegate: NSObject, SessionWebUIDelegate {
    weak var session: BrowserSession?
    weak var tab: BrowserTab?
    var contextCancellation: MobileGestureCancellation?
    weak var controller: MobileController?
    var touchedLinkTitle = "Link"
    var touchedImageURL: URL?
    var touchedImageLinkURL: URL?
    var touchedImageRevision: Int?
    var touchedImageTime: TimeInterval = 0
    var imageTransfers: [UUID: MobileImageTransfer] = [:]
    var imageMenuInteraction: UIEditMenuInteraction?
    var imageMenuTarget: (image: URL, link: URL?, revision: Int)?
    init(session: BrowserSession, tab: BrowserTab) { self.session = session; self.tab = tab }
    static var presenter: UIViewController? {
        var controller = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }.flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController
        while let presented = controller?.presentedViewController { controller = presented }
        return controller
    }
    /// Something opened from a share sheet is open over it, such as a message. Also while Oriv isn't in front,
    /// when a page or a profile can go too.
    static var isUsingSharedItem: Bool {
        func shares(_ controller: UIViewController) -> Bool { controller is UIActivityViewController || controller.children.contains(where: shares) }
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).contains { window in
            var controller = window.rootViewController
            while let current = controller, let presented = current.presentedViewController {
                if shares(current) { return true }
                controller = presented
            }
            return false
        }
    }
    private weak var pendingDialog: WebsiteDialog?
    isolated deinit { cancelDialog() }
    static var idlePresenter: UIViewController? {
        guard let presenter, presenter.presentingViewController == nil, !presenter.isBeingDismissed,
              presenter.viewIfLoaded?.window != nil, !(presenter is UIAlertController) else { return nil }
        return presenter
    }
    private var websitePresenter: UIViewController? {
        guard let session, let tab, session.isProfileActive, session.selectedTab === tab,
              controller?.sheet == nil, pendingDialog == nil else { return nil }
        return Self.idlePresenter
    }

    /// A menu, sheet or the tab grid that is still closing isn't a reason to refuse a
    /// website: a sign-in can arrive right after its address is chosen. Anything that
    /// stays open is.
    private func whenPresentable(_ show: @escaping @MainActor (UIViewController) -> Void,
                                 otherwise refuse: @escaping @MainActor () -> Void) {
        if let presenter = websitePresenter { show(presenter); return }
        let revision = tab?.documentRevision
        guard mayPresentSoon(revision) else { refuse(); return }
        Task { @MainActor [weak self] in
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, mayPresentSoon(revision) else { break }
                if let presenter = websitePresenter { show(presenter); return }
            }
            refuse()
        }
    }
    private func mayPresentSoon(_ revision: Int?) -> Bool {
        guard let session, let tab, let controller, session.isProfileActive, session.selectedTab === tab,
              tab.documentRevision == revision, pendingDialog == nil else { return false }
        return controller.sheet == nil || controller.sheet == .tabs
    }

    // UIKit may release an alert without running either action. The actions own the
    // reply, and the tab can also cancel it while the alert is still on screen.
    @MainActor private final class WebsiteDialog {
        weak var alert: UIAlertController?
        private var reply: (@MainActor (Bool) -> Void)?
        init(_ alert: UIAlertController, reply: @escaping @MainActor (Bool) -> Void) {
            self.alert = alert; self.reply = reply
        }
        func resolve(_ accepted: Bool) {
            let callback = reply
            reply = nil
            callback?(accepted)
        }
        isolated deinit { reply?(false) }
    }

    func cancelDialog() {
        guard let dialog = pendingDialog else { return }
        pendingDialog = nil
        dialog.alert?.dismiss(animated: false)
        dialog.resolve(false)
    }

    private func present(_ alert: UIAlertController, from presenter: UIViewController,
                         accept: String = "OK", cancellable: Bool = true, reply: @escaping @MainActor (Bool) -> Void) {
        let dialog = WebsiteDialog(alert, reply: reply)
        pendingDialog = dialog
        if cancellable {
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in dialog.resolve(false) })
        }
        alert.addAction(UIAlertAction(title: accept, style: .default) { _ in dialog.resolve(true) })
        presenter.present(alert, animated: true)
        if alert.presentingViewController == nil { cancelDialog() }
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // Window creation can reach the UI delegate before navigation policy.
        guard navigationAction.targetFrame == nil, navigationAction.request.url?.scheme?.lowercased() != "data",
              let session, session.isProfileActive, let tab else { return nil }
        if tab.handleAppLink(navigationAction) { return nil }
        return session.openPopup(from: tab, url: navigationAction.request.url, configuration: configuration)
    }
    func webViewDidClose(_ webView: WKWebView) { if let tab { controller?.closeByPage(tab) } }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
        let alert = dialog(message, frame: frame)
        whenPresentable({ [weak self] presenter in
            guard let self else { completionHandler(); return }
            present(alert, from: presenter, cancellable: false) { _ in completionHandler() }
        }, otherwise: completionHandler)
    }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
        let alert = dialog(message, frame: frame)
        whenPresentable({ [weak self] presenter in
            guard let self else { completionHandler(false); return }
            present(alert, from: presenter, reply: completionHandler)
        }, otherwise: { completionHandler(false) })
    }
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
        let alert = dialog(prompt, frame: frame); alert.addTextField { $0.text = defaultText }
        whenPresentable({ [weak self] presenter in
            guard let self else { completionHandler(nil); return }
            present(alert, from: presenter) { [weak alert] accepted in
                completionHandler(accepted ? alert?.textFields?.first?.text : nil)
            }
        }, otherwise: { completionHandler(nil) })
    }
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        guard let session, let tab else { decisionHandler(.deny); return }
        var components = URLComponents(); components.scheme = origin.protocol; components.host = origin.host
        if origin.port > 0 { components.port = origin.port }
        let rule = session.settings.rule(for: components.url, isPrivate: tab.isPrivate)
        let blocked = (type != .microphone && rule.camera == .block) || (type != .camera && rule.microphone == .block)
        guard !blocked else { decisionHandler(.deny); return }
        whenPresentable({ _ in decisionHandler(.prompt) }, otherwise: { decisionHandler(.deny) })
    }
    func authenticate(_ challenge: URLAuthenticationChallenge,
                      completion: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.previousFailureCount < 3 else { completion(.cancelAuthenticationChallenge, nil); return }
        let revision = tab?.documentRevision
        let alert = UIAlertController(title: "Sign in to \(challenge.protectionSpace.host)", message: challenge.protectionSpace.protocol == "https" ? "Website sign-in" : "This connection is not encrypted.", preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "Username"; $0.textContentType = .username; $0.autocapitalizationType = .none }
        alert.addTextField { $0.placeholder = "Password"; $0.textContentType = .password; $0.isSecureTextEntry = true }
        whenPresentable({ [weak self] presenter in
            guard let self else { completion(.cancelAuthenticationChallenge, nil); return }
            present(alert, from: presenter, accept: "Sign in") { [weak self, weak alert] accepted in
                guard accepted, let self, let tab, session?.selectedTab === tab, tab.documentRevision == revision,
                      let fields = alert?.textFields, fields.count == 2 else { completion(.cancelAuthenticationChallenge, nil); return }
                completion(.useCredential, URLCredential(user: fields[0].text ?? "", password: fields[1].text ?? "", persistence: .forSession))
            }
        }, otherwise: { completion(.cancelAuthenticationChallenge, nil) })
    }
    private func dialog(_ message: String, frame: WKFrameInfo) -> UIAlertController {
        UIAlertController(title: frame.securityOrigin.host.isEmpty ? "Website message" : frame.securityOrigin.host,
                          message: String(message.prefix(4000)), preferredStyle: .alert)
    }
}

@MainActor @Observable final class MobileDownloads: NSObject, WKDownloadDelegate {
    struct Entry: Identifiable {
        let id: UUID
        var name: String
        var url: URL?
        var status: String
        var isActive = true
        var bytesReceived: Int64 = 0
        var totalBytes: Int64 = 0
        /// Stopped with resume data; Resume continues from the partial file.
        var canResume = false
        /// Failed without resume data, but a plain web GET that can start over.
        var canRetry = false
    }
    private let stagingDirectory: URL
    init(stagingDirectory: URL = SessionFactory.downloadStagingDirectory(for: nil)) {
        self.stagingDirectory = stagingDirectory
        // iPhone downloads last for one run of the app. Files from an earlier run, private
        // ones included, have no entry left to save or share them from, so remove them.
        if Self.cleanedDirectories.insert(stagingDirectory.standardizedFileURL.path).inserted {
            try? FileManager.default.removeItem(at: stagingDirectory)
        }
    }
    private static var cleanedDirectories: Set<String> = []
    var entries: [Entry] = [] {
        didSet { if entries.isEmpty == hasActivity { hasActivity = !entries.isEmpty } }
    }
    var activeCount: Int { entries.filter(\.isActive).count }
    /// Stored on its own: the browser view reads it, and mustn't be redrawn for each piece of progress.
    private(set) var hasActivity = false
    /// Supplies a web view in a data store when the tab that began a download is gone.
    @ObservationIgnored var makeHostWebView: ((WKWebsiteDataStore) -> WKWebView?)?
    /// A download ended, so what it needed can go.
    @ObservationIgnored var ended: (() -> Void)?
    /// How long to wait before automatic resume attempt `n` (1-based).
    @ObservationIgnored var autoResumeDelay: (Int) -> Duration = DownloadRecovery.delay(forAttempt:)
    @ObservationIgnored private var observations: [UUID: [NSKeyValueObservation]] = [:]
    /// Progress not shown yet, newest only.
    @ObservationIgnored private let progress = OSAllocatedUnfairLock(initialState: WaitingProgress())
    private struct WaitingProgress: Sendable {
        var values: [UUID: (received: Int64, total: Int64)] = [:]
        /// The attempt each download is on. A resumed or retried download has a new one, and a late
        /// value from the attempt before it counts for nothing.
        var attempts: [UUID: UUID] = [:]
        var isScheduled = false
    }
    private static let progressInterval: Duration = .milliseconds(125)
    @ObservationIgnored private var active: [ObjectIdentifier: (WKDownload, UUID, URL?)] = [:]
    /// What each download needs to continue or start over after it stops.
    private struct Recovery {
        weak var source: WKWebView?
        weak var store: WKWebsiteDataStore?
        var isPrivate = false
        var host: WKWebView?
        var request: URLRequest?
        var destination: URL?
        var resumeData: Data?
        var autoResume: Task<Void, Never>?
        var attempts = 0
        var bytesAtLastFailure: Int64 = 0
        /// Stopped by a network failure, so returning to the foreground resumes it.
        var resumesInForeground = false
    }
    @ObservationIgnored private var recovery: [UUID: Recovery] = [:]

    func needsStore(_ store: WKWebsiteDataStore) -> Bool {
        entries.contains { ($0.isActive || $0.canResume) && recovery[$0.id]?.store === store }
    }

    var hasPrivateDownloads: Bool { entries.contains { ($0.isActive || $0.canResume) && recovery[$0.id]?.isPrivate == true } }

    func begin(_ download: WKDownload, isPrivate: Bool = false) {
        let id = UUID(); entries.insert(Entry(id: id, name: "Download", status: "Starting"), at: 0)
        recovery[id] = Recovery(source: download.webView, store: download.webView?.configuration.websiteDataStore, isPrivate: isPrivate,
                                request: download.originalRequest.flatMap(DownloadRecovery.retryableRequest))
        track(download, id: id, destination: nil)
    }
    private func track(_ download: WKDownload, id: UUID, destination: URL?) {
        active[ObjectIdentifier(download)] = (download, id, destination); download.delegate = self
        let attempt = beginAttempt(id)
        observations[id] = [download.progress.observe(\.completedUnitCount, options: [.initial, .new]) { [weak self] value, _ in
            self?.progressed(id, attempt: attempt, received: value.completedUnitCount, total: value.totalUnitCount)
        }, download.progress.observe(\.totalUnitCount, options: [.initial, .new]) { [weak self] value, _ in
            self?.progressed(id, attempt: attempt, received: value.completedUnitCount, total: value.totalUnitCount)
        }]
    }
    func beginAttempt(_ id: UUID) -> UUID {
        let attempt = UUID()
        progress.withLock { $0.attempts[id] = attempt; $0.values[id] = nil }
        return attempt
    }
    private func endAttempt(_ id: UUID) {
        progress.withLock { $0.attempts[id] = nil; $0.values[id] = nil }
    }
    /// WebKit calls this on any thread, far more often than the list needs. Shows the first value
    /// at once, then the newest one about eight times a second. The last value is always shown.
    nonisolated func progressed(_ id: UUID, attempt: UUID, received: Int64, total: Int64) {
        let starts = progress.withLock { waiting in
            guard waiting.attempts[id] == attempt else { return false }
            waiting.values[id] = (max(0, received), max(0, total))
            defer { waiting.isScheduled = true }
            return !waiting.isScheduled
        }
        guard starts else { return }
        Task { @MainActor [weak self] in
            while self?.showProgress() == true { try? await Task.sleep(for: Self.progressInterval) }
        }
    }
    /// Returns false once nothing new is waiting; the next value then starts a new round.
    private func showProgress() -> Bool {
        let values = progress.withLock { waiting in
            defer { waiting.values = [:] }
            if waiting.values.isEmpty { waiting.isScheduled = false }
            return waiting.values
        }
        // A stopped download already shows its final size, which a late value mustn't replace.
        for (id, value) in values where entries.contains(where: { $0.id == id && $0.isActive }) {
            update(id) { $0.bytesReceived = value.received; $0.totalBytes = value.total }
        }
        return !values.isEmpty
    }
    /// The download stopped: shows where it got to without waiting for the next round.
    private func showFinalProgress(_ download: WKDownload, _ id: UUID) {
        endAttempt(id)
        let received = max(0, download.progress.completedUnitCount), total = max(0, download.progress.totalUnitCount)
        update(id) { $0.bytesReceived = received; $0.totalBytes = total }
    }
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping @MainActor (URL?) -> Void) {
        guard let entry = active[ObjectIdentifier(download)] else { completionHandler(nil); return }
        let name = String(URL(fileURLWithPath: suggestedFilename).lastPathComponent.prefix(160))
        let directory = stagingDirectory.appendingPathComponent(entry.1.uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(name.isEmpty || name == "." || name == ".." ? "download" : name)
            try? FileManager.default.removeItem(at: url)  // A retry starts over in the same folder.
            active[ObjectIdentifier(download)] = (download, entry.1, url)
            recovery[entry.1]?.destination = url
            update(entry.1) { $0.name = url.lastPathComponent; $0.status = "Downloading" }; completionHandler(url)
        } catch {
            active[ObjectIdentifier(download)] = nil; completionHandler(nil)
            stop(entry.1, status: error.localizedDescription)
        }
    }
    func downloadDidFinish(_ download: WKDownload) {
        guard let entry = active.removeValue(forKey: ObjectIdentifier(download)) else { return }
        observations[entry.1] = nil; recovery[entry.1] = nil
        showFinalProgress(download, entry.1)
        update(entry.1) { $0.url = entry.2; $0.status = "Ready to save to Files or share"; $0.isActive = false; $0.canRetry = false }
        ended?()
    }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let entry = active.removeValue(forKey: ObjectIdentifier(download)) else { return }
        let id = entry.1
        observations[id] = nil
        showFinalProgress(download, id)
        guard var state = recovery[id] else {
            update(id) { $0.status = error.localizedDescription; $0.isActive = false }; return
        }
        state.host = nil; state.resumeData = resumeData
        let received = entries.first(where: { $0.id == id })?.bytesReceived ?? 0
        // An attempt that got further than the last one earns a fresh set of automatic tries.
        if received > state.bytesAtLastFailure { state.attempts = 0 }
        state.bytesAtLastFailure = received
        let transient = resumeData != nil && DownloadRecovery.isTransientNetworkFailure(error)
        state.resumesInForeground = transient
        let automatic = transient && state.attempts < DownloadRecovery.maxAutomaticAttempts
        if !automatic, resumeData == nil { removePartial(id) }
        let canRetry = resumeData == nil && state.request != nil
        recovery[id] = state
        update(id) {
            $0.isActive = false; $0.canResume = resumeData != nil; $0.canRetry = canRetry
            $0.status = automatic ? "Connection interrupted — resuming automatically…" : error.localizedDescription
        }
        if automatic { scheduleAutoResume(id) }
        ended?()
    }
    private func scheduleAutoResume(_ id: UUID) {
        guard var state = recovery[id] else { return }
        state.attempts += 1
        let delay = autoResumeDelay(state.attempts)
        state.autoResume = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.recovery[id]?.autoResume = nil
            self.resume(id, automatic: true)
        }
        recovery[id] = state
    }
    func resume(_ id: UUID) { resume(id, automatic: false) }
    private func resume(_ id: UUID, automatic: Bool) {
        guard var state = recovery[id], let data = state.resumeData else { return }
        state.autoResume?.cancel(); state.autoResume = nil; state.resumesInForeground = false
        if !automatic { state.attempts = 0 }
        guard let view = hostView(&state) else {
            state.resumeData = nil; state.request = nil; recovery[id] = state; removePartial(id)
            update(id) { $0.canResume = false; $0.canRetry = false; $0.status = Self.cannotResume }
            return
        }
        state.resumeData = nil; recovery[id] = state
        let destination = state.destination
        update(id) { $0.isActive = true; $0.canResume = false; $0.canRetry = false; $0.status = "Resuming…" }
        view.resumeDownload(fromResumeData: data) { [weak self] download in
            guard let self, self.entries.first(where: { $0.id == id })?.isActive == true else { download.cancel { _ in }; return }
            self.track(download, id: id, destination: destination)
            self.update(id) { $0.status = "Downloading" }
        }
    }
    func retry(_ id: UUID) {
        guard var state = recovery[id], let request = state.request,
              entries.first(where: { $0.id == id })?.canRetry == true else { return }
        guard let view = hostView(&state) else {
            state.request = nil; recovery[id] = state
            update(id) { $0.canRetry = false; $0.status = "Can’t retry after its private tabs closed" }
            return
        }
        recovery[id] = state
        update(id) { $0.isActive = true; $0.canRetry = false; $0.bytesReceived = 0; $0.totalBytes = 0; $0.status = "Retrying…" }
        view.startDownload(using: request) { [weak self] download in
            guard let self, self.entries.first(where: { $0.id == id })?.isActive == true else { return }  // Left unclaimed, WebKit declines it.
            self.track(download, id: id, destination: nil)
        }
    }
    /// Resumes downloads a network failure stopped, as when iOS cut them off in the background,
    /// without waiting for a pending automatic attempt.
    func resumeInterrupted() {
        for (id, state) in recovery where state.resumesInForeground && state.resumeData != nil {
            resume(id, automatic: true)
        }
    }
    /// The tab that began the download when it is still open, otherwise a detached view in its data store.
    private func hostView(_ state: inout Recovery) -> WKWebView? {
        if let view = state.source { return view }
        guard let store = state.store, let view = makeHostWebView?(store) else { return nil }
        state.host = view; state.source = view
        return view
    }
    private static let cannotResume = "Can’t resume after its private tabs closed"
    func cancel(_ id: UUID) { stop(id, status: "Cancelled") }
    /// Private browsing has ended, so nothing private goes on or starts again. A finished file has no
    /// recovery and stays.
    func endPrivate() {
        for (id, state) in recovery where state.isPrivate {
            guard let entry = entries.first(where: { $0.id == id }) else { continue }
            if entry.isActive { cancel(id) }
            else if entry.canResume { stop(id, status: Self.cannotResume) }
            else { recovery[id]?.source = nil }
        }
    }
    /// The profile is going, and nothing could resume what it leaves.
    func shutdown() { recovery.keys.forEach(cancel) }
    private func stop(_ id: UUID, status: String) {
        // A Cancel tap may have left the progress row just as WebKit finished.
        guard let state = recovery.removeValue(forKey: id) else { return }
        state.autoResume?.cancel()
        if let pair = active.first(where: { $0.value.1 == id }) {
            pair.value.0.cancel { _ in }; active.removeValue(forKey: pair.key)
        }
        observations[id] = nil
        endAttempt(id)
        removePartial(id)
        update(id) { $0.status = status; $0.isActive = false; $0.canResume = false; $0.canRetry = false }
        ended?()
    }
    private func removePartial(_ id: UUID) {
        try? FileManager.default.removeItem(at: stagingDirectory.appendingPathComponent(id.uuidString, isDirectory: true))
    }
    private func update(_ id: UUID, change: (inout Entry) -> Void) { if let index = entries.firstIndex(where: { $0.id == id }) { change(&entries[index]) } }
}
