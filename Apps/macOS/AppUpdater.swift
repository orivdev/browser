import BrowserEngine
import Observation
import Sparkle
import SwiftUI

/// Sparkle updates for the Developer ID public beta. Builds without a feed URL
/// (development, tests, ad-hoc packages) never create an updater or contact oriv.dev.
///
/// Like other browsers, Oriv checks about once a day and downloads a new version in the
/// background (`SUEnableAutomaticChecks` and `SUAutomaticallyUpdate` in Info.plist). The update
/// installs when Oriv quits, or straight away from "Relaunch to Update". Both preferences stay
/// the user's to turn off in Settings, and a choice made in an earlier version is kept.
@MainActor @Observable final class AppUpdater: NSObject {
    static let shared = AppUpdater()

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    private(set) var canCheckForUpdates = false
    /// The version downloaded and waiting to install, if any.
    private(set) var readyVersion: String?
    @ObservationIgnored private var installNow: (() -> Void)?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    var isAvailable: Bool { controller != nil }

    private override init() {
        super.init()
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? ""
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        guard !feed.isEmpty, !key.isEmpty, !SessionFactory.isTesting else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        let updater = controller.updater
        automaticallyChecks = updater.automaticallyChecksForUpdates
        automaticallyInstalls = updater.automaticallyDownloadsUpdates
        observations = [
            updater.observe(\.automaticallyChecksForUpdates, options: [.new]) { [weak self] updater, _ in
                let value = updater.automaticallyChecksForUpdates
                Task { @MainActor in if self?.automaticallyChecks != value { self?.automaticallyChecks = value } }
            },
            updater.observe(\.automaticallyDownloadsUpdates, options: [.new]) { [weak self] updater, _ in
                let value = updater.automaticallyDownloadsUpdates
                Task { @MainActor in if self?.automaticallyInstalls != value { self?.automaticallyInstalls = value } }
            },
            updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
                let value = updater.canCheckForUpdates
                Task { @MainActor in self?.canCheckForUpdates = value }
            },
        ]
    }

    func checkForUpdates() { controller?.checkForUpdates(nil) }

    /// Mirrors Sparkle's own preference, which starts from Info.plist (on) until the user changes it.
    var automaticallyChecks = false {
        didSet {
            guard let updater = controller?.updater, updater.automaticallyChecksForUpdates != automaticallyChecks else { return }
            updater.automaticallyChecksForUpdates = automaticallyChecks
        }
    }

    /// Download updates in the background and install them on quit, instead of asking first.
    var automaticallyInstalls = false {
        didSet {
            guard let updater = controller?.updater, updater.automaticallyDownloadsUpdates != automaticallyInstalls else { return }
            updater.automaticallyDownloadsUpdates = automaticallyInstalls
        }
    }

    /// Sparkle has an update downloaded and will install it when Oriv quits.
    func updateReady(version: String, install: @escaping () -> Void) {
        readyVersion = version
        installNow = install
    }

    /// Installs the downloaded update and reopens Oriv with every tab, as Chrome and Safari do.
    func relaunchToUpdate() {
        guard let installNow else { return }
        UpdateRelaunch.mark()
        installNow()
    }

    #if DEBUG
    func resetForTesting() { readyVersion = nil; installNow = nil }
    #endif
}

extension AppUpdater: SPUUpdaterDelegate {
    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                             immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        let version = item.displayVersionString
        nonisolated(unsafe) let install = immediateInstallHandler
        MainActor.assumeIsolated { updateReady(version: version, install: install) }
        return true
    }
}

/// The Oriv menu: "Check for Updates…" in builds that can update, and "Relaunch to Update"
/// once a new version is downloaded.
struct CheckForUpdatesCommand: Commands {
    @State private var updater = AppUpdater.shared

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if updater.isAvailable {
                if let version = updater.readyVersion {
                    Button("Relaunch to Update to Oriv \(version)") { updater.relaunchToUpdate() }
                } else {
                    Button("Check for Updates…") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                }
            }
        }
    }
}
