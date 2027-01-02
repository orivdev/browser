import BrowserCore
import CoreGraphics
import ImageIO
import Observation
import OrivVault
import SwiftUI
import WebKit

/// Verification codes on their way into Oriv Passwords from a QR code, a picture, a setup link or
/// another authenticator app. Nothing is saved until the person reviews where each code goes.
/// The secrets live only here and go away when the screen closes.
@MainActor @Observable final class PasswordsCodeCollector {
    private(set) var collection = OneTimeCodeCollection()
    /// What the last QR code or picture held, for the person.
    private(set) var note: Note?
    /// Where each code goes, once the person moved on to the review.
    var arrivals: [VaultCodeArrival]?
    /// Pictures of QR codes hold the secrets, so the person is reminded to delete them.
    private(set) var usedPictures = false
    /// The website whose setup link or page showed the code.
    private(set) var page: URL?

    struct Note: Equatable {
        let text: String
        let isProblem: Bool
    }

    init(page: URL? = nil) { self.page = page }

    /// Reads one QR code's text. The camera reports the same QR code many times a second, so a
    /// repeat keeps the last message.
    @discardableResult
    func read(_ text: String) -> OneTimeCodeCollection.Outcome {
        let outcome = collection.add(text)
        switch outcome {
        case .added: note = Note(text: PasswordsCodeSetupText.progress(collection), isProblem: false)
        case .repeated: break
        case .unsupported: note = Note(text: PasswordsCodeSetupText.unsupported, isProblem: true)
        case .unrecognized: note = Note(text: PasswordsCodeSetupText.unrecognized, isProblem: true)
        }
        return outcome
    }

    /// Reads every setup QR code in the pictures the person chose.
    func read(pictures: [Data]) async {
        let texts = await Task.detached(priority: .userInitiated) {
            pictures.map { data in PasswordsCodeSetupPicture.image(data).map(PasswordsCodeScan.texts) ?? [] }
        }.value
        usedPictures = usedPictures || texts.contains { $0.contains(where: OneTimeCodeCollection.recognizes) }
        let empty = texts.count { !$0.contains(where: OneTimeCodeCollection.recognizes) }
        var outcomes: [OneTimeCodeCollection.Outcome] = []
        for text in texts.joined() where OneTimeCodeCollection.recognizes(text) { outcomes.append(read(text)) }
        if empty > 0 {
            note = Note(text: PasswordsCodeSetupText.noCode(in: empty, of: pictures.count), isProblem: true)
        } else if !outcomes.isEmpty, outcomes.allSatisfy({ $0 == .repeated }) {
            note = Note(text: PasswordsCodeSetupText.repeated, isProblem: false)
        }
    }

    /// Reads the QR codes in view on the page that was open in Oriv when the person asked.
    func read(page webView: WKWebView?) async {
        guard let (texts, site, url) = await PasswordsCodeScan.textsOnCurrentPage({ webView }) else {
            note = Note(text: PasswordsCodeText.noPage, isProblem: true)
            return
        }
        let codes = texts.filter(OneTimeCodeCollection.recognizes)
        guard !codes.isEmpty else {
            note = Note(text: PasswordsCodeSetupText.notOnPage(site), isProblem: true)
            return
        }
        readPageCodes(codes, url: url)
    }

    func readPageCodes(_ codes: [String], url: URL) {
        let empty = collection.isEmpty
        let outcomes = codes.map { read($0) }
        if outcomes.contains(.added) {
            // A page can only speak for codes from that page.
            if empty { page = url } else if page != url { page = nil }
        }
        if outcomes.allSatisfy({ $0 == .repeated }) {
            note = Note(text: PasswordsCodeSetupText.repeated, isProblem: false)
        }
    }

    /// Ready to review without asking for more: every part of an export is in.
    var isComplete: Bool { collection.isComplete && !collection.setups.isEmpty }

    /// Works out where the codes go. Needs the vault open.
    func review(with passwords: OrivPasswords) {
        arrivals = passwords.codeArrivals(for: collection.setups, page: page)
    }

    /// How many codes saving would add or change.
    var savingCount: Int { arrivals?.count { $0.destination != .skip } ?? 0 }
}

/// A setup link another app or a web page handed to Oriv, waiting for the person.
@MainActor @Observable final class PasswordsCodeSetup {
    static let shared = PasswordsCodeSetup()

    private(set) var pending: PasswordsCodeCollector?
    /// Set by the Mac app: opens the Passwords window. iPhone shows a sheet instead.
    @ObservationIgnored var present: () -> Void = {}

    /// Takes an `otpauth://` or Google Authenticator export link. False for any other link, which
    /// then goes its usual way.
    func receive(_ url: URL, page: URL? = nil) -> Bool {
        guard OneTimeCodeCollection.recognizes(url.absoluteString) else { return false }
        let collector = PasswordsCodeCollector(page: page)
        collector.read(url.absoluteString)
        pending = collector
        present()
        return true
    }

    func take() -> PasswordsCodeCollector? {
        defer { pending = nil }
        return pending
    }
}

/// Decodes a chosen picture. Phone screenshots and photos are read at full size, up to a limit
/// that keeps a huge picture from filling memory.
enum PasswordsCodeSetupPicture {
    static func image(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
        ] as CFDictionary)
    }
}

