import AppKit
import BrowserEngine
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// The preview on its window, and what the person can do with it.
@MainActor @Observable final class PagePreviewPresenter: NSObject {
    @ObservationIgnored private static var open: [ObjectIdentifier: PagePreviewPresenter] = [:]
    static func isOpen(on window: NSWindow) -> Bool { open[ObjectIdentifier(window)] != nil }
    static func presenter(on window: NSWindow) -> PagePreviewPresenter? { open[ObjectIdentifier(window)] }

    let preview: PagePreview
    /// Where a saved file came from, for Finder. Nil for a private tab.
    private let source: URL?
    private let window: NSWindow
    private let closed: () -> Void
    private(set) var sheet: NSWindow?
    /// A long picture takes a moment to draw.
    private(set) var isDrawing = false
    @ObservationIgnored private var drawing: Task<PageShot.Picture, any Error>?

    /// Returns false when the window already has a sheet.
    @discardableResult static func show(_ preview: PagePreview, source: URL?, on window: NSWindow, appearance: BrowserAppearance, closed: @escaping () -> Void = {}) -> Bool {
        guard window.attachedSheet == nil, !isOpen(on: window) else { return false }
        let presenter = PagePreviewPresenter(preview: preview, source: source, window: window, closed: closed)
        open[ObjectIdentifier(window)] = presenter
        presenter.begin(appearance)
        return true
    }

    private init(preview: PagePreview, source: URL?, window: NSWindow, closed: @escaping () -> Void) {
        self.preview = preview; self.source = source; self.window = window; self.closed = closed
    }

    private func begin(_ appearance: BrowserAppearance) {
        let host = NSHostingController(rootView: PagePreviewSheet(preview: preview, presenter: self).browserAppearance(appearance))
        let sheet = BackgroundUIMode.Window(contentRect: NSRect(origin: .zero, size: host.view.fittingSize), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        sheet.appearance = window.appearance
        sheet.contentViewController = host
        self.sheet = sheet
        NotificationCenter.default.addObserver(self, selector: #selector(parentClosed), name: NSWindow.willCloseNotification, object: window)
        window.beginSheet(sheet) { [self] _ in
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
            drawing?.cancel()
            preview.stop()
            Self.open[ObjectIdentifier(window)] = nil
            self.sheet = nil
            closed()
        }
        preview.render()
    }

    @objc private nonisolated func parentClosed(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.close() }
    }

    func close() {
        guard let sheet else { return }
        drawing?.cancel()
        window.endSheet(sheet)
    }

    func printPages() {
        guard let sheet, sheet.attachedSheet == nil, let operation = preview.printOperation() else { return }
        operation.runModal(for: sheet, delegate: self, didRun: #selector(printed(_:success:contextInfo:)), contextInfo: nil)
    }
    /// AppKit calls this from the thread that did the printing, not the main one.
    @objc private nonisolated func printed(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        // Cancelling the print panel goes back to the preview.
        if success { DispatchQueue.main.async { MainActor.assumeIsolated { self.close() } } }
    }

    func savePDF() { if let data = preview.data { save(data, as: .pdf, "pdf", "Save as PDF") } }
    func savePicture() {
        guard let shot = preview.shot else { return }
        Task {
            guard let picture = await picture(shot) else { return }
            save(picture.png, as: .png, "png", "Save as Picture",
                 message: picture.isCutShort ? Self.cutShort(shot) : nil)
        }
    }
    /// Only the picture is too short when the page itself was read to its end.
    private static func cutShort(_ shot: PageShot) -> String {
        shot.isTooWide ? "This page is very wide, so the picture holds its left part."
            : shot.isCutShort ? "This page is very long, so the picture holds only its top part."
            : "This page is too long for one picture, so it holds the top part. Save as PDF keeps the whole page."
    }
    func copyPicture(to pasteboard: NSPasteboard = .general) {
        guard let shot = preview.shot else { return }
        Task {
            guard let picture = await picture(shot) else { return }
            pasteboard.clearContents()
            pasteboard.setData(picture.png, forType: .png)
            guard picture.isCutShort, let sheet else { return close() }
            // The preview stays, so the whole page can still be saved.
            let alert = NSAlert()
            alert.messageText = "Only part of this page was copied"
            alert.informativeText = Self.cutShort(shot)
            await alert.beginSheetModal(for: sheet)
        }
    }
    private func picture(_ shot: PageShot) async -> PageShot.Picture? {
        guard !isDrawing, sheet?.sheetParent === window else { return nil }
        let job = Task.detached(priority: .userInitiated) { try shot.picture() }
        drawing = job
        isDrawing = true; defer { isDrawing = false; drawing = nil }
        do {
            let picture = try await job.value
            return job.isCancelled ? nil : picture
        } catch {
            if !job.isCancelled { report(error) }
            return nil
        }
    }

    private func save(_ data: Data, as type: UTType, _ ending: String, _ title: String, message: String? = nil) {
        guard let sheet, sheet.attachedSheet == nil else { return }
        let panel = NSSavePanel()
        panel.title = title
        if let message { panel.message = message }
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = DownloadManager.safeFilename(preview.title) + "." + ending
        panel.beginSheetModal(for: sheet) { [self] response in
            guard response == .OK, let url = panel.url else { return }
            let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                try data.write(to: url, options: .atomic)
                try DownloadManager.markDownloadedFile(url, source: source)
                close()
            } catch { report(error) }
        }
    }
    private func report(_ error: any Error) {
        guard let sheet else { return }
        let alert = NSAlert()
        alert.messageText = OrivStrings.couldNot("save the file")
        alert.informativeText = error.localizedDescription
        alert.beginSheetModal(for: sheet)
    }
}

struct PagePreviewSheet: View {
    @Environment(\.browserTheme) private var theme
    @Bindable var preview: PagePreview
    let presenter: PagePreviewPresenter

