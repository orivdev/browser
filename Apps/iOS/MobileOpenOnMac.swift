import BrowserCore
import BrowserEngine
import SwiftUI
import UIKit

/// Where a page can be sent, or why it can't. Every “Open on Mac” menu asks this, so they all say the same.
enum MobileSendDestinations {
    case devices(ContinuityPage, [ContinuityDevice])
    case setUpSync
    case unavailable(String)

    @MainActor init(url: URL?, title: String, isPrivate: Bool, controller: MobileController, profiles: MobileProfiles?) {
        if isPrivate || controller.session.isExternalPrivate { self = .unavailable("Not available in private browsing"); return }
        guard let profiles else { self = .unavailable(Self.notReady); return }
        let sync = profiles.continuity
        guard let profile = profiles.profiles.first(where: { $0.id == controller.profileID }),
              let page = ContinuityPage(url: url, title: title, profile: profile, isPrivate: false) else {
            self = .unavailable("This page can’t be sent"); return
        }
        if sync.isConfigured, !sync.state.enabled { self = .setUpSync }
        else if sync.canSendPage { self = .devices(page, sync.otherDevices) }
        else if sync.isConfigured, sync.otherDevices.isEmpty { self = .unavailable("No other devices yet") }
        else { self = .unavailable(Self.notReady) }
    }

    private static let notReady = "Sync isn’t ready"

    static let title = "Open on Mac"
    static let symbol = "paperplane"

    /// For the UIKit menus of links, tab cards and the address.
    @MainActor func menu(controller: MobileController, profiles: MobileProfiles?, isCurrent: @escaping () -> Bool = { true }) -> UIMenu {
        let children: [UIMenuElement] = switch self {
        case .devices(let page, let devices):
            devices.map { device in
                UIAction(title: device.name, image: UIImage(systemName: "laptopcomputer")) { _ in
                    if isCurrent() { profiles?.continuity.sendPage(page, to: device.id) }
                }
            }
        case .setUpSync:
            [UIAction(title: OrivStrings.setupSync, image: UIImage(systemName: "gearshape")) { _ in controller.sheet = .sync }]
        case .unavailable(let reason):
            [UIAction(title: reason, attributes: .disabled) { _ in }]
        }
        return UIMenu(title: Self.title, image: UIImage(systemName: Self.symbol), children: children)
    }
}

/// The page menu's version. The menu always opens, because a gray one couldn't say why.
struct MobileSendTabMenu: View {
    let controller: MobileController
    let profiles: MobileProfiles
    let tab: BrowserTab

    var body: some View {
        Menu(MobileSendDestinations.title, systemImage: MobileSendDestinations.symbol) {
            switch MobileSendDestinations(url: tab.url, title: tab.title, isPrivate: tab.isPrivate, controller: controller, profiles: profiles) {
            case .devices(let page, let devices):
                ForEach(devices) { device in
                    Button(device.name, systemImage: "laptopcomputer") { profiles.continuity.sendPage(page, to: device.id) }
                }
            case .setUpSync:
                Button(OrivStrings.setupSync, systemImage: "gearshape") { controller.sheet = .sync }
            case .unavailable(let reason):
                Text(reason)
            }
        }
    }
}
