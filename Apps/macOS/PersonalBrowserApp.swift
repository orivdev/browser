import AuthenticationServices
import BrowserCore
import BrowserEngine
import SwiftUI

@main
struct PersonalBrowserApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var profiles: BrowserProfiles
    private var controller: BrowserController { profiles.controller }
    private var appearance: BrowserAppearance { controller.appearance }

    init() {
        #if ORIV_BENCH
        precondition(Bundle.main.bundleIdentifier == "local.personalbrowser.bench", "Benchmark build requires its isolated bundle identity")
        #endif
        BackgroundUIMode.installAtLaunch()
        // Before any tab exists, so tabs know whether to load Oriv Passwords' form script.
        _ = OrivPasswords.shared
        let isTesting = SessionFactory.isTesting
        if !isTesting {
            BrowserSite.warmUp()
        }
        #if ORIV_BENCH
        let initial = BrowserProfiles(rootDirectory: SpeedometerBenchmark.profileDirectory, testing: false)
        #elseif DEBUG
        let initial = BrowserProfiles(testing: SyncTimingProbe.requested ? true : nil)
        #else
        let initial = BrowserProfiles()
        #endif
        if !isTesting {
            #if DEBUG
            let skipLaunchWarmup = SyncTimingProbe.requested || VisualSnapshots.directory != nil
            #else
            let skipLaunchWarmup = false
            #endif
            if !skipLaunchWarmup {
                initial.controller.session.prewarmWebKit()
            }
        }
        #if DEBUG
        if isTesting { Self.testProfiles = initial }
        #endif
        _profiles = State(initialValue: initial)
        appDelegate.profiles = initial; appDelegate.controller = initial.controller
    }

    #if DEBUG
    // Observe delivery through SwiftUI's delegate while launch windows are suppressed.
    static weak var testProfiles: BrowserProfiles?
    #endif

    var body: some Scene {
        Window(AppIdentity.name, id: "browser") {
            BrowserWindow(controller: controller, profiles: profiles)
                .onChange(of: controller.sidebarDragID, initial: true) { _, _ in
                    appDelegate.controller = controller; appDelegate.profiles = profiles
                }
                .modifier(BrowserHandoff(continuity: profiles.continuity, session: controller.session, profile: profiles.active, open: profiles.openContinuityPage))
                .modifier(PasswordsExchangeReceiver())
                .onChange(of: phase, initial: true) { _, value in
                    if value != .active { profiles.saveAll() }
                    profiles.continuity.setForeground(value == .active)
                }
                .frame(minWidth: 760, minHeight: 520)
                .browserAppearance(appearance)
                .overlay { ProfileSidebarOverlayHost(profiles: profiles) }
                .onAppear {
                    DispatchQueue.main.async { profiles.crashReports.windowOpened() }
                }
                .sheet(isPresented: Bindable(profiles.crashReports).presented) {
                    CrashReportSheet { url in
                        profiles.controller.session.addTab(url: url, isPrivate: false)
                    }.browserAppearance(appearance)
                }
        }
        // AppDelegate routes links. SwiftUI's default routing closes and reopens
        // the receiving window, taking it out of full screen in the process.
        .handlesExternalEvents(matching: [])
        .defaultLaunchBehavior(BackgroundUIMode.isEnabled ? .suppressed : .presented)
        .restorationBehavior(BackgroundUIMode.isEnabled ? .disabled : .automatic)
        .defaultSize(width: 1250, height: 820)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .commands {
            BrowserCommands(regularController: controller, profiles: profiles)
            CheckForUpdatesCommand()
        }

        Window("Oriv — Private", id: "external-private") {
            Group {
                if let context = profiles.externalPrivate {
                    privateWindow(context, externalProfiles: profiles, dismiss: { dismissWindow(id: "external-private") }) {
                        if profiles.externalPrivate === context { profiles.endExternalPrivate() }
                    }
                }
            }
        }.defaultSize(width: 1100, height: 760).windowStyle(.hiddenTitleBar).windowToolbarStyle(.unified)
        .handlesExternalEvents(matching: [])
        .defaultLaunchBehavior(.suppressed).restorationBehavior(.disabled)

        WindowGroup("Oriv — Private", id: "private-browser", for: UUID.self) { $id in
            if let id, let context = profiles.privateWindows[id] {
                privateWindow(context, dismiss: { dismissWindow(id: "private-browser", value: id) }) {
                    profiles.endPrivateWindow(id)
                }
            }
        }
        .defaultSize(width: 1100, height: 760)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .handlesExternalEvents(matching: [])
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Settings {
            ProfileSettings(profiles: profiles)
        }
    }

    private func privateWindow(_ context: BrowserController, externalProfiles: BrowserProfiles? = nil,
                               dismiss: @escaping () -> Void, endSession: @escaping () -> Void) -> some View {
        BrowserWindow(controller: context, profiles: externalProfiles)
            .frame(minWidth: 760, minHeight: 520)
            .browserAppearance(context.appearance)
            .background(PrivateWindowClosing(controller: context))
            .onChange(of: context.session.tabs.isEmpty) { _, empty in
                if empty { dismiss() }
            }
            .onDisappear(perform: endSession)
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Only attribute an active URL Apple event with a resolvable sender process.
    static var externalSource: (name: String?, id: String?) {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == AEEventClass(kInternetEventClass), event.eventID == AEEventID(kAEGetURL),
              let sender = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr)),
              let app = NSRunningApplication(processIdentifier: pid_t(sender.int32Value)),
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return (nil, nil) }
        return (app.localizedName, app.bundleIdentifier)
    }
    weak var controller: BrowserController?
    weak var profiles: BrowserProfiles? {
        didSet { flushPendingIncomingURLs() }
    }
    /// Tests ask about a vault of their own, without a dialog.
    var passwords = OrivPasswords.shared
    var asksToQuit: (NSAlert) -> Bool = { $0.runModal() == .alertSecondButtonReturn }
    private var pendingIncomingURLs: [(url: URL, source: (name: String?, id: String?))] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        let source = Self.externalSource
        // A verification code setup link goes to Oriv Passwords, not to a tab.
        for url in urls where !PasswordsCodeSetup.shared.receive(url) {
            if let profiles {
                profiles.handleIncomingURL(url, sourceName: source.name, sourceID: source.id)
            } else {
                pendingIncomingURLs.append((url, source))
            }
        }
    }

    private func flushPendingIncomingURLs() {
        guard let profiles, !pendingIncomingURLs.isEmpty else { return }
        let queued = pendingIncomingURLs
        pendingIncomingURLs.removeAll()
        for item in queued {
            profiles.handleIncomingURL(item.url, sourceName: item.source.name, sourceID: item.source.id)
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) { BackgroundUIMode.installAtLaunch() }
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Starts Sparkle in Developer ID builds; a no-op everywhere else.
        AppUpdater.shared.openProfiles = { [weak self] in self?.profiles?.openProfileIDs ?? [] }
        #if DEBUG
        if SyncTimingProbe.requested {
            Task {
                do {
                    try await SyncTimingProbe.run(SyncTimingProbe.Configuration()) { print($0) }
                    exit(EXIT_SUCCESS)
                } catch {
                    print(SyncTimingProbe.failure(error))
                    exit(EXIT_FAILURE)
                }
            }
            return
        }
        #endif
        #if ORIV_BENCH
        if let profiles, SpeedometerBenchmark.configured {
            Task { await SpeedometerBenchmark.run(profiles: profiles) }
            return
        }
        #endif
        profiles?.continuity.configurePushRegistration { [weak self] in
            guard !BackgroundUIMode.isEnabled else { self?.profiles?.continuity.remoteNotificationRegistration(succeeded: false); return }
            NSApplication.shared.registerForRemoteNotifications()
        }
        #if DEBUG
        if let directory = VisualSnapshots.directory { Task { await VisualSnapshots.run(into: directory) }; return }
        #endif
        Task { await BrowserUpgradeCleanup.retireOldAlerts() }
        startPasswords()
        // Labels web content processes with their sites in Oriv Pulse, only while Pulse runs.
        PulseSiteSharing.shared.start()
    }
    private func startPasswords() {
        PasswordAssistant.shared.install()
        PasswordAssistant.shared.appearance = { [weak self] tab in
            self?.profiles?.allControllers.first { $0.session.livePages.contains { $0 === tab } }?.appearance
                ?? self?.profiles?.controller.appearance ?? .system
        }
        RecoveryKeyPresenter.shared.appearance = { [weak self] in self?.profiles?.controller.appearance ?? .system }
        RecoveryKeyPresenter.shared.start()
        PasswordsWindowPresenter.shared.appearance = { [weak self] in self?.profiles?.controller.appearance ?? .system }
        PasswordsWindowPresenter.shared.start()
        PasswordsCodeScan.currentPage = { [weak self] in self?.profiles?.controller.session.frontTab?.webViewIfLoaded }
        PasswordsExchange.shared.present = { PasswordsWindowPresenter.shared.show() }
        PasswordsCodeSetup.shared.present = { PasswordsWindowPresenter.shared.show() }
        if PasswordsCodeSetup.shared.pending != nil { PasswordsWindowPresenter.shared.show() }
        // An export that launched Oriv can arrive before this point.
        if PasswordsExchange.shared.hasPending { PasswordsExchange.shared.present() }
        PasswordsMenuBar.shared.appearance = { [weak self] in self?.profiles?.controller.appearance ?? .system }
        PasswordsMenuBar.shared.currentPage = { [weak self] in self?.profiles?.controller.session.frontTab?.url }
        PasswordsMenuBar.shared.update()
        OrivPasswords.shared.launch()
        startAgents()
        NotificationCenter.default.addObserver(forName: OrivPasswords.enabledDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if !OrivPasswords.shared.isEnabled { PasswordAssistant.shared.hide() }
                PasswordsMenuBar.shared.update()
                for controller in self?.profiles?.allControllers ?? [] {
                    for tab in controller.session.livePages { tab.updatePasswordForms() }
                }
            }
        }
    }
    private func startAgents() {
        let server = AgentServer.shared, pages = server.pages
        server.frontTab = { [weak self] in self?.profiles?.controller.session.frontTab }
        pages.currentSession = { [weak self] in self?.profiles?.controller.session }
        pages.profileName = { [weak self] in
            guard let profiles = self?.profiles, profiles.available.count > 1 else { return nil }
            return profiles.active.name
        }
        let window = { NSApp.windows.first { $0.identifier?.rawValue == "browser" && $0.isVisible } }
        pages.canAsk = { window().map { $0.attachedSheet == nil } ?? false }
        pages.ask = { await AgentPrompt.ask($0, in: window()) }
        server.launch()
    }
    /// Apple Passwords' "Export Data to Another App" launches or wakes Oriv with this activity.
    /// SwiftUI only hands activities to a window that's already open, so a cold launch or a
    /// closed browser window would drop it: take it here instead.
    func application(_ application: NSApplication, willContinueUserActivityWithType userActivityType: String) -> Bool {
        userActivityType == ASCredentialExchangeActivity
    }
    func application(_ application: NSApplication, continue userActivity: NSUserActivity,
                     restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        guard userActivity.activityType == ASCredentialExchangeActivity else { return false }
        PasswordsExchange.shared.receive(userActivity)
        return true
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        if OrivPasswords.shared.isReady { OrivPasswords.shared.appDidBecomeActive() }
    }
    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        profiles?.continuity.remoteNotificationRegistration(succeeded: true)
    }
    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        profiles?.continuity.remoteNotificationRegistration(succeeded: false)
    }
    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        profiles?.continuity.receiveRemoteNotification(userInfo)
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        #if ORIV_BENCH
        // Speedometer edits form fields; the benchmark driver must quit unattended.
        if SpeedometerBenchmark.configured { return .terminateNow }
        #endif
        let controllers = profiles?.allControllers ?? controller.map { [$0] } ?? []
        let work = UnfinishedWork(in: controllers, importing: passwords.vault.isImporting)
        guard !work.isEmpty else { return .terminateNow }
        let alert = NSAlert(); alert.messageText = "Quit Oriv?"
        alert.informativeText = work.message(quitting: true)
        alert.addButton(withTitle: "Keep Browsing"); alert.addButton(withTitle: "Quit")
        guard asksToQuit(alert) else { return .terminateCancel }
        guard work.downloads else { return .terminateNow }
        // Pause running downloads first so their resume data is saved; this waits at most a few seconds.
        Task { @MainActor in
            for controller in controllers { await controller.downloads.suspendForQuit() }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) {
        SecretPasteboard.clearOnQuit()
        AppUpdater.shared.willQuit()
        profiles?.crashReports.finish()
        PulseSiteSharing.shared.stop()
        if let profiles { profiles.saveAll(terminating: true); profiles.shutdown() }
        else { controller?.saveSession(terminating: true); controller?.downloads.shutdown() }
        #if ORIV_BENCH
        try? FileManager.default.removeItem(at: SpeedometerBenchmark.profileDirectory)
        #endif
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // AppKit counts auxiliary windows too, and a visible window may be off every display.
        switch DockReopen.decide(windows: sender.windows, screens: NSScreen.screens.map(\.frame)) {
        case .standard: return true
        case .restore(let window):
            BackgroundUIMode.restoreBrowserWindow(window)
        case .openRegular:
            guard !BackgroundUIMode.isEnabled else { return false }
            guard let profiles, profiles.showRegularWindow != nil else { return true }
            profiles.presentRegularWindow()
        }
        return false
    }
}

@MainActor enum DockReopen: Equatable {
    case standard, restore(NSWindow), openRegular

    /// A closed window stays in AppKit's list without its page, so only its scene can open it again.
    static func decide(windows: [NSWindow], screens: [NSRect]) -> DockReopen {
        var candidate: NSWindow?
        for window in windows {
            guard let id = window.identifier?.rawValue,
                  id == "browser" || id == "external-private" || id.hasPrefix("private-browser") ||
                  id == SmallWindow.identifier else { continue }
            if window.isVisible, !window.isMiniaturized, screens.contains(where: { $0.intersects(window.frame) }) {
                return .standard
            }
            if window.isVisible || window.isMiniaturized, candidate == nil || id == "browser" { candidate = window }
        }
        return candidate.map(DockReopen.restore) ?? .openRegular
    }
}
