import AppKit
import BrowserCore
@testable import BrowserEngine
import SwiftUI
import WebKit
import XCTest
@testable import PersonalBrowser

/// Pictures of single features for oriv.dev, with made-up sites, in windows kept off screen.
/// Skipped unless `TEST_RUNNER_ORIV_LANDING_CAPTURES=1`.
@MainActor final class LandingFeatureCaptureTests: BackgroundUITestCase {
    private struct Page {
        let host: String, title: String, paper: String, ink: String, accent: String, mark: String, style: String, body: String
        var url: URL { URL(string: "https://\(host).example/")! }
        var html: String {
            let icon = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 64 64'><rect width='64' height='64' rx='14' fill='\(accent)'/><g fill='white'>\(mark)</g></svg>"
            let source = "data:image/svg+xml;base64," + Data(icon.utf8).base64EncodedString()
            return """
            <!doctype html><html><head><title>\(title)</title><meta name="viewport" content="width=device-width,initial-scale=1">
            <meta name="theme-color" content="\(paper)"><link rel="icon" type="image/svg+xml" href="\(source)"><style>
            *{box-sizing:border-box}body{margin:0;background:\(paper);color:\(ink);font:18px/1.6 -apple-system,sans-serif}
            header{display:flex;align-items:center;gap:10px;padding:22px 40px;font-size:17px;font-weight:600}header img{width:28px;height:28px}
            main{padding:18px 40px 160px;max-width:860px;margin:auto}h1{font-size:52px;line-height:1.08;letter-spacing:-1.2px;margin:10px 0 16px}
            .meta{font-size:15px;opacity:.65}.dek{font-size:22px;line-height:1.45;opacity:.75;margin:0 0 28px}p{margin:0 0 20px}
            .art{height:320px;border-radius:14px;margin:0 0 26px;position:relative;overflow:hidden}.art i,.art b{position:absolute;border-radius:50%}\(style)</style></head>
            <body><header><img src="\(source)" alt="">\(host.capitalized)</header><main>\(body)</main></body></html>
            """
        }
    }
    private static let coast = """
        h1{font-family:ui-serif,serif;font-weight:500}.art{background:linear-gradient(#f3d9b4,#f7ecd9 38%,#8fb7b8 39%,#3f7f86)}
        .art i{width:84px;height:84px;right:22%;top:44px;background:#fff6e2}
        .art b:nth-of-type(1){width:640px;height:300px;left:-160px;bottom:-150px;background:#2d5358}
        .art b:nth-of-type(2){width:700px;height:260px;right:-240px;bottom:-170px;background:#1f3d43}
        """
    private static let peak = "<path d='M14 46 28 22l9 14 5-8 8 18z'/>"
    private static func walk(_ dark: Bool) -> Page {
        Page(host: "fieldnotes", title: "A slower way to walk a coast", paper: dark ? "#14191b" : "#fbfaf6", ink: dark ? "#eef0ec" : "#1d2426", accent: "#2f6f73", mark: peak, style: coast, body: """
            <div class="meta">Walking · 6 min read</div><h1>A slower way to walk a coast</h1>
            <p class="dek">Four days, one path and no plan beyond the next headland.</p><div class="art"><i></i><b></b><b></b></div>
            <p>The first morning is for finding your pace. By the second you stop checking how far is left, and start noticing how the light moves over the water.</p>
            """)
    }
    private nonisolated static let french = [
        "À pied · 6 min de lecture": "On foot · 6 min read",
        "La côte, sans se presser": "The coast, without hurrying",
        "Quatre jours, un sentier et aucun projet au-delà du prochain cap.": "Four days, one path and no plan beyond the next headland.",
        "Le premier matin, on cherche son rythme. Le deuxième, on ne compte plus les kilomètres et on regarde la lumière passer sur l’eau.":
            "The first morning, you look for your pace. The second, you stop counting kilometres and watch the light move over the water.",
    ]
    private static func sentier(_ dark: Bool) -> Page {
        Page(host: "sentiers", title: "La côte, sans se presser", paper: dark ? "#14191b" : "#fbfaf6", ink: dark ? "#eef0ec" : "#1d2426", accent: "#3a63c8", mark: peak, style: coast, body: """
            <div class="meta">À pied · 6 min de lecture</div><h1>La côte, sans se presser</h1>
            <p class="dek">Quatre jours, un sentier et aucun projet au-delà du prochain cap.</p><div class="art"><i></i><b></b><b></b></div>
            <p>Le premier matin, on cherche son rythme. Le deuxième, on ne compte plus les kilomètres et on regarde la lumière passer sur l’eau.</p>
            """)
    }
    private static func trams(_ dark: Bool) -> Page {
        let row = dark ? "#1b2a22" : "#ffffff"
        func line(_ number: String, _ color: String, _ name: String, _ platform: String, _ wait: String) -> String {
            "<div class=\"line\"><b style=\"background:\(color)\">\(number)</b><span>\(name)<br><small>\(platform)</small></span><strong>\(wait)</strong></div>"
        }
        return Page(host: "tramline", title: "City lines, live", paper: dark ? "#0f1813" : "#eef6f1", ink: dark ? "#e8f3ec" : "#12301f", accent: "#1c8a4f",
            mark: "<rect x='18' y='14' width='28' height='30' rx='7'/><rect x='20' y='48' width='24' height='4' rx='2'/>",
            style: ".line{display:flex;align-items:center;gap:16px;background:\(row);border-radius:14px;padding:16px 18px;margin-bottom:12px}.line b{width:46px;height:46px;border-radius:12px;color:#fff;display:grid;place-items:center;font-size:19px}.line span{line-height:1.3}.line small{opacity:.6}.line strong{margin-left:auto}",
            body: "<h1>City lines, live</h1><p class=\"dek\">All lines are running on time.</p>" + line("1", "#1c8a4f", "Harbour", "Platform 2", "2 min")
                + line("4", "#d9622b", "Old Market", "Platform 1", "5 min") + line("7", "#3a63c8", "University", "Platform 3", "6 min") + line("9", "#8b3fa0", "Botanic Garden", "Platform 2", "11 min"))
    }
    private static let cake = Page(host: "lemon", title: "Olive oil lemon cake", paper: "#fff8e3", ink: "#3a2a12", accent: "#d98a00",
        mark: "<ellipse cx='32' cy='32' rx='19' ry='14' transform='rotate(-24 32 32)'/>",
        style: ".art{background:#f6d873;height:280px}.art i{width:230px;height:230px;left:50%;top:25px;margin-left:-115px;background:#fffdf5}.art b{width:172px;height:172px;left:50%;top:54px;margin-left:-86px;background:radial-gradient(circle at 40% 35%,#f8cf62,#d99a2b)}ul{list-style:none;margin:0;padding:0}li{padding:11px 0;border-bottom:1px solid #ecdcae;display:flex;justify-content:space-between}",
        body: "<div class=\"art\"><i></i><b></b></div><div class=\"meta\">Serves 8 · 55 minutes</div><h1>Olive oil lemon cake</h1><ul><li>Plain flour <span>220 g</span></li><li>Sugar <span>180 g</span></li><li>Olive oil <span>150 ml</span></li><li>Eggs <span>3</span></li></ul>")
    private static let books = Page(host: "paperbark", title: "New on the shelves", paper: "#f4efe9", ink: "#2b211c", accent: "#a5402d",
        mark: "<path d='M14 18h16v30H14zM34 18h16v30H34z'/>",
        style: "h1{font-family:ui-serif,serif;font-weight:500}.shelf{display:grid;grid-template-columns:repeat(4,1fr);gap:24px}.cover{height:236px;border-radius:4px 8px 8px 4px;padding:18px;font:500 23px/1.15 ui-serif,serif;color:#fff;box-shadow:0 8px 18px #0003;margin-bottom:9px}.shelf small{opacity:.65}",
        body: "<h1>New on the shelves</h1><p class=\"dek\">Eight paperbacks for long evenings.</p><div class=\"shelf\">" + [("The Salt Road", "#a5402d", "Fiction"), ("Small Weather", "#22505a", "Essays"), ("Honey Year", "#b07a1c", "Nature"), ("Night Ferry", "#4b3a63", "Mystery"), ("Tide Tables", "#2f6f73", "Poetry"), ("Low Sun", "#c0632f", "Travel"), ("The Orchard", "#4d6b35", "Fiction"), ("Glass Hours", "#37507e", "Essays")].map { "<div><div class=\"cover\" style=\"background:\($0.1)\">\($0.0)</div><small>\($0.2)</small></div>" }.joined() + "</div>")
    private static let sky = Page(host: "nightfall", title: "Tonight’s sky", paper: "#0b1020", ink: "#eef1fb", accent: "#5b6ee1",
        mark: "<path d='M40 14a20 20 0 1 0 10 30A17 17 0 0 1 40 14z'/>",
        style: ".art{background:radial-gradient(1.5px 1.5px at 20% 30%,#fff,transparent),radial-gradient(1.5px 1.5px at 70% 20%,#fff,transparent),radial-gradient(2px 2px at 45% 60%,#cfd8ff,transparent),linear-gradient(#111a3a,#26306b 60%,#6a4f86)}.art i{width:104px;height:104px;right:18%;top:60px;background:radial-gradient(circle at 38% 35%,#fffbe9,#d9d3bd)}",
        body: "<div class=\"meta\">Clear until 03:00</div><h1>Tonight’s sky</h1><p class=\"dek\">A bright moon early, then a dark hour for the Pleiades.</p><div class=\"art\"><i></i></div>")
    private static let bowls = Page(host: "clayhouse", title: "Bowls from the winter firing", paper: "#f7f1ee", ink: "#33241f", accent: "#7a4a3a",
        mark: "<path d='M12 28h40a20 20 0 0 1-40 0zM24 50h16v4H24z'/>", style: "", body: "<h1>Bowls from the winter firing</h1>")

