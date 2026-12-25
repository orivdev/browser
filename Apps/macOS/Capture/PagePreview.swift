import AppKit
import BrowserEngine
import PDFKit
import SwiftUI
import WebKit

/// What Print and Capture show before anything is printed or saved. The sheets shown are the ones that come out.
@MainActor @Observable final class PagePreview {
    enum Purpose { case print, savePDF, capture }
    enum Look: String, CaseIterable {
        case screen, paper
        var title: String { self == .screen ? "As on screen" : "For paper" }
        var detail: String { self == .screen ? "Looks the way it does in Oriv." : "The site’s own print layout, best for long text." }
    }
    enum Paper: String, CaseIterable {
        case a4, letter, legal, a3, long
        var title: String {
            switch self { case .a4: "A4"; case .letter: "US Letter"; case .legal: "US Legal"; case .a3: "A3"; case .long: "One long page" }
        }
        var size: CGSize? {
            switch self {
            case .a4: CGSize(width: 595, height: 842)
            case .letter: CGSize(width: 612, height: 792)
            case .legal: CGSize(width: 612, height: 1008)
            case .a3: CGSize(width: 842, height: 1191)
            case .long: nil
            }
        }
    }

    static var defaults = UserDefaults.standard
    private static let lookKey = "OrivPrintLook", paperKey = "OrivPrintPaper", backgroundsKey = "OrivPrintBackgrounds"
    /// Colors and pictures behind the text, in a site's print layout.
    static var printsBackgrounds: Bool { defaults.object(forKey: backgroundsKey) as? Bool ?? true }
    /// About a centimeter, which every common printer can reach.
    static let margin: CGFloat = 28

    let purpose: Purpose
    let title: String
    /// Only a whole page has a print layout; an area or a screen is a picture.
    let looks: [Look]
    var look: Look {
        didSet {
            guard look != oldValue else { return }
            if purpose == .print { Self.defaults.set(look.rawValue, forKey: Self.lookKey) }
            // Choosing the paper lays the page out.
            if look == .paper, paper == .long { paper = Self.usualPaper } else { render() }
        }
    }
    var paper: Paper {
        didSet {
            guard paper != oldValue else { return }
            if purpose == .print, paper != .long { Self.defaults.set(paper.rawValue, forKey: Self.paperKey) }
            render()
        }
    }
    var isLandscape = false { didSet { if isLandscape != oldValue { render() } } }
    var hasMargins = true { didSet { if hasMargins != oldValue { render() } } }
    var hasBackgrounds = PagePreview.printsBackgrounds { didSet { if hasBackgrounds != oldValue { Self.defaults.set(hasBackgrounds, forKey: Self.backgroundsKey); render() } } }

    private(set) var document: PDFDocument?
    private(set) var data: Data?
    /// How much of the page is captured, or nil when there's nothing to wait for.
    private(set) var progress: Double?
    private(set) var failure: String?
    private(set) var shot: PageShot?
    var isReady: Bool { document != nil && progress == nil }
    /// The site's print layout is text, not a picture.
    var hasPicture: Bool { look == .screen && shot != nil }

    typealias Capture = @MainActor (_ progress: (Double) -> Void) async throws -> PageShot
    typealias Layout = @MainActor (_ info: NSPrintInfo, _ backgrounds: Bool) async throws -> Data
    private let layOut: Layout?
    private let capture: Capture
    private var capturing: Task<PageShot, any Error>?
    private var rendering: Task<Void, Never>?

    init(title: String, purpose: Purpose, capture: @escaping Capture, layOut: Layout? = nil) {
        self.title = title; self.purpose = purpose; self.capture = capture; self.layOut = layOut
        looks = layOut == nil ? [.screen] : Look.allCases
        look = purpose == .print && layOut != nil ? Self.defaults.string(forKey: Self.lookKey).flatMap(Look.init) ?? .screen : .screen
        paper = purpose == .capture ? .long : Self.usualPaper
    }

    /// The one chosen last, or the Mac's own paper size if it's one of these.
    private static var usualPaper: Paper {
        if let last = defaults.string(forKey: paperKey).flatMap(Paper.init), last != .long { return last }
        let size = NSPrintInfo.shared.paperSize
        return Paper.allCases.first { $0.size.map { abs($0.width - size.width) < 3 && abs($0.height - size.height) < 3 } == true } ?? .a4
    }
    private var sheet: CGSize? { paper.size.map { isLandscape ? CGSize(width: $0.height, height: $0.width) : $0 } }

    func render() {
        let before = rendering
        before?.cancel()
        failure = nil
        progress = progress ?? 0
        rendering = Task { [weak self] in
            // Two layouts can't share the page, so the last one puts it back first.
            await before?.value
            guard let self, !Task.isCancelled else { return }
            do {
                let data = try await make()
                try Task.checkCancellation()
                guard let document = PDFDocument(data: data), document.pageCount > 0 else { throw PageShot.Failure.unreadable }
                self.data = data; self.document = document; progress = nil
            } catch where !Task.isCancelled {
                document = nil; data = nil; progress = nil
                failure = error is CancellationError ? PageShot.Failure.unreadable.localizedDescription : error.localizedDescription
            } catch {}
        }
    }

    private func make() async throws -> Data {
        if look == .paper, let layOut {
            // A capture that's under way finishes first; it's needed again if the person goes back to it.
            _ = try? await capturing?.value
            try Task.checkCancellation()
            let info = NSPrintInfo()
            info.paperSize = sheet ?? CGSize(width: 595, height: 842)
            info.orientation = isLandscape && sheet != nil ? .landscape : .portrait
            let margin = hasMargins ? Self.margin : 0
            info.leftMargin = margin; info.rightMargin = margin; info.topMargin = margin; info.bottomMargin = margin
            return try await layOut(info, hasBackgrounds)
        }
        let shot = try await captured()
        try Task.checkCancellation()
        let sheet = sheet, margin = hasMargins ? Self.margin : 0, title = title
        let job = Task.detached(priority: .userInitiated) { try shot.pdf(paper: sheet, margin: margin, title: title) }
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }

    /// The page is captured once, however many papers it's then tried on.
    private func captured() async throws -> PageShot {
        if let shot { return shot }
        let task = capturing ?? Task { [weak self, capture] in try await capture { self?.progress = $0 } }
        capturing = task
        do {
            let shot = try await task.value
            self.shot = shot
            return shot
        } catch { capturing = nil; throw error }
    }

    /// Stops whatever is under way. The page is put back as it was.
    func stop() { rendering?.cancel(); capturing?.cancel() }

    /// Prints exactly the sheets in the preview.
    func printOperation(_ info: NSPrintInfo = .shared) -> NSPrintOperation? {
        guard let document, let first = document.page(at: 0) else { return nil }
        let info = info.copy() as! NSPrintInfo
        // The margins are already on the sheets.
        info.leftMargin = 0; info.rightMargin = 0; info.topMargin = 0; info.bottomMargin = 0
        if let sheet {
            info.paperSize = sheet
            let size = first.bounds(for: .mediaBox).size
            info.orientation = size.width > size.height ? .landscape : .portrait
        }
        let operation = document.printOperation(for: info, scalingMode: .pageScaleDownToFit, autoRotate: true)
        operation?.jobTitle = title
        return operation
    }
}
