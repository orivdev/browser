import CoreImage
import os
import OrivVault
import Vision
import WebKit

/// Reads a verification code setup QR code from the page open in Oriv, so the person can set up
/// codes without copying the key. The page's picture stays in memory, is only read for QR
/// codes, and only an `otpauth://totp` link that the vault accepts comes back.
@MainActor enum PasswordsCodeScan {
    enum Outcome: Equatable {
        /// The canonical setup link, ready for the draft, and the site that showed it.
        case found(link: String, site: String)
        /// No regular tab has a page open.
        case noPage
        /// The page has no setup QR code in view.
        case notFound(site: String)
    }

    /// The selected tab's web view in the front browser window; set by the app.
    static var currentPage: () -> WKWebView? = { nil }

    /// `page` when it has to be a certain one.
    static func fromCurrentPage(_ page: (() -> WKWebView?)? = nil) async -> Outcome {
        guard let (texts, site, _) = await textsOnCurrentPage(page) else { return .noPage }
        return texts.lazy.compactMap(link).first.map { .found(link: $0, site: site) } ?? .notFound(site: site)
    }

    /// The text of the QR codes in view on the open page, and the site showing them. Nil when no
    /// tab has a web page open, or the page went or moved on while its picture was read: the next one can
    /// show another account's code.
    static func textsOnCurrentPage(_ page: (() -> WKWebView?)? = nil) async -> (texts: [String], site: String, url: URL)? {
        let page = page ?? { [webView = currentPage()] in webView }
        guard let webView = page(), let url = webView.url, url.scheme == "https" || url.scheme == "http" else { return nil }
        let site = url.host(percentEncoded: false).map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? url.absoluteString
        let picture = (try? await webView.takeSnapshot(configuration: nil)).flatMap(cgImage)
        guard page() === webView, webView.url == url else { return nil }
        guard let picture else { return ([], site, url) }
        return (await Task.detached(priority: .userInitiated) { texts(in: picture) }.value, site, url)
    }

    nonisolated private static func link(_ text: String) -> String? {
        text.lowercased().hasPrefix("otpauth://") ? OneTimeCodeSetup(text)?.link : nil
    }

    /// Every verification code setup link among the QR codes in a picture, in canonical form.
    nonisolated static func links(in image: CGImage) -> [String] {
        texts(in: image).compactMap(link)
    }

    /// The text of every QR code in a picture. Core Image reads it again when Vision finds nothing
    /// or can't run, as in the iPhone simulator.
    nonisolated static func texts(in image: CGImage) -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch {
            Logger(subsystem: "Oriv", category: "PasswordsCodeScan").error("Vision couldn’t read a picture: \(String(describing: error), privacy: .public)")
        }
        let texts = (request.results ?? []).compactMap(\.payloadStringValue)
        return texts.isEmpty ? coreImageTexts(in: image) : texts
    }

    nonisolated static func coreImageTexts(in image: CGImage) -> [String] {
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        return (detector?.features(in: CIImage(cgImage: image)) ?? []).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    }

    #if os(macOS)
    private static func cgImage(_ image: NSImage) -> CGImage? {
        image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
    #else
    private static func cgImage(_ image: UIImage) -> CGImage? { image.cgImage }
    #endif
}

extension PasswordsCodeText {
    static let scanCurrentPage = "Scan QR Code on Current Page"
    static let scanCamera = "Scan with Camera"
    static let scanPicture = "Choose Picture…"
    static func scannedElsewhere(_ action: String) -> String { "Set up from the QR code. Choose \(action) to start using the codes." }
    /// An export can hold many accounts, and a login has room for one.
    static let manyCodes = "This QR code moves several accounts at once. Use Add Codes in the Codes list instead."
    static func scanned(_ site: String, action: String) -> String { "Set up from the QR code on \(site). Choose \(action) to start using the codes." }
    static let noPage = "Open the website’s two-factor setup page in Oriv first, with its QR code showing."
    static func notFound(_ site: String) -> String { "No setup QR code is showing on \(site). Scroll it into view, or paste the setup key." }
}

/// What the last QR code scan found, shown under the setup key field.
struct PasswordsScanNote: Equatable {
    let text: String
    let isProblem: Bool

    init(text: String, isProblem: Bool) { self.text = text; self.isProblem = isProblem }

    /// What a QR code from the camera or a picture means for one login's draft, and the setup
    /// link when it fits.
    @MainActor static func reading(_ collector: PasswordsCodeCollector, action: String) -> (note: PasswordsScanNote, link: String?) {
        let setups = collector.collection.setups
        if setups.count == 1, collector.collection.isComplete, let setup = setups.first {
            return (PasswordsScanNote(text: PasswordsCodeText.scannedElsewhere(action), isProblem: false), setup.link)
        }
        if setups.count > 1 || collector.collection.partsTotal > 1 {
            return (PasswordsScanNote(text: PasswordsCodeText.manyCodes, isProblem: true), nil)
        }
        return (PasswordsScanNote(text: collector.note?.text ?? PasswordsCodeSetupText.unrecognized, isProblem: true), nil)
    }

    init(_ outcome: PasswordsCodeScan.Outcome, action: String) {
        switch outcome {
        case .found(_, let site): text = PasswordsCodeText.scanned(site, action: action); isProblem = false
        case .noPage: text = PasswordsCodeText.noPage; isProblem = true
        case .notFound(let site): text = PasswordsCodeText.notFound(site); isProblem = true
        }
    }
}
