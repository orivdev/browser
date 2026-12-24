#if DEBUG && targetEnvironment(simulator)
import BrowserCore
import BrowserEngine
import OrivVault
import UIKit

/// Oriv's own screens with made-up sites and logins, for the App Store screenshots.
/// `scripts/capture-store-screens.sh` opens each with `--oriv-glass-fixture store-<scene>`.
/// A scene ending in `-dark` is the same screen in the dark appearance.
@MainActor enum StoreScenes {
    private static var scene: String? {
        guard let mode = ChromeVisualFixture.mode, mode.hasPrefix("store-") else { return nil }
        return String(mode.dropFirst(6))
    }
    static var requested: Bool { scene != nil }

    /// Opens the sample vault without Face ID. Only the store screens use it.
    struct Presence: PasswordPresence {
        func verify(reason: String) async -> PresenceProof? { PresenceProof(verifiedAt: .now) }
    }

    static func show(in profiles: MobileProfiles) async {
        guard let requested = scene else { return }
        let scene = requested.hasSuffix("-dark") ? String(requested.dropLast(5)) : requested
        let controller = profiles.current, session = controller.session
        let dark = ["dark", "private"].contains(scene)
        controller.appearance = dark || scene != requested ? .dark : .light
        try? await Task.sleep(for: .milliseconds(500))
        // Pages wait for the blocking lists, and one kept waiting would ask the network instead.
        try? await session.adBlocker.prepare()
        session.importBookmarks(sites.map { Bookmark(title: $0.name, url: $0.url) })
        // Every site opens once, so tabs, bookmarks and logins all have its icon.
        let first = dark ? "nightfall" : scene == "tabs" ? "lemon" : "fieldnotes"
        let ordered = sites.filter { $0.host == first } + sites.filter { $0.host != first }
        for (index, site) in ordered.enumerated() {
            guard let tab = index == 0 ? session.selectedTab : session.addTab(select: false, load: false) else { continue }
            tab.stop(); tab.dismissError()
            tab.webView.frame = UIScreen.main.bounds
            // A page opened while the app is still starting can be lost, so it's opened again.
            var shown = false
            for _ in 0..<6 where !shown {
                tab.webView.loadHTMLString(site.html, baseURL: site.url)
                shown = await until(.seconds(20)) {
                    tab.title == site.title && !tab.isLoading && session.siteIcons.icon(for: site.url, isPrivate: false) != nil
                }
            }
            // No picture is better than one with an empty page: without the signal the capture fails.
            guard shown else { return }
        }
        try? await Task.sleep(for: .seconds(1))
        switch scene {
        case "tabs": controller.sheet = .tabs
        case "start": session.addTab()
        case "privacy": controller.sheet = .site
        case "private": session.addTab(isPrivate: true)
        case "passwords":
            guard await fillVault() else { return }
            controller.sheet = .passwords
        default: break
        }
        // The last icon and transition finish, then the screenshot is taken.
        try? await Task.sleep(for: .seconds(4))
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName("dev.oriv.store.ready" as CFString), nil, nil, true)
    }

    @discardableResult private static func until(_ limit: Duration, _ done: () -> Bool) async -> Bool {
        let end = ContinuousClock.now + limit
        while !done() {
            guard ContinuousClock.now < end else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    private static func fillVault() async -> Bool {
        let passwords = OrivPasswords.shared
        passwords.isEnabled = true
        guard await until(.seconds(120), { passwords.isReady }) else { return false }
        _ = await passwords.unlockWindow()
        for (index, site) in sites.enumerated() {
            let edit = VaultEdit(title: site.name, sites: [site.url.absoluteString], username: "alex@example.com",
                                 password: UUID().uuidString, notes: "",
                                 oneTimeCode: index % 2 == 0 ? "otpauth://totp/\(site.host)?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP" : "")
            passwords.add(edit, kind: .login)
        }
        passwords.newRecoveryKey = nil
        return true
    }

    // MARK: Sample sites

    private struct Site {
        let host: String, name: String, title: String
        /// The page and text colours, then the icon's.
        let paper: String, ink: String, accent: String
        /// White shapes on the accent colour, in a 64-point square.
        let mark: String
        let style: String, body: String
        var url: URL { URL(string: "https://\(host).example/")! }
        @MainActor var html: String {
            let icon = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 64 64'><rect width='64' height='64' rx='14' fill='\(accent)'/><g fill='white'>\(mark)</g></svg>"
            let source = "data:image/svg+xml;base64," + Data(icon.utf8).base64EncodedString()
            return """
            <!doctype html><html lang="en"><head><title>\(title)</title><meta name="viewport" content="width=device-width,initial-scale=1">
            <meta name="theme-color" content="\(paper)"><link rel="icon" type="image/svg+xml" href="\(source)"><style>
            *{box-sizing:border-box}body{margin:0;background:\(paper);color:\(ink);font:17px/1.6 -apple-system,sans-serif}
            header{display:flex;align-items:center;gap:10px;padding:18px 24px;font-size:17px;font-weight:600}header img{width:26px;height:26px}
            header span{margin-left:auto;font-size:14px;font-weight:400;opacity:.65}
            main{padding:14px 24px 160px}h1{font-size:38px;line-height:1.1;letter-spacing:-.8px;margin:8px 0 14px}
            .meta{font-size:14px;opacity:.65}.dek{font-size:19px;line-height:1.45;opacity:.75;margin:0 0 24px}p{margin:0 0 20px}h2{font-size:23px;margin:26px 0 10px}
            .art{height:270px;border-radius:14px;margin:0 0 24px;position:relative;overflow:hidden}
            .art i,.art b{position:absolute;border-radius:50%}\(style)</style></head>
            <body><header><img src="\(source)" alt="">\(name)<span>Menu</span></header><main>\(body)</main></body></html>
            """
        }
    }

    private static let sites = [
        Site(host: "fieldnotes", name: "Fieldnotes", title: "A slower way to walk a coast", paper: "#fbfaf6", ink: "#1d2426", accent: "#2f6f73",
             mark: "<path d='M14 46 28 22l9 14 5-8 8 18z'/>",
             style: """
             h1{font-family:ui-serif,serif;font-weight:500}.art{background:linear-gradient(#f3d9b4,#f7ecd9 38%,#8fb7b8 39%,#3f7f86)}
             .art i{width:74px;height:74px;right:58px;top:34px;background:#fff6e2}
             .art b:nth-of-type(1){width:380px;height:240px;left:-150px;bottom:-120px;background:#2d5358}
             .art b:nth-of-type(2){width:420px;height:200px;right:-190px;bottom:-130px;background:#1f3d43}
             """,
             body: """
             <div class="meta">Walking · 6 min read</div><h1>A slower way to walk a coast</h1>
             <p class="dek">Four days, one path and no plan beyond the next headland.</p><div class="art"><i></i><b></b><b></b></div>
             <p>The first morning is for finding your pace. By the second you stop checking how far is left, and start noticing how the light moves over the water.</p>
             <p>There are no signs for long stretches, only gorse and the sound of the sea below. The path knows where it is going, and for once that is enough.</p>
             <h2>Pack less than you think</h2><p>A coat, a notebook, something warm for the evening. Everything else is weight.</p>
             """),
        Site(host: "lemon", name: "Lemon & Rye", title: "Olive oil lemon cake", paper: "#fff8e3", ink: "#3a2a12", accent: "#d98a00",
             mark: "<ellipse cx='32' cy='32' rx='19' ry='14' transform='rotate(-24 32 32)'/>",
             style: """
             .art{background:#f6d873}.art i{width:210px;height:210px;left:50%;top:30px;margin-left:-105px;background:#fffdf5}
             .art b{width:158px;height:158px;left:50%;top:56px;margin-left:-79px;background:radial-gradient(circle at 40% 35%,#f8cf62,#d99a2b)}
             ul{list-style:none;margin:0;padding:0}li{padding:11px 0;border-bottom:1px solid #ecdcae;display:flex;justify-content:space-between}
             """,
             body: """
             <div class="art"><i></i><b></b></div><div class="meta">Serves 8 · 55 minutes</div><h1>Olive oil lemon cake</h1>
             <h2>Ingredients</h2><ul><li>Plain flour <span>220 g</span></li><li>Sugar <span>180 g</span></li><li>Olive oil <span>150 ml</span></li><li>Eggs <span>3</span></li><li>Lemons <span>2</span></li></ul>
             """),
        Site(host: "nightfall", name: "Nightfall", title: "Tonight’s sky", paper: "#0b1020", ink: "#eef1fb", accent: "#5b6ee1",
             mark: "<path d='M40 14a20 20 0 1 0 10 30A17 17 0 0 1 40 14z'/>",
             style: """
             .art{background:radial-gradient(1.5px 1.5px at 20% 30%,#fff,transparent),radial-gradient(1.5px 1.5px at 70% 20%,#fff,transparent),radial-gradient(2px 2px at 45% 60%,#cfd8ff,transparent),radial-gradient(1.5px 1.5px at 85% 55%,#fff,transparent),radial-gradient(1.5px 1.5px at 30% 75%,#fff,transparent),linear-gradient(#111a3a,#26306b 60%,#6a4f86)}
             .art i{width:92px;height:92px;right:48px;top:44px;background:radial-gradient(circle at 38% 35%,#fffbe9,#d9d3bd)}
             dl{margin:0}dl div{display:flex;justify-content:space-between;padding:13px 0;border-bottom:1px solid #ffffff1f}dt{opacity:.7}dd{margin:0;font-weight:600}
             """,
             body: """
             <div class="meta">Clear until 03:00</div><h1>Tonight’s sky</h1><p class="dek">A bright moon early, then a dark hour for the Pleiades.</p><div class="art"><i></i></div>
             <dl><div><dt>Moonset</dt><dd>23:48</dd></div><div><dt>Jupiter</dt><dd>High, south</dd></div><div><dt>Best hour</dt><dd>00:30</dd></div></dl>
             """),
        Site(host: "paperbark", name: "Paperbark Books", title: "New on the shelves", paper: "#f4efe9", ink: "#2b211c", accent: "#a5402d",
             mark: "<path d='M14 18h16v30H14zM34 18h16v30H34z'/>",
             style: """
             h1{font-family:ui-serif,serif;font-weight:500}.shelf{display:grid;grid-template-columns:1fr 1fr;gap:22px 18px}
             .cover{height:208px;border-radius:4px 8px 8px 4px;padding:16px;font:500 21px/1.15 ui-serif,serif;color:#fff;box-shadow:0 8px 18px #0003;margin-bottom:9px}.shelf small{opacity:.65}
             """,
             body: """
             <h1>New on the shelves</h1><p class="dek">Eight paperbacks for long evenings.</p><div class="shelf">
             <div><div class="cover" style="background:#a5402d">The Salt Road</div><small>Fiction</small></div>
             <div><div class="cover" style="background:#22505a">Small Weather</div><small>Essays</small></div>
             <div><div class="cover" style="background:#d9a441;color:#2b211c">Honey Year</div><small>Nature</small></div>
             <div><div class="cover" style="background:#4b3a63">Night Ferry</div><small>Mystery</small></div></div>
             """),
        Site(host: "tramline", name: "Tramline", title: "City lines, live", paper: "#eef6f1", ink: "#12301f", accent: "#1c8a4f",
             mark: "<rect x='18' y='14' width='28' height='30' rx='7'/><rect x='20' y='48' width='24' height='4' rx='2'/>",
             style: """
             .line{display:flex;align-items:center;gap:14px;background:#fff;border-radius:14px;padding:16px;margin-bottom:11px}
             .line b{width:42px;height:42px;border-radius:11px;color:#fff;display:grid;place-items:center;font-size:18px}.line span{line-height:1.3}.line small{opacity:.6}.line strong{margin-left:auto}
             """,
             body: """
             <h1>City lines, live</h1><p class="dek">All lines are running on time.</p>
             <div class="line"><b style="background:#1c8a4f">1</b><span>Harbour<br><small>Platform 2</small></span><strong>2 min</strong></div>
             <div class="line"><b style="background:#d9622b">4</b><span>Old Market<br><small>Platform 1</small></span><strong>5 min</strong></div>
             <div class="line"><b style="background:#3a63c8">7</b><span>University<br><small>Platform 3</small></span><strong>6 min</strong></div>
             <div class="line"><b style="background:#8b3fa0">9</b><span>Botanic Garden<br><small>Platform 2</small></span><strong>11 min</strong></div>
             """),
        Site(host: "clayhouse", name: "Clayhouse", title: "Bowls from the winter firing", paper: "#f7f1ee", ink: "#33241f", accent: "#7a4a3a",
             mark: "<path d='M12 28h40a20 20 0 0 1-40 0zM24 50h16v4H24z'/>",
             style: """
             .art{background:#e4d3c8}.art i{border-radius:0 0 130px 130px;width:236px;height:118px;left:50%;margin-left:-118px;top:104px;background:linear-gradient(90deg,#8d5a47,#b98370 55%,#7a4a3a)}
             .art b{width:236px;height:44px;left:50%;margin-left:-118px;top:82px;background:#5f382b}
             button{border:0;border-radius:12px;background:#33241f;color:#fff;font:600 17px -apple-system;padding:14px 22px}
             """,
             body: """
             <div class="art"><i></i><b></b></div><h1>Bowls from the winter firing</h1><p class="dek">Thirty pieces, each a little different.</p><button>See the collection</button>
             """),
    ]
}
#endif
