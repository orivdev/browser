import AppKit
import BrowserEngine
import WebKit

/// Prints what a page asks to print, and lays pages out for paper. WebKit draws each page from the main thread's normal run
/// loop: `NSPrintOperation.run()` holds that up, so Save as PDF wrote blank pages without end.
@MainActor final class PagePrinter: NSObject {
    /// The Mac's own print settings, and its panel. Tests print to a file without one.
    static var info = NSPrintInfo.shared
    static var showsPanel = true
    private static var running: PagePrinter?
    private let finished: (Bool) -> Void

    private init(finished: @escaping (Bool) -> Void) { self.finished = finished }

    /// A site's own print layout, as a PDF. The page is made ready first, and put back after.
    static func layOut(_ webView: WKWebView, info: NSPrintInfo, backgrounds: Bool) async throws -> Data {
        guard let window = webView.window, !webView.bounds.isEmpty else { throw PageShot.Failure.unreadable }
        let parent = window.attachedSheet ?? window
        let staging = try await PageStaging.prepare(webView, wrapsCode: true)
        // Preparing a long page can outlast its tab or the preview sheet. Its address may change
        // meanwhile: many pages update it as they scroll.
        guard !Task.isCancelled, webView.window === window, (window.attachedSheet ?? window) === parent,
              !webView.bounds.isEmpty, !webView.isLoading else {
            await staging.finish()
            throw PageShot.Failure.unreadable
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("OrivPrint-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        let info = info.copy() as! NSPrintInfo
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = file
        let preferences = webView.configuration.preferences, printed = preferences.shouldPrintBackgrounds
        preferences.shouldPrintBackgrounds = backgrounds
        let saved = await withCheckedContinuation { done in
            let operation = webView.printOperation(with: info)
            operation.showsPrintPanel = false
            operation.showsProgressPanel = false
            if operation.view?.frame.isEmpty == true { operation.view?.frame = webView.bounds }
            let printer = PagePrinter { done.resume(returning: $0) }
            layouts.insert(printer)
            // The preview is already this window's sheet, and a window can have only one.
            operation.runModal(for: parent, delegate: printer, didRun: #selector(didRun(_:success:contextInfo:)), contextInfo: nil)
        }
        preferences.shouldPrintBackgrounds = printed
        await staging.finish()
        guard saved, let data = try? Data(contentsOf: file) else { throw PageShot.Failure.unreadable }
        return data
    }
    private static var layouts: Set<PagePrinter> = []

    /// Returns false, without calling `finished`, when the window can't show the sheet now.
    @discardableResult static func print(_ webView: WKWebView, frame: NSObject? = nil, title: String,
                                         finished: @escaping (Bool) -> Void = { _ in }) -> Bool {
        guard running == nil, let window = webView.window, window.attachedSheet == nil, !webView.bounds.isEmpty else { return false }
        let info = info.copy() as! NSPrintInfo
        let margin = PagePreview.margin
        info.leftMargin = margin; info.rightMargin = margin; info.topMargin = margin; info.bottomMargin = margin
        webView.configuration.preferences.shouldPrintBackgrounds = PagePreview.printsBackgrounds
        let operation = frame.flatMap { frameOperation(webView, frame: $0, info: info) } ?? webView.printOperation(with: info)
        operation.jobTitle = title
        operation.showsPrintPanel = showsPanel
        operation.showsProgressPanel = showsPanel
        // WebKit hands over a view with no size, which some printers' panels lay out from.
        if operation.view?.frame.isEmpty == true { operation.view?.frame = webView.bounds }
        let printer = PagePrinter(finished: finished)
        running = printer
        operation.runModal(for: window, delegate: printer, didRun: #selector(didRun(_:success:contextInfo:)), contextInfo: nil)
        return true
    }

    /// One frame of a page, as when a page prints an embedded document.
    private static func frameOperation(_ webView: WKWebView, frame: NSObject, info: NSPrintInfo) -> NSPrintOperation? {
        let selector = NSSelectorFromString("_printOperationWithPrintInfo:forFrame:")
        guard webView.responds(to: selector) else { return nil }
        return webView.perform(selector, with: info, with: frame)?.takeUnretainedValue() as? NSPrintOperation
    }

    /// AppKit calls this from the thread that did the printing, not the main one.
    @objc private nonisolated func didRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if Self.running === self { Self.running = nil }
                Self.layouts.remove(self)
                self.finished(success)
            }
        }
    }
}
