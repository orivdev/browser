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
            let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 5_000_000 else { throw BookmarkTransferError.tooLarge }
                let parsed = try BookmarkTransfer.parse(Data(contentsOf: url))
                let alert = NSAlert(); alert.messageText = "Import \(parsed.bookmarks.count) bookmark links?"
                alert.informativeText = "Links will be added to Bookmarks. Existing links are skipped. Folders, passwords, history and website data are not imported. \(parsed.skipped) invalid or duplicate entries were skipped."
                alert.addButton(withTitle: "Import"); alert.addButton(withTitle: "Cancel")
                guard !parsed.bookmarks.isEmpty else { browserError = BrowserActionError(title: "Couldn’t import bookmarks", message: "The file had no HTTP or HTTPS bookmark links."); return }
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                let count = self.session.importBookmarks(parsed.bookmarks)
                browserNotice = "Imported \(count) new bookmark links. Existing bookmark links were retained."
            } catch { browserError = BrowserActionError(title: "Couldn’t import bookmarks", message: error.localizedDescription) }
        }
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
        PagePrinter.print(tab.webView, title: tab.displayTitle)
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

    enum PageExport {
        case pdf, webArchive, picture
        var title: String { switch self { case .pdf: "Export page as PDF"; case .webArchive: "Save web archive"; case .picture: "Save page as picture" } }
        var type: UTType { switch self { case .pdf: .pdf; case .webArchive: UTType(filenameExtension: "webarchive") ?? .data; case .picture: .png } }
        var fileExtension: String { switch self { case .pdf: "pdf"; case .webArchive: "webarchive"; case .picture: "png" } }
    }

    func exportPage(_ page: BrowserTab? = nil, as format: PageExport) {
        guard !isExportingPage, let tab = page ?? session.frontTab, tab.url != nil else { return }
        let revision = tab.documentRevision, title = tab.displayTitle
        isExportingPage = true
        Task { @MainActor in
            defer { isExportingPage = false }
            do {
                let data: Data
                var message: String?
                switch format {
                case .pdf: data = try await tab.webView.pdf(configuration: WKPDFConfiguration())
                case .webArchive: data = try await withCheckedThrowingContinuation { continuation in tab.webView.createWebArchiveData { continuation.resume(with: $0) } }
                case .picture:
                    let picture = try await PagePicture.of(tab.webView)
                    data = picture.png
                    if picture.isCutShort { message = "This page is too long for one picture, so it holds the top part. Export as PDF keeps the whole page." }
                }
                guard tab.documentRevision == revision else { browserError = BrowserActionError(title: "Couldn’t save page", message: "The page changed while it was being saved. Try again when it has finished loading."); return }
                let panel = NSSavePanel()
                panel.title = format.title
                if let message { panel.message = message }
                panel.allowedContentTypes = [format.type]
                panel.nameFieldStringValue = DownloadManager.safeFilename(title) + "." + format.fileExtension
                guard await panel.begin() == .OK, let url = panel.url else { return }
                let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
                try data.write(to: url, options: .atomic)
                try DownloadManager.markDownloadedFile(url, source: tab.isPrivate ? nil : tab.url)
            } catch { browserError = BrowserActionError(title: "Couldn’t save page", message: error.localizedDescription) }
        }
    }
}
