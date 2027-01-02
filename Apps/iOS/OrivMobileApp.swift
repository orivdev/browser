import SwiftUI
import BrowserEngine
import BrowserCore

@main struct OrivMobileApp: App {
    @UIApplicationDelegateAdaptor(MobileAppDelegate.self) private var appDelegate
    @State private var profiles: MobileProfiles
    @Environment(\.scenePhase) private var phase
    #if DEBUG && targetEnvironment(simulator)
    @State private var routedSimulatorLinks = false
    #endif
    init() {
        // Before any tab exists, so tabs know whether to load Oriv Passwords' form script.
        _ = OrivPasswords.shared
        #if DEBUG
        let initial = MobileProfiles(forceEphemeral: SyncTimingProbe.requested)
        #else
        let initial = MobileProfiles()
        #endif
        _profiles = State(initialValue: initial)
        appDelegate.profiles = initial
    }
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if SyncTimingProbe.requested { SyncTimingProbeScreen() }
            else { browser }
            #else
            browser
            #endif
        }
    }

    private var browser: some View {
        MobileRootView(controller: profiles.current, profiles: profiles).id(profiles.current.profileID).browserAppearance(profiles.current.appearance, followsPage: true)
            .modifier(BrowserHandoff(continuity: profiles.continuity, session: profiles.current.session,
                profile: profiles.profiles.first { $0.id == profiles.current.profileID } ?? .personal, open: profiles.openContinuityPage))
            .modifier(PasswordsExchangeReceiver())
            .modifier(MobilePasswordsExchangeSheet())
            .modifier(MobilePasswordsCodeSetupSheet(open: { profiles.current.route($0) }))
            .onAppear {
                profiles.foreground()
                #if DEBUG && targetEnvironment(simulator)
                // Exercise the production external route without changing the Simulator's
                // default browser. Repeat the argument to check grouped incoming links.
                if !routedSimulatorLinks {
                    routedSimulatorLinks = true
                    if StoreScenes.requested {
                        Task { await StoreScenes.show(in: profiles) }
                    } else if let mode = ChromeVisualFixture.mode {
                        if mode == "private" { profiles.route(URL(string: "https://docs.example.com/designing-calm-interfaces")!) }
                        let current = profiles.current.session
                        Task { @MainActor in
                            // Let the routed view attach before loading its local document.
                            try? await Task.sleep(for: .milliseconds(500))
                            for i in 0..<(mode == "private" ? 1 : 4) {
                                let tab = i == 0 ? current.selectedTab! : current.addTab(select: false, load: false)
                                tab.stop(); tab.dismissError()
                                tab.webView.frame = CGRect(x: 0, y: 0, width: 440, height: 880)
                                tab.webView.loadHTMLString(ChromeVisualFixture.html(dark: mode == "dark" || i == 2, card: i), baseURL: URL(string: "\(mode == "insecure" ? "http" : "https")://docs.example.com/designing-calm-interfaces"))
                            }
                            if mode == "gestures" {
                                let url = URL(string: "http://127.0.0.1:8768/gestures")!
                                current.selectedTab?.navigate(to: url)
                                for i in 0..<12 { current.addTab(url: URL(string: "http://127.0.0.1:8768/two?tab=\(i)"), select: false, load: false) }
                                current.addTab(url: url, isPrivate: true, select: false, load: false)
                            }
                        }
                    }
                    if let url = ChromeVisualFixture.liveURL { try? profiles.current.session.navigate(url.absoluteString) }
                    let arguments = ProcessInfo.processInfo.arguments
                    for index in arguments.indices where arguments[index] == "--oriv-external-url" && index + 1 < arguments.count {
                        if let url = URL(string: arguments[index + 1]) { profiles.route(url) }
                    }
                }
                #endif
            }
            .modifier(MobilePasswordsLifecycle(profiles: profiles))
            .task { await BrowserUpgradeCleanup.retireOldAlerts() }
            // A verification code setup link goes to Oriv Passwords, not to a tab.
            .onOpenURL { if !PasswordsCodeSetup.shared.receive($0) { profiles.route($0) } }
            .onChange(of: phase) { _, phase in profiles.phaseChanged(to: phase) }
    }
}

/// Connected before scene creation so a silent background launch can fetch without a view appearing.
@MainActor final class MobileAppDelegate: NSObject, UIApplicationDelegate {
    weak var profiles: MobileProfiles?
    private let privateCover = MobilePrivateCover()
    override init() {
        super.init()
        privateCover.controller = { [weak self] in self?.profiles?.current }
    }
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        #if DEBUG
        if SyncTimingProbe.requested { return true }
        #endif
        profiles?.continuity.configurePushRegistration { [weak self] in
            let environment = ProcessInfo.processInfo.environment
            guard environment["XCTestConfigurationFilePath"] == nil, environment["BROWSER_TESTING"] != "1" else {
                self?.profiles?.continuity.remoteNotificationRegistration(succeeded: false); return
            }
            application.registerForRemoteNotifications()
        }
        return true
    }
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        profiles?.continuity.remoteNotificationRegistration(succeeded: true)
    }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        profiles?.continuity.remoteNotificationRegistration(succeeded: false)
    }
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        guard let continuity = profiles?.continuity else { completionHandler(.noData); return }
        continuity.receiveRemoteNotification(userInfo) { result in
            switch result {
            case .newData: completionHandler(.newData)
            case .noData: completionHandler(.noData)
            case .failed: completionHandler(.failed)
            }
        }
    }
}

/// Covers private tabs while Oriv isn't in front, before iOS takes its picture for the app switcher.
@MainActor private final class MobilePrivateCover: NSObject {
    var controller: () -> MobileController? = { nil }
    private var window: UIWindow?

    override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(cover), name: UIScene.willDeactivateNotification, object: nil)
        // A private link can open on the way back, and Oriv can be left again before it's in front.
        center.addObserver(self, selector: #selector(cover), name: UIScene.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(uncover), name: UIScene.didActivateNotification, object: nil)
    }
    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func cover(_ note: Notification) {
        guard window == nil, let scene = note.object as? UIWindowScene,
              let controller = controller(), controller.showsPrivatePages else { return }
        let veil = UIHostingController(rootView: MobilePasswordsVeil(symbol: "eyeglasses").browserAppearance(controller.appearance))
        veil.view.backgroundColor = UIColor(controller.appearance.theme.surface)
        // A window of its own, so sheets, full-screen video and the keyboard are under it too. It never becomes key.
        let window = UIWindow(windowScene: scene)
        window.windowLevel = UIWindow.Level(.greatestFiniteMagnitude)
        window.overrideUserInterfaceStyle = switch controller.appearance.colorScheme {
        case .dark: .dark
        case .light: .light
        default: .unspecified
        }
        window.isUserInteractionEnabled = false
        window.rootViewController = veil
        window.isHidden = false
        window.layoutIfNeeded()
        self.window = window
    }
    @objc private func uncover() { window?.isHidden = true; window = nil }
}
