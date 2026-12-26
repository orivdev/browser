import AppKit
import BrowserCore
import BrowserEngine
import SwiftUI
import WebKit

/// Settings → Extensions: the tested list, for the profile in front.
struct ExtensionSettings: View {
    @Environment(\.browserTheme) private var theme
    let extensions: BrowserExtensions?
    let scope: String
    @State private var adding: ListedExtension?
    @State private var removing: ListedExtension?

    var body: some View {
        SettingsForm {
            // A private window's pane says only that it has none.
            SettingsGroup("Extensions", scope: scope, detail: extensions == nil ? nil
                : "Extensions come from other makers and add to what Oriv does. These are the ones Oriv has tested. They run only in this profile, and never in private tabs.") {
                if let extensions {
                    ForEach(extensions.available) { item in
                        row(item, extensions)
                    }
                } else {
                    Text("Private windows don’t use extensions.").font(OrivType.body)
                }
            }
        }
        .confirmationDialog("Add \(adding?.name ?? "")?", isPresented: present($adding), presenting: adding) { item in
            Button("Allow and Add") { extensions?.add(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("\(item.access)\n\nIt’s made by \(item.maker), not Oriv. Oriv downloads version \(item.version) from GitHub and checks that it’s the one Oriv tested. Reload the pages you have open to use it there.")
        }
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: present($removing), presenting: removing) { item in
            Button("Remove", role: .destructive) {
                ExtensionPageWindow.close(item.id)
                Task { await extensions?.remove(item) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Its settings in this profile are deleted too. Pages you have open keep it until you reload them.") }
    }

    private func present(_ item: Binding<ListedExtension?>) -> Binding<Bool> {
        Binding { item.wrappedValue != nil } set: { if !$0 { item.wrappedValue = nil } }
    }

    private func row(_ item: ListedExtension, _ extensions: BrowserExtensions) -> some View {
        let state = extensions.states[item.id]
        return HStack(alignment: .top, spacing: OrivSpacing.medium) {
            ExtensionIcon(image: extensions.action(for: item)?.icon(for: ExtensionIcon.large), size: ExtensionIcon.large)
            VStack(alignment: .leading, spacing: OrivSpacing.xs) {
                HStack(alignment: .firstTextBaseline, spacing: OrivSpacing.small) {
                    Text(item.name).font(OrivType.headline)
                    Link(destination: item.homepage) { Text("by \(Text(item.maker).underline())") }
                        .font(OrivType.caption).foregroundStyle(theme.textSecondary).help(item.homepage.absoluteString)
                        .accessibilityLabel("\(item.name)’s website, by \(item.maker)")
                }
                Text(item.summary).font(OrivType.body)
                Text(item.access).font(OrivType.detail).foregroundStyle(theme.textSecondary)
                switch state {
                case .failed(let problem), .notRemoved(let problem): note(problem, tone: .danger)
                case .review: note("Oriv has a new version of this. It’s off until you agree to what it can see.", tone: .warning)
                case .on where extensions.added.contains(item.id): Text("Reload the pages you have open to use it there.").font(OrivType.detail)
                default: EmptyView()
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            controls(item, state, extensions)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("extension-\(item.id)")
    }

    @ViewBuilder private func controls(_ item: ListedExtension, _ state: BrowserExtensions.State?, _ extensions: BrowserExtensions) -> some View {
        switch state {
        case .adding, .removing:
            Button(state == .adding ? "Adding…" : "Removing…") {}.orivButton(.secondary, busy: true)
                .accessibilityLabel(state == .adding ? "Adding \(item.name)" : "Removing \(item.name)")
        case .on:
            HStack(spacing: OrivSpacing.small) {
                if extensions.hasOptions(item) {
                    Button("Options…") { extensions.openOptions(item) }.orivButton(.secondary).accessibilityLabel("\(item.name) options")
                }
                removeButton(item)
            }
        case .failed:
            HStack(spacing: OrivSpacing.small) {
                Button(OrivStrings.tryAgain) { extensions.add(item) }.orivButton(.secondary).accessibilityLabel("Try adding \(item.name) again")
                removeButton(item)
            }
        case .notRemoved:
            Button(OrivStrings.tryAgain) { Task { await extensions.remove(item) } }.orivButton(.secondary).accessibilityLabel("Try removing \(item.name) again")
        case .review:
            HStack(spacing: OrivSpacing.small) {
                Button("Review…") { adding = item }.orivButton(.secondary).accessibilityLabel("Review \(item.name)")
                removeButton(item)
            }
        case nil:
            Button("Add…") { adding = item }.orivButton(.secondary).accessibilityLabel("Add \(item.name)")
        }
    }

    /// Amber asks for a look. Red is only for a failure.
    @ViewBuilder private func note(_ text: String, tone: OrivBannerTone) -> some View {
        if tone == .danger { OrivErrorLabel(text) } else {
            Label { Text(text).foregroundStyle(theme.text) } icon: {
                Image(systemName: tone.symbol).foregroundStyle(tone.ink(in: theme)).accessibilityHidden(true)
            }
            .font(OrivType.caption).accessibilityElement(children: .combine)
        }
    }

    private func removeButton(_ item: ListedExtension) -> some View {
        Button("Remove…", role: .destructive) { removing = item }.orivButton(.destructive).accessibilityLabel("Remove \(item.name)")
    }
}

/// An extension's own icon, or a stand-in until it's running.
struct ExtensionIcon: View {
    @Environment(\.browserTheme) private var theme
    static let large = OrivTarget.macToolbar
    static let toolbar = CGSize(width: OrivIcon.rail, height: OrivIcon.rail)
    let image: NSImage?
    let size: CGSize

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().interpolation(.high).scaledToFit() }
            else { Image(systemName: "puzzlepiece.extension").font(.system(size: OrivIcon.rail)).foregroundStyle(theme.textSecondary) }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
    }
}

/// One toolbar button for a profile's extensions: the extension itself when there's one, a menu when there are more.
struct ExtensionsButton: View {
    let extensions: BrowserExtensions
    let window: () -> NSWindow?
    @State private var anchor = ExtensionAnchor.Box()

    var body: some View {
        let active = extensions.active
        Group {
            if let only = active.first, active.count == 1 {
                Button { extensions.perform(only) } label: {
                    label { ExtensionIcon(image: extensions.action(for: only)?.icon(for: ExtensionIcon.toolbar), size: ExtensionIcon.toolbar) }
                }
                .help(only.name).accessibilityLabel(only.name)
            } else {
                Menu {
                    ForEach(active) { item in
                        Button { extensions.perform(item) } label: {
                            Label {
                                Text(item.name)
                            } icon: {
                                if let icon = extensions.action(for: item)?.icon(for: ExtensionIcon.toolbar) { Image(nsImage: icon) }
                                else { Image(systemName: "puzzlepiece.extension") }
                            }
                        }
                    }
                } label: {
                    label { Image(systemName: "puzzlepiece.extension").font(OrivIcon.toolbarFont) }
                }
                .menuStyle(.button).menuIndicator(.hidden).menuOrder(.fixed)
                .help("Extensions").accessibilityLabel("Extensions").accessibilityHint("Shows the extensions that are on")
            }
        }
        .buttonStyle(ToolbarButtonStyle())
        .accessibilityIdentifier("extensionsButton")
        .background(ExtensionAnchor(box: anchor))
        .browserGeometryMarker("browserExtensionsGeometry")
        .onAppear(perform: attach)
        .onChange(of: ObjectIdentifier(extensions)) { attach() }
    }

    private func label(@ViewBuilder _ content: () -> some View) -> some View {
        content().frame(width: OrivTarget.macToolbar.width, height: OrivTarget.macToolbar.height)
    }

    private func attach() {
        extensions.windowProvider = window
        extensions.presentPopup = { [weak anchor] _, action in
            guard let view = anchor?.view, view.window != nil, let popover = action.popupPopover else { return false }
            if !BackgroundUIMode.isEnabled { popover.show(relativeTo: view.bounds, of: view, preferredEdge: .minY) }
            return true
        }
    }
}

/// Where AppKit hangs an extension's pop-up. Clicks pass through to the button.
private struct ExtensionAnchor: NSViewRepresentable {
    @MainActor final class Box { weak var view: NSView? }
    let box: Box

    func makeNSView(context: Context) -> NSView {
        let view = PassiveView()
        box.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { box.view = view }

    private final class PassiveView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// An extension's own page, such as its options, in a window of its own. It has no address bar,
/// and links to websites open in the browser.
@MainActor final class ExtensionPageWindow: NSObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    private(set) static var open: [String: ExtensionPageWindow] = [:]
    let window: NSWindow
    private let item: ListedExtension
    private let page: WKWebView

    static func show(_ item: ListedExtension, url: URL, configuration: WKWebViewConfiguration, session: BrowserSession) {
        // Another profile's copy of the same extension has its own settings.
        if let other = open[item.id], other.page.configuration.webExtensionController !== configuration.webExtensionController { other.window.close() }
        let shown = open[item.id] ?? ExtensionPageWindow(item, configuration, session)
        open[item.id] = shown
        if shown.page.url != url { shown.page.load(URLRequest(url: url)) }
        BackgroundUIMode.show(shown.window, key: true)
    }
    /// Its pages go with it when an extension is removed or its profile closes.
    static func isKey(_ item: ListedExtension, of session: BrowserSession?) -> Bool {
        open[item.id].map { $0.session === session && $0.isInFront($0.window) } == true
    }
    static func close(_ id: String) { open[id]?.window.close() }
    static func closeAll(of session: BrowserSession) {
        session.extensions?.available.forEach { item in
            if let shown = open[item.id], shown.session === session { shown.window.close() }
        }
    }
    private weak var session: BrowserSession?
    /// Test windows are never in front.
    var isInFront: (NSWindow) -> Bool = { $0.isKeyWindow }

    private init(_ item: ListedExtension, _ configuration: WKWebViewConfiguration, _ session: BrowserSession) {
        self.item = item
        self.session = session
        // oriv:raw-metric Wide enough for the options pages of the listed extensions.
        let size = NSRect(x: 0, y: 0, width: 860, height: 680)
        page = WKWebView(frame: size, configuration: configuration)
        window = BackgroundUIMode.Window(contentRect: size, styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        page.navigationDelegate = self
        page.uiDelegate = self
        window.title = item.name
        window.isReleasedWhenClosed = false
        window.contentView = page
        window.delegate = self
        window.center()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame != false, let url = action.request.url, AddressResolver.isWebURL(url) else { return .allow }
        openTab(url)
        return .cancel
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, AddressResolver.isWebURL(url) { openTab(url) }
        return nil
    }
    /// Only from the window in front: a page left open behind the browser can't bring up tabs.
    private func openTab(_ url: URL) {
        guard let session, session.isProfileActive, isInFront(window) else { return }
        session.addTab(url: url)
    }
    func webViewDidClose(_ webView: WKWebView) { window.close() }
    func windowWillClose(_ notification: Notification) {
        page.stopLoading()
        Self.open[item.id] = nil
    }
}
