import BrowserCore
import BrowserEngine
import SwiftUI

extension View {
    func forgetSiteAlert(_ selection: Binding<BrowserSite?>, session: BrowserSession, onError: @escaping (String) -> Void) -> some View {
        let title = selection.wrappedValue.map { "Forget \($0.domain)?" } ?? "Forget This Site?"
        let isPresented = Binding(get: { selection.wrappedValue != nil }, set: { if !$0 { selection.wrappedValue = nil } })
        let message = Text("Cookies, website data, and browsing history for this site will be removed from this profile. If Sync is on, the history deletion will reach your other devices.")
        func forget(_ site: BrowserSite) -> some View {
            Button("Forget This Site", role: .destructive) {
                Task {
                    do { try await session.forgetSite(site) }
                    catch { onError(error.localizedDescription) }
                }
            }
        }
        #if os(iOS)
        // At the bottom, like every other question on iPhone before something goes. It has its own Cancel.
        return confirmationDialog(title, isPresented: isPresented, titleVisibility: .visible, presenting: selection.wrappedValue,
                                  actions: forget) { _ in message }
        #else
        return alert(title, isPresented: isPresented, presenting: selection.wrappedValue) { site in
            Button("Cancel", role: .cancel) {}
            forget(site)
        } message: { _ in message }
        #endif
    }
}

/// Shared policy controls; platform containers retain their native settings layout.
struct PrivacySettingsControls: View {
    @Environment(\.browserTheme) private var theme
    let session: BrowserSession
    var body: some View {
        SettingRow(detail: "Give new private tabs their own cookies and website data. Changes apply only to tabs you open next.") {
            Toggle("Isolate each private tab", isOn: Binding(
                get: { session.settings.privateTabIsolation.isEnabled },
                set: { session.settings.privateTabIsolation.isEnabled = $0 }
            ))
        }
        ForEach(PrivacyLayer.allCases.filter { $0 != .cookieBanners && (Self.showsYouTube || $0 != .youtubeAds) }) { layer in
            let unavailable = layer == .globalPrivacyControl && !BrowserPrivacy.supportsGPC
            let detail = if unavailable {
                OrivStrings.globalPrivacyControlUnavailable
            } else if layer == .linkCleaning {
                "Copy and Share clean links. Use Copy Original Link to keep every parameter. This switch controls navigation."
            } else {
                nil as String?
            }
            SettingRow(detail: detail) {
                Toggle(layer.title, isOn: Binding(get: { session.settings.privacy.isEnabled(layer) }, set: { session.settings.privacy.setEnabled($0, layer) }))
                    .disabled(unavailable)
            }
        }
        if Self.showsYouTube {
            Toggle("Skip ads that still start", isOn: Binding(
                get: { session.settings.privacy.skipYouTubeAds },
                set: { session.settings.privacy.skipYouTubeAds = $0 }
            )).disabled(!session.settings.privacy.isEnabled(.youtubeAds) || session.adBlocker.mode == .off)
        }
        SettingRow(detail: "Reject uses known opt-out controls and hides banners when no supported opt-out succeeds.") {
            Picker("Cookie banners", selection: Binding(
                get: { session.settings.privacy.cookieBannerMode },
                set: { session.settings.privacy.setCookieBannerMode($0) }
            )) {
                ForEach(CookieBannerMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
            }
        }
        // iPhone lists them on a screen of their own, like its other lists of sites.
        #if os(macOS)
        if !session.settings.privacy.regularExceptions.isEmpty {
            DisclosureGroup("Privacy site exceptions (\(session.settings.privacy.regularExceptions.count))") {
                ForEach(session.settings.privacy.regularExceptions.keys.sorted(), id: \.self) { host in
                    HStack {
                        Text(host).lineLimit(2)
                        Spacer()
                        Button("Reset") { Self.resetExceptions(for: host, in: session) }
                            .accessibilityLabel("Reset privacy exceptions for \(host)")
                    }
                }
            }
        }
        #endif
    }
}

extension PrivacySettingsControls {
    /// Every protection follows the profile's settings on this site again.
    static func resetExceptions(for host: String, in session: BrowserSession) {
        guard let url = URL(string: "https://" + host) else { return }
        for layer in PrivacyLayer.allCases { session.settings.privacy.setException(false, layer, for: url, isPrivate: false) }
    }

    /// The Mac shows the YouTube controls with ad blocking, which they depend on.
    #if os(macOS)
    static let showsYouTube = false
    #else
    static let showsYouTube = true
    #endif
}

/// The built-in list of streaming services where blocking is off by default.
struct ListedSitesToggle: View {
    let adBlocker: AdBlocker

