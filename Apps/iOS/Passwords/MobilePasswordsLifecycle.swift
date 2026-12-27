import BrowserEngine
import OrivVault
import SwiftUI
import UIKit

/// Starts Oriv Passwords with the app, keeps every tab's form script in step with the switch,
/// and shows a new recovery key over whatever is on screen.
struct MobilePasswordsLifecycle: ViewModifier {
    @Environment(\.scenePhase) private var phase
    let profiles: MobileProfiles
    @State private var started = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard !started else { return }
                started = true
                MobilePasswordAssistant.shared.install()
                MobileRecoveryKeyPresenter.shared.appearance = { [weak profiles] in profiles?.current.appearance ?? .system }
                MobileRecoveryKeyPresenter.shared.start()
                OrivPasswords.shared.launch()
                PasswordsCodeScan.currentPage = { [weak profiles] in profiles?.current.session.selectedTab?.webViewIfLoaded }
            }
            .onReceive(NotificationCenter.default.publisher(for: OrivPasswords.enabledDidChange)) { _ in
                if !OrivPasswords.shared.isEnabled { MobilePasswordAssistant.shared.hide() }
                for controller in profiles.openControllers {
                    for tab in controller.session.tabs { tab.updatePasswordForms() }
                }
            }
            .onChange(of: phase) { _, phase in
                if phase == .active, OrivPasswords.shared.isReady { OrivPasswords.shared.appDidBecomeActive() }
                // Anything open in Passwords locks as soon as Oriv leaves the screen.
                if phase == .background { OrivPasswords.shared.lockWindow() }
            }
    }
}

/// Presents a new recovery key full screen, above any sheet, and keeps it until the person
/// confirms they saved it. It stays up when Oriv goes to the background.
@MainActor final class MobileRecoveryKeyPresenter {
    static let shared = MobileRecoveryKeyPresenter(passwords: .shared)
    private let passwords: OrivPasswords
    private weak var controller: UIViewController?
    private var shown: RecoveryKey?
    private var retry: Task<Void, Never>?
    var appearance: () -> BrowserAppearance = { .system }

    init(passwords: OrivPasswords) { self.passwords = passwords }

    func start() { observe() }

    private func observe() {
        withObservationTracking { _ = passwords.newRecoveryKey } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        update()
    }

    private func update() {
        retry?.cancel()
        guard let key = passwords.newRecoveryKey else {
            controller?.dismiss(animated: true)
            controller = nil; shown = nil
            return
        }
        if let controller {
            guard shown != key else { return }
            // Once that one is away, this runs again.
            if controller.isBeingPresented { tryAgainSoon() } else { controller.dismiss(animated: true) }
            return
        }
        // A sheet that's opening can't present yet; try again shortly.
        guard let presenter = MobileWebDelegate.presenter, !presenter.isBeingPresented, !presenter.isBeingDismissed else {
            tryAgainSoon()
            return
        }
        let view = MobileRecoveryKeyView(recoveryKey: key.displayString, confirm: { [passwords] in await passwords.confirm(key) }, close: { [passwords] in passwords.closeRecoveryKey(key) })
            .browserAppearance(appearance())
        let hosting = Screen(rootView: AnyView(view))
        // What lies under it can close with its page and take it along. Only the person's own answer ends it.
        hosting.wentAway = { [weak self] in self?.controller = nil; self?.update() }
        hosting.modalPresentationStyle = .fullScreen
        hosting.isModalInPresentation = true
        presenter.present(hosting, animated: true)
        controller = hosting; shown = key
    }

    private func tryAgainSoon() {
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { self?.update() }
        }
    }

    private final class Screen: UIHostingController<AnyView> {
        var wentAway: () -> Void = {}
        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            if presentingViewController == nil { wentAway() }
        }
    }
}
