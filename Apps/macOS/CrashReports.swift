import AppKit
import BrowserEngine
import Observation

/// Keep the lock until a normal quit removes the marker, or the OS closes the
/// descriptor. A second instance must neither consume nor clear the owner's run.
final class RunMarker: @unchecked Sendable {
    struct Run: Codable, Equatable {
        let version: String
        let build: String
        let started: Date
        let boot: UUID
    }

    // All mutable state, including the held file descriptor, lives on this queue.
    private let queue = DispatchQueue(label: "Oriv.RunMarker", qos: .utility)
    private var held: (URL, FileHandle)?

    // Unlike subtracting uptime from wall time, the boot session survives clock changes.
    static func bootIdentity() -> UUID? {
        var bytes = [CChar](repeating: 0, count: 64)
        var count = bytes.count
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &count, nil, 0) == 0, count == 37 else { return nil }
        return bytes.withUnsafeBufferPointer { UUID(uuidString: String(cString: $0.baseAddress!)) }
    }

    /// `updating` keeps the version an update replaced quiet. The new version is
    /// still reported, because a crash right after an update matters most.
    func start(in directory: URL, now: Date = .now, updating: Bool = false, boot: @escaping @Sendable () -> UUID? = RunMarker.bootIdentity,
               completed: @escaping @MainActor @Sendable (Bool) -> Void) {
        queue.async {
            let unexpected = self.claim(in: directory, now: now, updating: updating, boot: boot())
            DispatchQueue.main.async { completed(unexpected) }
        }
    }

    private func claim(in directory: URL, now: Date, updating: Bool, boot: UUID?) -> Bool {
        guard held == nil, let boot else { return false }
        let url = directory.appendingPathComponent("running.json")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let fd = open(url.path, O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { return false }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            held = (url, file)
            let previous = try file.read(upToCount: 1024).flatMap { try? JSONDecoder().decode(Run.self, from: $0) }
            let info = Bundle.main.infoDictionary
            let run = Run(version: info?["CFBundleShortVersionString"] as? String ?? "",
                          build: info?["CFBundleVersion"] as? String ?? "", started: now, boot: boot)
            try file.truncate(atOffset: 0)
            try file.seek(toOffset: 0)
            try file.write(contentsOf: JSONEncoder().encode(run))
            guard let previous, previous.boot == boot else { return false }
            return !updating || previous.build == run.build
        } catch {
            clear()
            return false
        }
    }

    // applicationWillTerminate can race the queued start. Drain both before exiting.
    func finish() {
        let done = DispatchGroup()
        queue.async(group: done) { self.clear() }
        done.wait()
    }

    private func clear() {
        guard let (url, file) = held else { return }
        try? file.truncate(atOffset: 0)
        try? FileManager.default.removeItem(at: url)
        try? file.close()
        held = nil
    }
}

@MainActor @Observable final class CrashReports {
    nonisolated static let setting = "Ask to report a crash after an unexpected quit"
    private static let key = "browser.askAfterCrash"
    private let defaults: UserDefaults?
    private let marker = RunMarker()
    private var started = false
    private var openedReport = false
    var asks: Bool {
        didSet {
            defaults?.set(asks, forKey: Self.key)
            if !asks { notice = false }
        }
    }
    var notice = false
    var presented = false

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        asks = defaults?.object(forKey: Self.key) as? Bool ?? true
    }

    func windowOpened() {
        #if !ORIV_BENCH
        guard !started, defaults != nil, !SessionFactory.isTesting, !BackgroundUIMode.isEnabled else { return }
        let env = ProcessInfo.processInfo.environment
        guard env["ORIV_AUTOMATION_LAUNCH"] == nil, env["ORIV_VISUAL_SNAPSHOTS"] == nil,
              env["ORIV_A11Y_AUDIT"] == nil, env["XCTestBundlePath"] == nil,
              !ProcessInfo.processInfo.arguments.contains("--oriv-sync-timing") else { return }
        started = true
        let updating = UpdateRelaunch.isRecent(defaults)
        marker.start(in: URL.cachesDirectory.appendingPathComponent("Oriv"), updating: updating) { [weak self] unexpected in
            guard let self, unexpected, asks, !openedReport else { return }
            notice = true
        }
        #endif
    }

    func finish() { if started { marker.finish() } }

    func show() {
        openedReport = true
        notice = false
        presented = true
    }

    func showsNotice(in controller: BrowserController) -> Bool {
        notice && asks && controller.profile != nil && !controller.session.isExternalPrivate
            && controller.session.selectedTab?.isPrivate == false
    }
}
