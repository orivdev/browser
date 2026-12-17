import Foundation
import OrivVault

/// Where Oriv Passwords keeps its files and this device's key.
///
/// Signed builds share both with Oriv's AutoFill extension: the files in the app group container,
/// the key in a shared keychain group. Builds without those entitlements, such as local Debug
/// builds, keep the app's own container and keychain group.
struct PasswordsLocation {
    let directory: URL
    let keychain: DeviceVaultKeychain
    let isShared: Bool
    /// Settings shared with the AutoFill extension, in the app group. Nil when not shared.
    var sharedDefaults: UserDefaults? = nil

    /// Whether Oriv Passwords is on. The extension fills nothing while it's off.
    static let enabledKey = "OrivPasswordsEnabled"

    static let groupKey = "OrivPasswordsGroup"
    static let keychainGroupKey = "OrivPasswordsKeychainGroup"
    static let sharedService = "dev.oriv.vault"

    /// For the app: moves a vault kept in the app's own storage into the shared place first.
    /// If the key can't move, everything stays where it was.
    static func resolve(bundle: Bundle = .main) -> PasswordsLocation {
        let own = own(bundle: bundle)
        guard let shared = shared(bundle: bundle) else { return own }
        let report = VaultRelocation.run(legacyDirectory: own.directory, sharedDirectory: shared.directory,
                                         legacyKeychain: own.keychain, sharedKeychain: shared.keychain)
        if !report.failures.isEmpty, (try? own.keychain.load()) != nil { return own }
        return shared
    }

    /// The Items folder inside a vault directory, as `OrivPasswords` lays it out.
    var items: URL { directory.appendingPathComponent("Items", isDirectory: true) }

    /// Where the AutoFill extension leaves passkeys it creates, sealed with the vault key. Oriv
    /// takes them into the vault and syncs them; the extension never writes to Items.
    var inbox: URL { Self.inbox(in: directory) }
    static func inbox(in directory: URL) -> URL { directory.appendingPathComponent("Inbox", isDirectory: true) }

    /// Posted (as a Darwin notification) when the extension leaves something in the inbox.
    static func inboxNotification(bundle: Bundle = .main) -> String? {
        value(groupKey, in: bundle).map { "\($0).inbox" }
    }

    /// The shared place, or nil when this build has no app group or keychain group.
    static func shared(bundle: Bundle = .main) -> PasswordsLocation? {
        guard let group = value(groupKey, in: bundle), let keychainGroup = value(keychainGroupKey, in: bundle),
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        return PasswordsLocation(
            directory: container.appendingPathComponent("Library/Application Support/Oriv Passwords", isDirectory: true),
            keychain: DeviceVaultKeychain(service: sharedService, accessGroup: keychainGroup), isShared: true,
            sharedDefaults: UserDefaults(suiteName: group))
    }

    /// The app's own storage, used before 3a and by builds that can't share.
    static func own(bundle: Bundle = .main) -> PasswordsLocation {
        PasswordsLocation(
            directory: URL.applicationSupportDirectory.appendingPathComponent("PersonalBrowser/Passwords", isDirectory: true),
            keychain: DeviceVaultKeychain(service: "\(sharedService).\(bundle.bundleIdentifier ?? "oriv")"), isShared: false)
    }

    private static func value(_ key: String, in bundle: Bundle) -> String? {
        guard let value = bundle.object(forInfoDictionaryKey: key) as? String,
              !value.isEmpty, !value.contains("$(") else { return nil }
        return value
    }
}