    private func open(_ page: Page, in tab: BrowserTab) async throws {
        tab.webView.loadHTMLString(page.html, baseURL: page.url)
        try await eventually("\(page.host) loads", timeout: 20) { tab.title == page.title && !tab.isLoading }
    }
    private func window(_ controller: BrowserController, _ profiles: BrowserProfiles, _ appearance: BrowserAppearance) -> NSWindow {
        controller.appearance = appearance
        let host = NSHostingController(rootView: BrowserWindow(controller: controller, profiles: profiles)
            .environment(\.chromeReduceTransparencyOverride, true).browserAppearance(appearance))
        host.sizingOptions = []
        let size = NSSize(width: 1440, height: 848)
        let window = BackgroundUIMode.Window(contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
        window.contentViewController = host
        window.setContentSize(size)
        BackgroundUIMode.show(window, key: true)
        return window
    }
    /// An off-screen page paints only if it loaded while showing and is asked, so callers open it again first.
    private func attach(_ name: String, _ window: NSWindow, _ webs: [WKWebView]) async throws {
        for _ in 0..<2 {
            for web in webs { _ = try await web.takeSnapshot(configuration: nil) }
            try await Task.sleep(for: .milliseconds(500))
        }
        let frame = try XCTUnwrap(window.contentView?.superview)
        frame.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
        frame.cacheDisplay(in: frame.bounds, to: bitmap)
        let shot = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }
    func testCaptureLight() async throws { try await capture(.light) }
    func testCaptureDark() async throws { try await capture(.dark) }

    private func capture(_ appearance: BrowserAppearance) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ORIV_LANDING_CAPTURES"] == "1", "Set ORIV_LANDING_CAPTURES to render the pictures.")
        let dark = appearance == .dark, suffix = dark ? "dark" : "light"
        let profiles = BrowserProfiles(testing: true); defer { profiles.shutdown() }
        let controller = profiles.controller, session = controller.session
        controller.sidebarColor = .profile
        session.settings.translationLanguage = "en"
        let window = window(controller, profiles, appearance); defer { window.close() }
        let first = try XCTUnwrap(session.selectedTab)
        try await open(Self.walk(dark), in: first)
        var tabs: [String: BrowserTab] = [:]
        for page in [Self.sky, Self.bowls, Self.cake, Self.books, Self.trams(dark), Self.sentier(dark)] {
            let tab = session.addTab(select: false, load: false)
            tab.webView.frame = NSRect(x: 0, y: 0, width: 1100, height: 800)
            try await open(page, in: tab)
            tabs[page.host] = tab
        }
        for host in ["nightfall", "clayhouse"] { session.togglePinned(try XCTUnwrap(tabs[host]).id) }
        controller.dismissAddressFocus()
        try await Task.sleep(for: .seconds(2))
        try await open(Self.walk(dark), in: first)
        try await Task.sleep(for: .milliseconds(1_200))
        try await attach("tabs-\(suffix)", window, [first.webView])

        let trams = try XCTUnwrap(tabs["tramline"])
        controller.openInSplit(trams.id)
        controller.dismissAddressFocus()
        try await Task.sleep(for: .milliseconds(1_500))
        try await open(Self.walk(dark), in: first)
        try await open(Self.trams(dark), in: trams)
        try await Task.sleep(for: .milliseconds(1_200))
        try await attach("split-\(suffix)", window, [first.webView, trams.webView])

        controller.separateSplit()

        let sentier = try XCTUnwrap(tabs["sentiers"])
        session.selectTab(sentier.id)
        controller.dismissAddressFocus()
        try await Task.sleep(for: .milliseconds(1_200))
        try await open(Self.sentier(dark), in: sentier)
        try await Task.sleep(for: .milliseconds(1_200))
        try await attach("translate-before-\(suffix)", window, [sentier.webView])
        sentier.makeTranslate = { _, _ in
            { $0.map { item in item.parts.enumerated().map { TranslatedRun(part: $0.offset, text: Self.french[$0.element] ?? $0.element) } } }
        }
        sentier.translatePage()
        try await eventually("translated") { sentier.translator?.state == .translated }
        try await Task.sleep(for: .milliseconds(1_000))
        try await attach("translate-after-\(suffix)", window, [sentier.webView])

        let shelf = try XCTUnwrap(tabs["paperbark"])
        session.selectTab(shelf.id)
        controller.dismissAddressFocus()
        session.previewsLinks = true
        try await Task.sleep(for: .milliseconds(1_000))
        try await open(Self.books, in: shelf)
        let preview = try XCTUnwrap(session.openPreview(Self.cake.url, from: shelf))
        preview.stop()
        try await open(Self.cake, in: preview)
        preview.dismissError()
        try await Task.sleep(for: .milliseconds(1_500))
        try await attach("preview-\(suffix)", window, [shelf.webView, preview.webView])
    }
}
