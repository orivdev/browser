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

    static func fromCurrentPage() async -> Outcome {
        guard let webView = currentPage(), let url = webView.url, url.scheme == "https" || url.scheme == "http" else { return .noPage }
        let site = url.host(percentEncoded: false).map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? url.absoluteString
        guard let image = try? await webView.takeSnapshot(configuration: nil), let picture = cgImage(image) else { return .notFound(site: site) }
        let found = await Task.detached(priority: .userInitiated) { links(in: picture) }.value
        return found.first.map { .found(link: $0, site: site) } ?? .notFound(site: site)
    }

    /// Every verification code setup link among the QR codes in a picture, in canonical form.
    nonisolated static func links(in image: CGImage) -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { result in
            guard let text = result.payloadStringValue, text.lowercased().hasPrefix("otpauth://") else { return nil }
            return OneTimeCodeSetup(text)?.link
        }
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
    static func scanned(_ site: String, action: String) -> String { "Set up from the QR code on \(site). Choose \(action) to start using the codes." }
    static let noPage = "Open the website’s two-factor setup page in Oriv first, with its QR code showing."
    static func notFound(_ site: String) -> String { "No setup QR code is showing on \(site). Scroll it into view, or paste the setup key." }
}

/// What the last QR code scan found, shown under the setup key field.
struct PasswordsScanNote: Equatable {
    let text: String
    let isProblem: Bool

    init(_ outcome: PasswordsCodeScan.Outcome, action: String) {
        switch outcome {
        case .found(_, let site): text = PasswordsCodeText.scanned(site, action: action); isProblem = false
        case .noPage: text = PasswordsCodeText.noPage; isProblem = true
        case .notFound(let site): text = PasswordsCodeText.notFound(site); isProblem = true
        }
    }
}
