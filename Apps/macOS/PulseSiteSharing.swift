import AppKit
import BrowserEngine

/// Lets Oriv Pulse, the performance monitor, label each "Oriv Web Content" process with the sites
/// it's showing, for example "github.com, youtube.com".
///
/// Only while Pulse is running, Oriv keeps one small file in its own sandbox container listing each
/// web content process ID and the host names of the regular (never private) tabs it shows. macOS
/// lets only apps signed by the same developer read it without asking. The file is removed when
/// Pulse quits, when Oriv quits, and at the next launch if Oriv stopped unexpectedly. Nothing leaves
/// the Mac. See docs/privacy.md.
@MainActor final class PulseSiteSharing {
    static let shared = PulseSiteSharing()

    /// Oriv Pulse release and development builds.
    nonisolated static let pulseBundleIDs: Set<String> = ["dev.oriv.pulse", "dev.oriv.pulse.debug"]

    /// `<container>/Data/Library/Caches/Oriv Pulse/web-processes.json`, the path Pulse looks for.
    private let fileURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Oriv Pulse", isDirectory: true)
        .appendingPathComponent("web-processes.json")
    private var runningApps: NSKeyValueObservation?
    private var pendingWrite: Task<Void, Never>?
    private var lastWritten: Data?
    private var isSharing = false

    private init() {}

    func start() {
        guard runningApps == nil, !SessionFactory.isTesting else { return }
        #if ORIV_BENCH
        // Benchmarks compare browsers on equal terms; Pulse is quit for campaigns anyway.
        if BenchmarkOptions.disabled.contains("pulse-sharing") { return }
        #endif
        remove()
        // Launch and quit notifications skip menu bar apps such as Pulse; the running-apps list doesn't.
        runningApps = NSWorkspace.shared.observe(\.runningApplications, options: [.initial]) { _, _ in
            Task { @MainActor in PulseSiteSharing.shared.update() }
        }
    }

    func stop() {
        runningApps?.invalidate()
        runningApps = nil
        setSharing(false)
    }

    private func update() {
        let pulseIsRunning = NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier.map(Self.pulseBundleIDs.contains) == true && !$0.isTerminated
        }
        setSharing(pulseIsRunning)
    }

    private func setSharing(_ sharing: Bool) {
        guard sharing != isSharing else { return }
        isSharing = sharing
        if sharing {
            WebContentProcesses.shared.onChange = { [weak self] in self?.scheduleWrite() }
            scheduleWrite()
        } else {
            WebContentProcesses.shared.onChange = nil
            pendingWrite?.cancel()
            pendingWrite = nil
            remove()
        }
    }

    /// Tabs report every navigation; one write a second at most is plenty for a monitor that
    /// refreshes every few seconds.
    private func scheduleWrite() {
        guard pendingWrite == nil else { return }
        pendingWrite = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            pendingWrite = nil
            write()
        }
    }

    private func write() {
        guard isSharing else { return }
        let data = WebContentProcesses.encode(WebContentProcesses.shared.sitesByProcess())
        guard data != lastWritten else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            lastWritten = data
        } catch {
            lastWritten = nil
        }
    }

    private func remove() {
        lastWritten = nil
        try? FileManager.default.removeItem(at: fileURL)
    }
}
