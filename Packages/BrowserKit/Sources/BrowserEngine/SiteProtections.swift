import BrowserCore
import Foundation

/// Everything a page takes over only while it loads: its protections, and whether it may open
/// pop-ups by itself. Two of them tell whether a reload would change anything.
public struct SiteProtections: Equatable, Sendable {
    private let mode: AdBlockingMode
    private let blocksAds: Bool
    private let layers: [Bool]
    private let automaticPopups: Bool

    @MainActor init(settings: BrowserSettings, adBlocker: AdBlocker, url: URL?, isPrivate: Bool) {
        mode = adBlocker.mode
        blocksAds = adBlocker.isEnabled(for: url, isPrivate: isPrivate)
        layers = PrivacyLayer.allCases.map { settings.privacy.isEnabled($0, for: url, isPrivate: isPrivate) }
        automaticPopups = settings.rule(for: url, isPrivate: isPrivate).allowsAutomaticPopups
    }
}

extension BrowserTab {
    func protections(for url: URL?) -> SiteProtections? {
        guard let settings, let adBlocker else { return nil }
        return SiteProtections(settings: settings, adBlocker: adBlocker, url: url, isPrivate: isPrivate)
    }

    /// Something the page on screen was loaded with has changed since. It stays true however often
    /// Site Privacy is closed and opened, until another document arrives or the change is undone.
    public var needsReloadToApply: Bool {
        guard let loadedProtections else { return false }
        return loadedProtections.protections != protections(for: loadedProtections.url)
    }
}
