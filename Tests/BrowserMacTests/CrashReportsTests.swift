import AppKit
import BrowserCore
import XCTest
@testable import PersonalBrowser

@MainActor final class CrashReportsTests: BackgroundUITestCase {
    private let boot = UUID()
    private var directory: URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    private func start(_ marker: RunMarker, _ folder: URL, boot: UUID?, time: Date = .now, updating: Bool = false) async -> Bool {
        await withCheckedContinuation { continuation in
            marker.start(in: folder, now: time, updating: updating, boot: { boot }) { continuation.resume(returning: $0) }
        }
    }

    func testNormalQuitAndSecondInstanceNeverReport() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let owner = RunMarker(), other = RunMarker()
        let first = await start(owner, dir, boot: boot)
        XCTAssertFalse(first)
        let second = await start(other, dir, boot: boot)
        XCTAssertFalse(second)
        other.finish()
        let url = dir.appendingPathComponent("running.json")
        let stored = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(Set(stored.keys), ["version", "build", "started", "boot"])
        owner.finish()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let next = await start(other, dir, boot: boot)
        XCTAssertFalse(next)
        other.finish()
    }

    func testAbnormalEndConsumedOnceAndClockChangeIgnored() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let marker = RunMarker()
        try seed(dir, boot: boot)
        let abnormal = await start(marker, dir, boot: boot, time: Date(timeIntervalSince1970: 1))
        XCTAssertTrue(abnormal)
        let saved = try JSONDecoder().decode(RunMarker.Run.self, from: Data(contentsOf: dir.appendingPathComponent("running.json")))
        XCTAssertEqual(saved.started, Date(timeIntervalSince1970: 1))
        XCTAssertEqual(saved.boot, boot)
        let twice = await start(marker, dir, boot: boot)
        XCTAssertFalse(twice)
        marker.finish()
        let again = await start(marker, dir, boot: boot)
        XCTAssertFalse(again)
        marker.finish()
    }

    func testUpdateKeepsTheReplacedVersionQuietButReportsTheNewOne() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let current = try XCTUnwrap(Bundle.main.infoDictionary?["CFBundleVersion"] as? String)
        for (build, expected) in [("108", false), (current, true)] {
            let marker = RunMarker()
            try seed(dir, boot: boot, build: build)
            let result = await start(marker, dir, boot: boot, updating: true)
            XCTAssertEqual(result, expected, build)
            marker.finish()
        }
    }

    private func seed(_ dir: URL, boot: UUID, build: String = "108") throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let run = RunMarker.Run(version: "1.7", build: build, started: .now, boot: boot)
        try JSONEncoder().encode(run).write(to: dir.appendingPathComponent("running.json"))
    }

    func testRebootMissingBootAndDamagedMarkerAreSilent() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertNotNil(RunMarker.bootIdentity())
        let marker = RunMarker()
        try seed(dir, boot: UUID())
        for identity in [nil, boot] {
            let result = await start(marker, dir, boot: identity)
            XCTAssertFalse(result)
            marker.finish()
        }
        try Data("bad marker".utf8).write(to: dir.appendingPathComponent("running.json"))
        let invalid = await start(marker, dir, boot: boot)
        XCTAssertFalse(invalid)
        marker.finish()
    }

    func testQuitDuringStartupDrainsMarkerWrite() {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let marker = RunMarker()
        marker.start(in: dir) { _ in }
        marker.finish()
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("running.json").path))
    }

    func testNoticeIsRegularOnlyAndOptOutStillAllowsHelp() throws {
        let profiles = BrowserProfiles(testing: true)
        defer { profiles.shutdown() }
        let reports = profiles.crashReports
        XCTAssertTrue(reports.asks)
        reports.notice = true
        XCTAssertTrue(reports.showsNotice(in: profiles.controller))
        let privateID = profiles.createPrivateWindow()
        XCTAssertFalse(reports.showsNotice(in: try XCTUnwrap(profiles.privateWindows[privateID])))
        profiles.controller.session.addTab(isPrivate: true)
        XCTAssertFalse(reports.showsNotice(in: profiles.controller))
        reports.asks = false
        XCTAssertFalse(reports.notice)
        reports.show()
        XCTAssertTrue(reports.presented)
        XCTAssertFalse(reports.asks)
        let matches = SettingsSearch.matches("crash", in: SettingsSearch.entries(SettingsAvailability()))
        XCTAssertEqual(matches.first?.pane, .privacy)
        XCTAssertEqual(matches.first?.title, CrashReports.setting)
    }

    func testPreferenceIsDeviceLocalAndTestingNeverStartsMarker() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let reports = CrashReports(defaults: defaults)
        reports.asks = false
        XCTAssertFalse(CrashReports(defaults: defaults).asks)
        reports.asks = true
        XCTAssertTrue(CrashReports(defaults: defaults).asks)
        reports.windowOpened()
        reports.finish()
        XCTAssertFalse(reports.notice)
    }

    func testChooserFilterOffMainAndSizeLimitBeforeRead() async throws {
        let dir = directory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Oriv-Dev-2026.ips")
        let enabled = await Task.detached {
            CrashFileFilter().panel(NSObject(), shouldEnable: url)
        }.value
        XCTAssertTrue(enabled)
        XCTAssertFalse(CrashFileFilter.accepts(dir.appendingPathComponent("Other.ips")))
        XCTAssertFalse(CrashFileFilter.accepts(dir.appendingPathComponent("Oriv.ips.txt")))
        let picker = try XCTUnwrap(CrashFileFilter.directory)
        XCTAssertTrue(picker.path.hasSuffix("/Library/Logs/DiagnosticReports"))
        XCTAssertFalse(picker.path.contains("/Containers/"))
        try Data().write(to: url)
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(CrashReport.fileLimit + 1))
        try file.close()
        XCTAssertThrowsError(try CrashFileFilter.read(url, bundleID: "local.example")) {
            XCTAssertEqual($0 as? CrashReport.Failure, .tooLarge)
        }
        let link = dir.appendingPathComponent("Oriv-link.ips")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        XCTAssertThrowsError(try CrashFileFilter.read(link, bundleID: "local.example")) {
            XCTAssertEqual($0 as? CrashReport.Failure, .invalid)
        }
    }

    func testSelectedFileAndPrivatePasteboard() throws {
        let dir = directory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Oriv.ips")
        let file = """
        {"bug_type":"309","bundleID":"local.example"}
        {"faultingThread":0,"threads":[{"frames":[{"imageIndex":0,"imageOffset":36}]}],
        "usedImages":[{"name":"Oriv","path":"/Oriv.app/Contents/MacOS/Oriv","size":64,
        "uuid":"01234567-89AB-4CDE-8FAB-0123456789AB","arch":"arm64"}]}
        """
        try file.write(to: url, atomically: true, encoding: .utf8)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let before = board.changeCount
        let report = try CrashFileFilter.read(url, bundleID: "local.example")
        XCTAssertEqual(board.changeCount, before)
        XCTAssertTrue(CrashReportSheet.copy(report, to: board))
        XCTAssertEqual(board.string(forType: .string), report.text)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), file)
    }
}

@MainActor final class AppUpdaterTests: BackgroundUITestCase {
    private final class Settings: NSObject {
        @objc dynamic var enabled = false
    }

    func testRapidChangesDoNotReplayAnOldSetting() async throws {
        let settings = Settings()
        var values: [Bool] = []
        let observation = AppUpdater.observeSetting(settings, \.enabled) { values.append($0) }
        defer { observation.invalidate() }
        settings.enabled = true
        settings.enabled = false
        try await eventually("the initial value and both changes arrive") { values.count == 3 }
        XCTAssertEqual(values, [false, false, false], "An obsolete value would be written back to the updater")
        settings.enabled = true
        try await eventually("the later choice arrives") { values.last == true }
    }
}