    var body: some View {
        // oriv:raw-metric Tall enough to see a whole sheet of paper, and it fits the smallest Oriv window.
        OrivSheet(title: preview.purpose == .print ? "Print" : preview.purpose == .savePDF ? "Save as PDF" : "Capture", size: .large, height: 560,
                  busy: presenter.isDrawing) {
            HStack(alignment: .top, spacing: OrivSpacing.large) {
                pages
                // oriv:raw-metric The width of "Portrait" and "Landscape" side by side, with room to spare.
                options.frame(width: 220)
            }
        } actions: { actions }
        .onChange(of: preview.failure) { _, failure in
            if let failure { AccessibilityNotification.Announcement(failure).post() }
        }
        .onChange(of: count) { _, count in
            if let count { AccessibilityNotification.Announcement(count).post() }
        }
    }

    private var pages: some View {
        ZStack {
            theme.fill
            if let document = preview.document {
                PagePreviewPages(document: document).opacity(preview.isReady ? 1 : 0.4)
                    .allowsHitTesting(preview.isReady)
                    .accessibilityHidden(!preview.isReady)
                    .accessibilityLabel("Preview")
            }
            if let failure = preview.failure {
                VStack(spacing: OrivSpacing.medium) {
                    OrivErrorLabel(failure)
                    Button(OrivStrings.tryAgain) { preview.render() }.orivButton(.secondary)
                }.padding(OrivSpacing.large)
            } else if let progress = preview.progress {
                let capturing = preview.look == .screen && preview.shot == nil
                VStack(spacing: OrivSpacing.small) {
                    // oriv:raw-metric A short bar inside the preview.
                    if capturing, progress > 0 { ProgressView(value: progress).frame(width: 160) } else { ProgressView().controlSize(.small) }
                    Text(!capturing ? "Laying out the page…" : preview.looks.count > 1 ? "Getting the whole page…" : "Capturing…")
                        .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                }
                .padding(OrivSpacing.medium)
                .modifier(OrivMaterial.overlay(radius: OrivRadius.panel))
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(.rect(cornerRadius: OrivRadius.panel))
        .orivOutline()
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.large) {
            if preview.looks.count > 1 {
                VStack(alignment: .leading, spacing: OrivSpacing.small) {
                    label("Look")
                    Picker("Look", selection: $preview.look) {
                        ForEach(preview.looks, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.radioGroup).labelsHidden()
                    .accessibilityLabel("Look").accessibilityIdentifier("previewLook")
                    Text(preview.look.detail).font(OrivType.caption).foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
            }
            VStack(alignment: .leading, spacing: OrivSpacing.small) {
                label("Paper")
                Picker("Paper", selection: $preview.paper) {
                    ForEach(papers, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .accessibilityLabel("Paper").accessibilityIdentifier("previewPaper")
                if preview.paper != .long {
                    Picker("Orientation", selection: $preview.isLandscape) {
                        Text("Portrait").tag(false)
                        Text("Landscape").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .accessibilityLabel("Orientation")
                    Toggle("Margins", isOn: $preview.hasMargins)
                }
                if preview.look == .paper { Toggle("Backgrounds", isOn: $preview.hasBackgrounds).help("Print colors and pictures behind the text") }
            }
            Spacer(minLength: 0)
            if preview.shot?.isCutShort == true, preview.look == .screen {
                Text("This page is very \(preview.shot?.isTooWide == true ? "wide, so only its left part" : "long, so only its top part") is here. Choose For paper to get all of it.")
                    .font(OrivType.caption).foregroundStyle(theme.warning).fixedSize(horizontal: false, vertical: true)
            }
            if let count {
                Text(count).font(OrivType.caption).foregroundStyle(theme.textSecondary).accessibilityIdentifier("previewCount")
            }
        }
        .font(OrivType.body)
        .frame(maxHeight: .infinity, alignment: .top)
    }
    private func label(_ text: String) -> some View {
        Text(text).font(OrivType.sectionLabel).foregroundStyle(theme.textSecondary).accessibilityHidden(true)
    }
    private var count: String? {
        guard preview.isReady, let count = preview.document?.pageCount, preview.paper != .long || count > 1 else { return nil }
        return OrivStrings.count(count, "page", "pages")
    }
    /// A site lays out for paper only on paper.
    private var papers: [PagePreview.Paper] { PagePreview.Paper.allCases.filter { $0 != .long || preview.look == .screen } }

    // MARK: Actions

    /// Return does what the person came for. A site's print layout isn't a picture, so then it saves a PDF.
    private var purpose: PagePreview.Purpose { preview.purpose == .capture && preview.look == .paper ? .savePDF : preview.purpose }
    private var isIdle: Bool { preview.isReady && !presenter.isDrawing }

    @ViewBuilder private var actions: some View {
        Menu("More") {
            if purpose == .capture {
                Button("Save as PDF…") { presenter.savePDF() }
                Button("Print…") { presenter.printPages() }
            } else {
                Button("Save as Picture…") { presenter.savePicture() }.disabled(!preview.hasPicture)
                Button("Copy Picture") { presenter.copyPicture() }.disabled(!preview.hasPicture)
            }
        }
        .fixedSize().disabled(!isIdle).accessibilityIdentifier("previewMore")
        // It takes the free room, so it stays at the leading edge, apart from the buttons that finish.
        .frame(maxWidth: .infinity, alignment: .leading).layoutPriority(1)
        OrivSheetCancel { presenter.close() }
        switch purpose {
        case .print:
            savePDF.orivButton(.secondary)
            print.orivButton(.primary).keyboardShortcut(.defaultAction)
        case .savePDF:
            print.orivButton(.secondary)
            savePDF.orivButton(.primary).keyboardShortcut(.defaultAction)
        case .capture:
            Button("Copy") { presenter.copyPicture() }.orivButton(.secondary).disabled(!isIdle)
                .help("Copy Picture").accessibilityIdentifier("previewCopy")
            Button("Save as Picture…") { presenter.savePicture() }.orivButton(.primary).keyboardShortcut(.defaultAction).disabled(!isIdle)
                .accessibilityIdentifier("previewSavePicture")
        }
    }
    private var savePDF: some View { Button("Save as PDF…") { presenter.savePDF() }.disabled(!isIdle).accessibilityIdentifier("previewSavePDF") }
    private var print: some View { Button("Print…") { presenter.printPages() }.disabled(!isIdle).accessibilityIdentifier("previewPrint") }
}

private struct PagePreviewPages: NSViewRepresentable {
    @Environment(\.browserTheme) private var theme
    let document: PDFDocument
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        let gap = OrivSpacing.large
        view.pageBreakMargins = NSEdgeInsets(top: gap, left: gap, bottom: gap, right: gap)
        view.autoScales = true
        view.document = document
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        view.backgroundColor = NSColor(theme.fill)
        guard view.document !== document else { return }
        view.document = document
        view.autoScales = true
        view.goToFirstPage(nil)
    }
}