    var body: some View {
        SettingRow(detail: Self.detail) {
            Toggle("Allow ads on streaming services", isOn: Binding(
                get: { adBlocker.allowsListedSites },
                set: { adBlocker.setAllowsListedSites($0) }
            )).disabled(adBlocker.mode == .off)
        }
    }

    static var detail: String {
        let names = SiteCompatibility.sites.map(\.name).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return "Keeps blocking off on \(names.count) streaming and music services, including \(names.prefix(3).joined(separator: ", ")). "
            + "Some lock accounts or stop playback when they detect blocking. Turn it back on for one site in Site Privacy."
    }
}

#if os(macOS)
/// YouTube ad controls, shown in Settings with ad blocking because they need it on.
struct YouTubeAdControls: View {
    let session: BrowserSession
    private var privacy: BrowserPrivacy { session.settings.privacy }

    var body: some View {
        let adBlockingOff = session.adBlocker.mode == .off
        SettingRow(detail: adBlockingOff ? "Turn on ad and tracker blocking to block YouTube ads." : nil) {
            Toggle(PrivacyLayer.youtubeAds.title, isOn: Binding(get: { privacy.isEnabled(.youtubeAds) },
                                                                set: { privacy.setEnabled($0, .youtubeAds) }))
                .disabled(adBlockingOff)
        }
        SettingRow(detail: "Presses YouTube’s Skip Ad button as soon as it appears.") {
            Toggle("Skip ads that still start", isOn: Binding(get: { privacy.skipYouTubeAds },
                                                              set: { privacy.skipYouTubeAds = $0 }))
                .disabled(!privacy.isEnabled(.youtubeAds) || adBlockingOff)
        }
    }
}
#endif

/// Every protection this page can have, to tell whether it was loaded with other ones.
struct SiteProtections: Equatable {
    private let mode: AdBlockingMode
    private let blocksAds: Bool
    private let layers: [Bool]

    @MainActor init(_ session: BrowserSession, _ tab: BrowserTab) {
        mode = session.adBlocker.mode
        blocksAds = session.adBlocker.isEnabled(for: tab.url, isPrivate: tab.isPrivate)
        layers = PrivacyLayer.allCases.map { session.settings.privacy.isEnabled($0, for: tab.url, isPrivate: tab.isPrivate) }
    }
}

/// Offers a reload once something the page was loaded with has changed. It never reloads by itself,
/// because that can lose text typed on the page.
struct ReloadToApplyRow: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    let tab: BrowserTab
    let reload: () -> Void

    private var message: String {
        tab.hasEditedFields ? "\(OrivStrings.reloadToApply) Text you typed on the page may be lost." : OrivStrings.reloadToApply
    }

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: OrivSpacing.small))
            : AnyLayout(HStackLayout(spacing: OrivSpacing.small))
        layout {
            Text(message).font(OrivType.caption).foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(OrivStrings.reloadPage, action: reload).orivButton(.primary).shieldKeyboardFocus()
                .accessibilityIdentifier("reloadToApply")
        }
        .onAppear { AccessibilityNotification.Announcement(message).post() }
        #if os(macOS)
        .browserGeometryMarker("reloadToApplyRow")
        #endif
    }
}

