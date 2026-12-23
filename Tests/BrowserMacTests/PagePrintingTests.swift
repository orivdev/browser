import AppKit
import BrowserCore
import BrowserEngine
import PDFKit
import SwiftUI
import WebKit
import XCTest
@testable import PersonalBrowser

/// Pages printed to a file, as Save as PDF does.
@MainActor final class PagePrintingTests: BackgroundUITestCase {
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("PagePrintingTests-\(UUID().uuidString).pdf")
    private let paragraphs = (1...120).map { "<p>Paragraph \($0) of the page.</p>" }.joined()

    private func printToFile() throws {
        let info = try XCTUnwrap(NSPrintInfo.shared.copy() as? NSPrintInfo)
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = file
        PagePrinter.info = info; PagePrinter.showsPanel = false
        addTeardownBlock { @MainActor [file] in
            PagePrinter.info = .shared; PagePrinter.showsPanel = true
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func open(_ controller: BrowserController, _ body: String) async throws -> (BrowserTab, NSWindow) {
        try printToFile()
        let host = NSHostingController(rootView: BrowserWindow(controller: controller).browserAppearance(.light))
        host.sizingOptions = []
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = host; window.setContentSize(NSSize(width: 1100, height: 700))
        BackgroundUIMode.show(window, key: true)
        let tab = try XCTUnwrap(controller.session.selectedTab)
        tab.webView.loadHTMLString("<title>A long page</title>" + body, baseURL: URL(string: "https://example.test/long"))
        try await eventually("page loads", timeout: 15) { tab.title == "A long page" && !tab.isLoading && tab.hasRenderedContent && tab.webView.window === window }
        return (tab, window)
    }
    private func printed() async throws -> PDFDocument {
        try await eventually("the file is finished", timeout: 15) { PDFDocument(url: self.file) != nil }
        return try XCTUnwrap(PDFDocument(url: file))
    }

    func testSavingAsPDFHasEveryPageAndItsText() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let (_, window) = try await open(controller, paragraphs); defer { window.close() }
        controller.printPage()
        let document = try await printed(), text = try XCTUnwrap(document.string)
        XCTAssertTrue((2...12).contains(document.pageCount), "\(document.pageCount) pages")
        XCTAssertTrue(text.contains("Paragraph 1 of the page.")); XCTAssertTrue(text.contains("Paragraph 120 of the page."))
        for index in 0..<document.pageCount {
            XCTAssertFalse((document.page(at: index)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Page \(index + 1) isn't blank")
        }
    }

    func testAPagesOwnPrintButtonPrintsItAndThePageCarriesOn() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let (tab, window) = try await open(controller, paragraphs); defer { window.close() }
        try await tab.webView.evaluateJavaScript("setTimeout(() => { window.print(); document.title = 'Printed' }, 0); 0")
        let document = try await printed()
        XCTAssertTrue(document.string?.contains("Paragraph 120 of the page.") == true)
        try await eventually("the page goes on after printing", timeout: 10) { tab.title == "Printed" }
    }
}
