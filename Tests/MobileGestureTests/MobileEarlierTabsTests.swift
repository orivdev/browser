import SwiftUI
import WebKit
import XCTest
import BrowserCore
import BrowserEngine
@testable import OrivMobile

/// The Library's Earlier Tabs on iPhone, from the files a day before left.
@MainActor final class MobileEarlierTabsTests: XCTestCase {
    func testListsADayAndOpensWhatIsClosed() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("earlier-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        func url(_ host: String) -> URL { URL(string: "https://\(host).example/")! }
        let names = [("tides", "Tide tables"), ("coast", "A slower way to walk a coast"), ("cake", "Olive oil lemon cake")]
        let tabs = names.map { TabRecord(title: $0.1, url: url($0.0)) }
        let file = folder.appendingPathComponent("session.json")
        try SessionFileStore(fileURL: file).save(BrowserSnapshot(tabs: tabs))
        let yesterday = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: .now))
        try FileManager.default.setAttributes([.modificationDate: yesterday], ofItemAtPath: file.path)
        let session = BrowserSession(store: SessionFileStore(fileURL: file), dataStore: .nonPersistent(),
                                     adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
        defer { session.shutdown() }
        for tab in session.tabs.dropFirst() { session.closeTab(tab.id) }
        let days = await session.earlierTabs()
        XCTAssertEqual(days.map { $0.tabs.map(\.title) }, [names.map(\.1)])

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        for appearance in [BrowserAppearance.light, .dark] {
            window.rootViewController = UIHostingController(rootView: NavigationStack {
                EarlierTabsView(session: session) { _ in } openAll: { _ in }
            }.browserAppearance(appearance))
            window.makeKeyAndVisible()
            // Reading the files and drawing the rows happen after the first frame.
            try await Task.sleep(for: .seconds(2))
            let picture = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            let shot = XCTAttachment(image: picture); shot.name = "earlier-iphone-\(appearance)"; shot.lifetime = .keepAlways; add(shot)
        }

        session.reopenEarlierTabs(days[0].tabs)
        XCTAssertEqual(session.tabs.count, 3)
        session.openEarlierTab(days[0].tabs[2])
        XCTAssertEqual(session.tabs.count, 3, "It shows the tab that's open")
        XCTAssertEqual(session.selectedTab?.url, days[0].tabs[2].url)
    }
}
