import Foundation
@testable import BrowserEngine
import WebKit
import XCTest

@MainActor final class WebContentProcessesTests: XCTestCase {
    func testReportsOnlyTheHostOfWebPages() {
        XCTAssertEqual(WebContentProcesses.site(of: URL(string: "https://www.github.com/apple/swift?tab=readme#top")), "github.com")
        XCTAssertEqual(WebContentProcesses.site(of: URL(string: "http://Docs.Example.org:8080/a")), "docs.example.org")
        XCTAssertNil(WebContentProcesses.site(of: URL(string: "about:blank")))
        XCTAssertNil(WebContentProcesses.site(of: URL(string: "file:///tmp/page.html")))
        XCTAssertNil(WebContentProcesses.site(of: nil))
    }

    func testGroupsTabsByProcessAndLeavesOutPrivateTabs() {
        let sites = WebContentProcesses.sitesByProcess([
            (pid: 10, url: URL(string: "https://youtube.com/watch?v=1"), isPrivate: false),
            (pid: 10, url: URL(string: "https://www.github.com/"), isPrivate: false),
            (pid: 10, url: URL(string: "https://github.com/settings"), isPrivate: false),
            (pid: 11, url: URL(string: "https://bank.example/"), isPrivate: true),
            (pid: 12, url: URL(string: "about:blank"), isPrivate: false),
        ])
        XCTAssertEqual(sites, [10: ["github.com", "youtube.com"]])
    }

    func testEncodesTheFormatOrivPulseReads() throws {
        let data = WebContentProcesses.encode([42: ["github.com"], 7: ["apple.com", "swift.org"]])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, 1)
        let processes = try XCTUnwrap(object["processes"] as? [[String: Any]])
        XCTAssertEqual(processes.map { $0["pid"] as? Int }, [7, 42])
        XCTAssertEqual(processes.first?["sites"] as? [String], ["apple.com", "swift.org"])
    }

    /// Byte-for-byte the golden file in orivdev/kit (spec/web-processes-v1.json), which Oriv Pulse
    /// also tests against. Installed versions of both apps depend on it; don't change it here alone.
    func testMatchesTheSharedGoldenFile() {
        let golden = #"{"processes":[{"pid":7,"sites":["apple.com","swift.org"]},{"pid":42,"sites":["github.com"]}],"version":1}"#
        let data = WebContentProcesses.encode([42: ["github.com"], 7: ["apple.com", "swift.org"]])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), golden)
    }

    /// The process identifier comes from WebKit SPI; this fails loudly if a WebKit update removes it.
    func testWebKitStillReportsTheContentProcess() async throws {
        let view = WKWebView(frame: .zero, configuration: {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            return configuration
        }())
        view.loadHTMLString("<p>Hello</p>", baseURL: nil)
        let selector = NSSelectorFromString("_webProcessIdentifier")
        XCTAssertTrue(view.responds(to: selector))
        var pid: Int32 = 0
        for _ in 0..<100 where pid <= 0 {
            try await Task.sleep(for: .milliseconds(50))
            pid = (view.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
        }
        XCTAssertGreaterThan(pid, 0)
    }
}