enum PasswordsCodeSetupText {
    static let title = "Add verification codes"
    static let unsupported = "Oriv can’t make this kind of code. Keep using your current app for it."
    static let unrecognized = "This QR code isn’t for verification codes."
    static let repeated = "You’ve already added this QR code."
    static let saveFailed = "Oriv couldn’t save these codes. Nothing was removed from your other app."
    static let cameraOff = "Oriv can’t use the camera. Allow it in Settings, or choose a picture of the QR code."

    static func noCode(in count: Int, of total: Int) -> String {
        if total == 1 { return "There’s no setup QR code in this picture." }
        return count == total ? "None of these pictures has a setup QR code."
            : "\(count) of \(total) pictures had no setup QR code."
    }

    static func notOnPage(_ site: String) -> String { "No setup QR code is showing on \(site). Scroll it into view, or choose a picture of it." }

    static func progress(_ collection: OneTimeCodeCollection) -> String {
        let codes = PasswordsCodeText.count(collection.setups.count)
        guard collection.partsTotal > 1, !collection.isComplete else { return "Found \(codes)." }
        let left = collection.partsTotal - collection.partsRead
        return "Read \(collection.partsRead) of \(collection.partsTotal) QR codes, \(codes) so far. Show the next one\(left > 1 ? "" : " to finish")."
    }

    static func skipped(_ count: Int) -> String {
        count == 1 ? "1 code isn’t supported, because it counts up instead of using the time or has an unusual format. Keep using your current app for it."
            : "\(count) codes aren’t supported, because they count up instead of using the time or have an unusual format. Keep using your current app for them."
    }

    static func save(_ count: Int) -> String { count == 1 ? "Add Code" : "Add \(count) Codes" }

    static func done(_ result: VaultCodeSaveResult) -> String {
        "Added \(PasswordsCodeText.count(result.logins.count)) to Oriv Passwords."
    }
    static let enterOnWebsite = "Enter this code on the website to finish setting it up."

    static let keepOther = "Sign in once with a code from Oriv before you remove the old app."
    static let deletePictures = "Delete the pictures you took of the QR codes. Anyone who has one can make your codes."

    static func destination(_ arrival: VaultCodeArrival, entry: VaultEntry?) -> String {
        switch arrival.destination {
        case .newLogin: return "New login"
        case .skip: return arrival.isAlreadySaved ? "Already saved" : "Don’t add"
        case .login:
            guard let entry else { return "New login" }
            return entry.username.isEmpty ? entry.displayTitle : "\(entry.displayTitle) (\(entry.username))"
        }
    }

    static let replaces = "Replaces the code this login has now."

    // MARK: Other apps

    static let googleTitle = "Google Authenticator"
    static let googleSteps = [
        "In Google Authenticator, open the menu and choose Transfer accounts, then Export accounts.",
        "Pick the accounts to move and continue. It shows one QR code for every ten accounts.",
    ]
    #if os(iOS)
    static let googleScan = "Scan each QR code with the camera. If Google Authenticator is on this iPhone, take a screenshot of each one and choose the pictures here."
    #else
    static let googleScan = "Take a screenshot of each QR code, send the pictures to this Mac, and choose them here. You can also scan with Oriv on your iPhone; the codes sync."
    #endif

    static let microsoftTitle = "Microsoft Authenticator"
    static let microsoftWhy = "Microsoft Authenticator has no way to export its codes, so each account needs a new code from its website. The old code keeps working until the website switches."
    static let microsoftSteps = [
        "Pick an account below and open its website.",
        "In the website’s security settings, set up an authenticator app again. It shows a QR code.",
        "Edit the login in Oriv and choose Scan QR Code, then enter Oriv’s code on the website.",
    ]
    static let microsoftPasswords = "Passwords you kept in Microsoft Authenticator are now in Microsoft Edge. Export them there as a CSV file and import it."
    static let microsoftWork = "Some work and school accounts only accept Microsoft Authenticator. Keep it for those."
}

/// What the question before opening another app shows.
enum ExternalAppText {
    static func detail(_ url: URL) -> String {
        // The link holds the secret behind the codes.
        OneTimeCodeCollection.recognizes(url.absoluteString)
            ? "This website wants to set up verification codes in your authenticator app." : url.absoluteString
    }

    static let title = "Open in another app?"
    #if os(macOS)
    static let nothingOpensIt = "No app on this Mac can open this link"
    #else
    static let nothingOpensIt = "No app on this iPhone can open this link"
    #endif

    /// What a page's link to another app asks: who wants it, and which app opens when that's known. The address is
    /// shown only where it is a person's, because an app's own links can hold a sign-in.
    static func question(_ url: URL, from page: URL?, app: String?, isPrivate: Bool) -> String {
        if ExternalAppLink.setsUpCodes(url) { return detail(url) }
        let site = page.flatMap(URLDisplay.linkText).map { $0.prefix + $0.host } ?? "This page"
        let scheme = url.scheme?.lowercased() ?? ""
        let target: String = switch scheme {
        case "mailto", "tel", "sms", "facetime", "facetime-audio":
            (app.map { "use \($0)" } ?? "use another app") + (URLDisplay.linkText(url).map { ": \($0.full)" } ?? "")
        default: app.map { "open \($0)" } ?? "open a “\(scheme.prefix(40))” link in another app"
        }
        let note = isPrivate ? "\n\nThis tab is private, but \(app ?? "the other app") will know about the link." : ""
        return "\(site) wants to \(target)." + note
    }
}
