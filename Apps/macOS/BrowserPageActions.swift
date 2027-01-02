import AppKit
import BrowserCore
import BrowserEngine
import UniformTypeIdentifiers
import WebKit

struct BrowserActionError {
    let title: String
    let message: String
}

extension BrowserController {
    func importBookmarks() {
        Task { @MainActor in
            let panel = NSOpenPanel(); panel.allowedContentTypes = [.html]; panel.allowsMultipleSelection = false
            panel.message = "Choose an HTML bookmark export from your other browser. Only links and titles are imported."
            guard await panel.begin() == .OK, let url = panel.url else { return }
            await importBookmarks(from: url)
        }
    }
    func importBookmarks(from url: URL, asks: (NSAlert) -> Bool = { $0.runModal() == .alertFirstButtonReturn }) async {
        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            // Private windows have nowhere to keep them, and a profile whose saving is paused would lose them.
            guard !session.isExternalPrivate, session.canPersist else { throw BookmarkImportError.savingPaused }
            let parsed = try await BookmarkTransfer.read(from: url)
            // The person can leave this profile meanwhile, and archive it.
            let left = BrowserActionError(title: "Couldn’t import bookmarks", message: "You left this profile before the import finished, so nothing was added.")
            guard session.isProfileActive else { browserError = left; return }
            let name = profile?.name ?? "this profile"
            let alert = NSAlert(); alert.messageText = "Import \(parsed.bookmarks.count) bookmark link\(parsed.bookmarks.count == 1 ? "" : "s") into \(name)?"
            alert.informativeText = "Links will be added to this profile’s bookmarks. Existing links are skipped. Folders, passwords, history and website data are not imported. \(parsed.skipped) invalid or duplicate entries were skipped."
            alert.addButton(withTitle: "Import"); alert.addButton(withTitle: "Cancel")
            guard !parsed.bookmarks.isEmpty else { browserError = BrowserActionError(title: "Couldn’t import bookmarks", message: "The file had no HTTP or HTTPS bookmark links."); return }
            guard asks(alert) else { return }
            guard session.isProfileActive else { browserError = left; return }
            let count = try session.importAndSaveBookmarks(parsed.bookmarks)
            guard count > 0 else { browserNotice = "You already had all of these bookmarks in \(name)."; return }
            browserNotice = "Imported \(count) new bookmark link\(count == 1 ? "" : "s") into \(name). Bookmarks you already had were kept."
            noticeOffersImportUndo = true
        } catch { browserError = BrowserActionError(title: "Couldn’t import bookmarks", message: error.localizedDescription) }
    }
    func undoBookmarkImport() {
        if noticeOffersImportUndo { browserNotice = nil }
        session.undoBookmarkImport()
    }
    func exportBookmarks() {
        let data = BookmarkTransfer.export(savedBookmarks)
        Task { @MainActor in
            let panel = NSSavePanel(); panel.allowedContentTypes = [.html]; panel.nameFieldStringValue = "Oriv Bookmarks.html"
            guard await panel.begin() == .OK, let url = panel.url else { return }
            let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
            do { try data.write(to: url, options: .atomic) }
            catch { browserError = BrowserActionError(title: "Couldn’t export bookmarks", message: error.localizedDescription) }
        }
    }
    func printPage(_ page: BrowserTab? = nil) {
        guard let tab = page ?? session.frontTab, tab.url != nil, !tab.isLoading else { return }
        preview(tab, for: .print)
    }

    /// The whole page, on paper or as a picture, in a preview it can be printed or saved from.
    func preview(_ page: BrowserTab? = nil, for purpose: PagePreview.Purpose) {
        guard let tab = page ?? session.frontTab, tab.url != nil, !tab.isLoading else { return }
        let web = tab.webView
        show(PagePreview(title: tab.displayTitle, purpose: purpose,
                         capture: { [weak web] in
                             guard let web else { throw PageShot.Failure.unreadable }
                             return try await PageShot.whole(web, progress: $0)
                         },
                         layOut: { [weak web] in
                             guard let web else { throw PageShot.Failure.unreadable }
                             return try await PagePrinter.layOut(web, info: $0, backgrounds: $1)
                         }), of: tab)
    }

    /// Only what's on screen, or an area of it the person draws.
    func captureVisible(_ page: BrowserTab? = nil, area: CGRect? = nil) {
        guard let tab = page ?? session.frontTab, tab.url != nil else { return }
        let web = tab.webView
        show(PagePreview(title: tab.displayTitle, purpose: .capture, capture: { [weak web] _ in
            guard let web else { throw PageShot.Failure.unreadable }
            return try await PageShot.showing(web, area: area)
        }), of: tab)
    }
    func captureArea(_ page: BrowserTab? = nil) {
        guard !isExportingPage, let tab = page ?? session.frontTab, tab.url != nil, tab.webView.window?.attachedSheet == nil else { return }
        tab.stopHidingItems()
        PageAreaPicker.begin(on: tab.webView) { [weak self, weak tab] area in
            if let tab, let area { self?.captureVisible(tab, area: area) }
        }
    }

    private func show(_ preview: PagePreview, of tab: BrowserTab) {
        guard !isExportingPage, let window = tab.webView.window else { return }
        tab.stopHidingItems()
        // The profile stays while the page is being read.
        isExportingPage = PagePreviewPresenter.show(preview, source: tab.isPrivate ? nil : tab.url, on: window, appearance: appearance) { [weak self] in
            self?.isExportingPage = false
        }
    }

    /// Lets the person choose parts of the page to hide, or stops if they already are.
    func hidePartOfPage(_ page: BrowserTab? = nil) {
        guard let tab = page ?? session.frontTab else { return }
        if tab.itemPicker == nil { tab.startHidingItems() } else { tab.stopHidingItems() }
    }

    /// Translates the page, or brings back the original.
    func translatePage(_ page: BrowserTab? = nil) {
        guard let tab = page ?? session.frontTab else { return }
        if tab.translator == nil { tab.translatePage() } else { tab.showOriginalPage() }
    }

    /// Summarizes the page, or puts the summary away.
    func summarizePage(_ page: BrowserTab? = nil) {
        guard let tab = page ?? session.frontTab else { return }
        if tab.summary == nil { tab.summarizePage() } else { tab.closeSummary() }
    }

    func saveWebArchive(_ page: BrowserTab? = nil) {
        guard !isExportingPage, let tab = page ?? session.frontTab, tab.url != nil else { return }
        let revision = tab.documentRevision, title = tab.displayTitle, source = tab.isPrivate ? nil : tab.url
        isExportingPage = true
        Task { @MainActor in
            defer { isExportingPage = false }
            do {
                let data = try await withCheckedThrowingContinuation { continuation in tab.webView.createWebArchiveData { continuation.resume(with: $0) } }
                guard tab.documentRevision == revision else { browserError = BrowserActionError(title: "Couldn’t save page", message: "The page changed while it was being saved. Try again when it has finished loading."); return }
                let panel = NSSavePanel()
                panel.title = "Save web archive"
                panel.allowedContentTypes = [UTType(filenameExtension: "webarchive") ?? .data]
                panel.nameFieldStringValue = DownloadManager.safeFilename(title) + ".webarchive"
                guard await panel.begin() == .OK, let url = panel.url else { return }
                let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
                try data.write(to: url, options: .atomic)
                try DownloadManager.markDownloadedFile(url, source: source)
            } catch { browserError = BrowserActionError(title: "Couldn’t save page", message: error.localizedDescription) }
        }
    }
}
