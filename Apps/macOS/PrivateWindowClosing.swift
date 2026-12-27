import AppKit
import BrowserEngine
import SwiftUI

/// What quitting Oriv, or closing a private window, would stop or lose.
@MainActor struct UnfinishedWork {
    let downloads, privateDownloads, unsavedDownloads, edited: Bool
    /// Passwords are being imported. Only quitting stops that.
    let importing: Bool

    /// `closed` is a page that is going anyway.
    init(in controllers: [BrowserController], without closed: BrowserTab? = nil, importing: Bool = false) {
        self.importing = importing
        let items = controllers.flatMap(\.downloads.items)
        downloads = items.contains { !$0.isFinished }
        privateDownloads = items.contains { !$0.isFinished && $0.isPrivate }
        // Paused, or waiting for a place to save. Oriv keeps a regular one for the next launch.
        unsavedDownloads = items.contains { $0.isPrivate && ($0.isPaused || $0.needsSaveLocation) }
        edited = controllers.contains { $0.session.livePages.contains { $0 !== closed && $0.hasEditedFields } }
    }

    var losesDownloads: Bool { downloads || unsavedDownloads }
    var isEmpty: Bool { !losesDownloads && !edited && !importing }

    func message(quitting: Bool) -> String {
        let stopped = quitting ? privateDownloads : downloads
        return [
            quitting && downloads ? "Downloads will pause and continue when you next open Oriv." : nil,
            stopped ? "Private downloads will stop." : nil,
            unsavedDownloads ? "Private downloads that aren’t saved yet will be deleted." : nil,
            importing ? "Oriv is still importing passwords. What isn’t saved yet will be missing until you import again." : nil,
            edited ? "Some pages have text you typed that hasn’t been sent." : nil,
        ].compactMap(\.self).joined(separator: " ")
    }
}

extension BrowserController {
    /// Closing a private window ends its session, so it asks once, by the same rules as quitting.
    /// The session's small windows go with it, and count too.
    func confirmEndingSession() -> Bool {
        let work = UnfinishedWork(in: [self])
        // Without tabs the session is over: the last one was asked about when it closed.
        guard session.isExternalPrivate, !session.tabs.isEmpty, !work.isEmpty else { return true }
        let alert = NSAlert(); alert.messageText = "Close Private Window?"
        alert.informativeText = work.message(quitting: false)
        alert.addButton(withTitle: "Keep Browsing"); alert.addButton(withTitle: "Close Window")
        return askBeforeClosing(alert) == .alertSecondButtonReturn
    }

    /// A page closed itself. After the last private one, an empty tab keeps private browsing, or the private
    /// window, while there is something to lose, and closing that asks.
    func closeByPage(_ tab: BrowserTab) {
        let loses = session.isExternalPrivate ? session.tabs.map(\.id) == [tab.id] && !UnfinishedWork(in: [self], without: tab).isEmpty
            : session.stopsPrivateDownloads(closing: [tab.id])
        if loses { session.addTab(isPrivate: true, select: session.selectedTabID == tab.id) }
        session.closeTab(tab.id)
    }
}

/// Asks before a private window closes, whether by its red button, a menu or a shortcut. SwiftUI's own
/// window delegate can't ask, so this one stands in front of it and passes everything else on.
@MainActor final class PrivateWindowGuard: NSObject, NSWindowDelegate {
    weak var controller: BrowserController?
    nonisolated(unsafe) private weak var next: (any NSWindowDelegate)?

    func attach(to window: NSWindow) {
        guard window.delegate !== self else { return }
        next = window.delegate
        window.delegate = self
    }
    func detach(from window: NSWindow) {
        if window.delegate === self { window.delegate = next }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        next?.windowShouldClose?(sender) != false && controller?.confirmEndingSession() != false
    }
    nonisolated override func responds(to selector: Selector!) -> Bool { super.responds(to: selector) || next?.responds(to: selector) == true }
    nonisolated override func forwardingTarget(for selector: Selector!) -> Any? { next }
}

struct PrivateWindowClosing: NSViewRepresentable {
    let controller: BrowserController

    func makeNSView(context: Context) -> GuardView { GuardView() }
    func updateNSView(_ view: GuardView, context: Context) { view.closing.controller = controller }

    final class GuardView: NSView {
        let closing = PrivateWindowGuard()
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if let window { closing.detach(from: window) }
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { closing.attach(to: window) }
        }
    }
}
