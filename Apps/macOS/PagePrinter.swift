import AppKit
import WebKit

/// Prints a page from a sheet on its window. WebKit draws each page from the main thread's normal run
/// loop: `NSPrintOperation.run()` holds that up, so Save as PDF wrote blank pages without end.
@MainActor final class PagePrinter: NSObject {
    /// The Mac's own print settings, and its panel. Tests print to a file without one.
    static var info = NSPrintInfo.shared
    static var showsPanel = true
    private static var running: PagePrinter?
    private let finished: (Bool) -> Void

    private init(finished: @escaping (Bool) -> Void) { self.finished = finished }

    /// Returns false, without calling `finished`, when the window can't show the sheet now.
    @discardableResult static func print(_ webView: WKWebView, frame: NSObject? = nil, title: String,
                                         finished: @escaping (Bool) -> Void = { _ in }) -> Bool {
        guard running == nil, let window = webView.window, window.attachedSheet == nil else { return false }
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
                Self.running = nil
                self.finished(success)
            }
        }
    }
}
