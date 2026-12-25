import XCTest
@testable import BrowserCore

final class TabBackupStoreTests: XCTestCase {
    private var folder: URL!
    private var calendar: Calendar!
    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("tab-backups-\(UUID())")
        calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private var store: TabBackupStore { TabBackupStore(directory: folder, calendar: calendar) }
    private func date(_ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }
    private func page(_ address: String) -> TabRecord { TabRecord(title: address, url: URL(string: "https://\(address)")!) }
    private func backup(_ day: Int, hour: Int = 12, _ pages: String...) throws -> TabBackup {
        try XCTUnwrap(TabBackup(savedAt: date(day, hour: hour), tabs: pages.map(page)))
    }

    func testEachDayHasOneCopyAndTheNewestSevenStay() throws {
        for day in 1...9 { try store.save(backup(day, "day\(day).test")) }
        try store.save(backup(9, hour: 23, "later.test"))
        let saved = store.load()
        XCTAssertEqual(saved.map { calendar.component(.day, from: $0.savedAt) }, [9, 8, 7, 6, 5, 4, 3])
        XCTAssertEqual(saved.first?.tabs.first?.title, "later.test")
        let file = folder.appendingPathComponent("2026-12-09.json")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
    }

    func testEmptyTabsArentKept() {
        XCTAssertNil(TabBackup(savedAt: .now, tabs: [TabRecord()]))
        XCTAssertEqual(TabBackup(savedAt: .now, tabs: [TabRecord(), page("a.test")])?.tabs.count, 1)
    }

    func testErasingPagesRewritesEachDayAndDropsAnEmptyOne() throws {
        try store.save(backup(1, "gone.test")); try store.save(backup(2, "gone.test", "kept.test"))
        try store.removeTabs { $0.host == "gone.test" }
        XCTAssertEqual(store.load().map { $0.tabs.map(\.title) }, [["kept.test"]])
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            XCTAssertFalse(try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8).contains("gone.test"))
        }
        try store.removeAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertNoThrow(try store.removeAll())
    }

    func testAddressesOfOnePageMatch() {
        func same(_ a: String, _ b: String) -> Bool { URL(string: a)!.pageAddress == URL(string: b)!.pageAddress }
        XCTAssertTrue(same("https://a.test", "https://a.test/")); XCTAssertTrue(same("https://a.test?q=1", "https://a.test/?q=1#"))
        XCTAssertFalse(same("https://a.test/b", "https://a.test/b/")); XCTAssertFalse(same("https://a.test/#/in", "https://a.test/#/out"))
        XCTAssertFalse(same("https://a.test/?q=a%2Fb", "https://a.test/?q=a/b"))
    }

    func testDamagedDaySurvivesReplacementAndDoesNotEvictAReadableDay() throws {
        for day in 1...6 { try store.save(backup(day, "example.test")) }
        let file = folder.appendingPathComponent("2026-12-07.json")
        let truncated = Data("{".utf8)
        try truncated.write(to: file)
        XCTAssertThrowsError(try store.save(backup(7, "example.test")))
        try store.save(backup(8, "example.test"))
        XCTAssertEqual(store.load().count, 7)
        XCTAssertEqual(try Data(contentsOf: file), truncated)
        try store.save(backup(9, "example.test"))
        XCTAssertEqual(try Data(contentsOf: file), truncated)
    }

    func testDamagedAndOtherFilesAreLeftOut() throws {
        try store.save(backup(1, "a.test"))
        try Data("not json".utf8).write(to: folder.appendingPathComponent("2026-12-02.json"))
        try Data().write(to: folder.appendingPathComponent("notes.txt"))
        XCTAssertEqual(store.load().count, 1)
        for day in 3...10 { try store.save(backup(day, "a.test")) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("notes.txt").path))
    }
}