struct PrivacyShieldControls: View {
    @Environment(\.browserTheme) private var theme
    let session: BrowserSession
    let tab: BrowserTab
    #if os(macOS)
    /// What the page on screen was loaded with, as far as this panel has seen.
    @State private var loaded: SiteProtections?
    #endif
    private var privacy: BrowserPrivacy { session.settings.privacy }
    var body: some View {
        #if os(macOS)
        // The Mac shows the mode in the picker above this.
        siteName
            .onAppear { loaded = SiteProtections(session, tab) }
            .onChange(of: [tab.id.hashValue, tab.documentRevision]) { _, _ in loaded = SiteProtections(session, tab) }
        #else
        LabeledContent(OrivStrings.adAndTrackerBlocking, value: session.adBlocker.mode.rawValue)
        #endif
        Toggle("Block ads and trackers on this site", isOn: Binding(
            get: { session.adBlocker.isEnabled(for: tab.url, isPrivate: tab.isPrivate) },
            set: { session.adBlocker.setException(!$0, for: tab.url, isPrivate: tab.isPrivate) }
        )).disabled(session.adBlocker.mode == .off).shieldKeyboardFocus()
        if session.adBlocker.mode != .off, let site = session.adBlocker.listedSiteDefault(for: tab.url, isPrivate: tab.isPrivate) {
            note(site.note)
        }
        ForEach(PrivacyLayer.allCases.filter { $0 != .youtubeAds || YouTubeProtection.supports(tab.url) }) { layer in
            Toggle(layer.title, isOn: Binding(
                get: { privacy.isEnabled(layer, for: tab.url, isPrivate: tab.isPrivate) && (layer != .globalPrivacyControl || BrowserPrivacy.supportsGPC) && (layer != .youtubeAds || session.adBlocker.isEnabled(for: tab.url, isPrivate: tab.isPrivate)) },
                set: { privacy.setException(!$0, layer, for: tab.url, isPrivate: tab.isPrivate) }
            )).disabled(!privacy.isEnabled(layer) || layer == .globalPrivacyControl && !BrowserPrivacy.supportsGPC
                        || layer == .youtubeAds && !session.adBlocker.isEnabled(for: tab.url, isPrivate: tab.isPrivate))
                .shieldKeyboardFocus()
        }
        if !BrowserPrivacy.supportsGPC { note(OrivStrings.globalPrivacyControlUnavailable) }
        if let url = tab.url, HTTPSUpgradePolicy.isExempt(url) { note("Oriv allows HTTP for this local or network sign-in address.") }
        if privacy.isEnabled(.cookieBanners, for: tab.url, isPrivate: tab.isPrivate) {
            LabeledContent("Cookie banners", value: tab.cookieBannerResult ?? privacy.cookieBannerMode.rawValue)
                .task(id: "\(tab.documentRevision) \(tab.isLoading)") {
                    // Banners often arrive a moment after the page.
                    for delay in [0, 1, 2] {
                        do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                        await tab.checkCookieBanner()
                    }
                }
        }
        HiddenItemsRow(session: session, tab: tab)
        if tab.isPrivate { Label("Exceptions last only for this private session.", systemImage: "eyeglasses").font(OrivType.caption) }
        #if os(macOS)
        if let loaded, loaded != SiteProtections(session, tab) {
            ReloadToApplyRow(tab: tab) {
                tab.reload()
                self.loaded = SiteProtections(session, tab)
            }
        }
        Divider()
        turnOff.orivButton(.secondary).shieldKeyboardFocus()
        Button(OrivStrings.resetSiteProtections) {
            session.adBlocker.resetSite(tab.url, isPrivate: tab.isPrivate)
            for layer in PrivacyLayer.allCases { privacy.setException(false, layer, for: tab.url, isPrivate: tab.isPrivate) }
        }.orivButton(.secondary).shieldKeyboardFocus()
        #else
        turnOff
        #endif
    }

    private var turnOff: some View {
        Button(OrivStrings.turnOffProtections) {
            session.adBlocker.setException(true, for: tab.url, isPrivate: tab.isPrivate)
            for layer in PrivacyLayer.allCases { privacy.setException(true, layer, for: tab.url, isPrivate: tab.isPrivate) }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(OrivType.caption).foregroundStyle(theme.textSecondary).fixedSize(horizontal: false, vertical: true)
    }

    #if os(macOS)
    private var siteName: some View {
        Text(tab.hostname).font(OrivType.headline).textSelection(.enabled)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tab.hostname)
            .accessibilityAddTraits(.isHeader)
    }
    #endif
}

private extension View {
    @ViewBuilder func shieldKeyboardFocus() -> some View {
        #if os(macOS)
        focusable()
        #else
        self
        #endif
    }
}

struct PrivacyAcknowledgements: View {
    private static let title = "Privacy acknowledgments"
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        #if os(macOS)
        OrivSheet(title: Self.title, height: 600) {
            acknowledgmentText
        } actions: {
            OrivSheetDone { dismiss() }
        }
        #else
        NavigationStack {
            acknowledgmentText.padding(OrivSpacing.large)
                .navigationTitle(Self.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #endif
    }

    private var acknowledgmentText: some View {
        ScrollView {
            Text(BundledPrivacyRules.acknowledgements).font(OrivType.body).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct HTTPFallbackView: View {
    let tab: BrowserTab
    var body: some View {
        Color.clear
            .alert("This site doesn’t support a secure connection",
                   isPresented:Binding(get:{ tab.httpWarningURL != nil },set:{ _ in }),
                   presenting:tab.httpWarningURL) { destination in
                Button("Go Back",role:.cancel) { tab.cancelHTTPFallback() }
                Button("Continue to HTTP") { tab.continueToHTTP(destination) }
            } message: { destination in
                Text("\(destination.host ?? "")\n\nContinuing uses unencrypted HTTP. Your choice is remembered for this exact host in this profile; private choices last only for this session.")
            }
    }
}
