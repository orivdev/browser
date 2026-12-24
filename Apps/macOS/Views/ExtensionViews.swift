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
            SettingsGroup("Extensions", scope: scope) {
                Text("Extensions come from other makers and add to what Oriv does. These are the ones Oriv has tested. They run only in this profile, and never in private tabs.")
                    .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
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
            Button("Add") { extensions?.add(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("\(item.access)\n\nIt’s made by \(item.maker), not Oriv. Oriv downloads version \(item.version) from GitHub and checks that it’s the one Oriv tested. Open pages may load again. A page with a video or typed text gets it when you reload it.")
        }
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: present($removing), presenting: removing) { item in
            Button("Remove", role: .destructive) {
                ExtensionPageWindow.close(item.id)
                Task { await extensions?.remove(item) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Its settings in this profile are deleted too.") }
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
                    Link(item.maker, destination: item.homepage).font(OrivType.caption).foregroundStyle(theme.accent)
                        .accessibilityLabel("\(item.name)’s website, by \(item.maker)")
                }
                Text(item.summary).font(OrivType.body)
                Text(item.access).font(OrivType.caption).foregroundStyle(theme.textSecondary)
                if case .failed(let problem) = state {
                    Text(problem).font(OrivType.caption).foregroundStyle(theme.danger)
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
        case .adding:
            HStack(spacing: OrivSpacing.small) {
                ProgressView().controlSize(.small)
                Text("Adding…").font(OrivType.body).foregroundStyle(theme.textSecondary)
            }
        case .on:
            HStack(spacing: OrivSpacing.small) {
                if extensions.hasOptions(item) {
                    Button("Options…") { extensions.openOptions(item) }.orivButton(.secondary).accessibilityLabel("\(item.name) options")
                }
                Button("Remove…") { removing = item }.orivButton(.secondary).accessibilityLabel("Remove \(item.name)")
            }
        case .failed:
            Button("Try Again") { extensions.add(item) }.orivButton(.secondary).accessibilityLabel("Try adding \(item.name) again")
        case nil:
            Button("Add…") { adding = item }.orivButton(.secondary).accessibilityLabel("Add \(item.name)")
        }
    }
}

/// An extension's own icon, or a stand-in until it's running.
struct ExtensionIcon: View {
    @Environment(\.browserTheme) private var theme
    static let large = OrivTarget.macToolbar
    static let toolbar = CGSize(width: OrivIcon.toolbar, height: OrivIcon.toolbar)
    let image: NSImage?
    let size: CGSize

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().interpolation(.high).scaledToFit() }
            else { Image(systemName: "puzzlepiece.extension").resizable().scaledToFit().foregroundStyle(theme.textSecondary) }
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
                            }
                        }
                    }
                } label: {
                    label { Image(systemName: "puzzlepiece.extension").font(OrivIcon.toolbarFont) }
                }
                .menuStyle(.button).menuIndicator(.hidden).menuOrder(.fixed)
                .help("Extensions").accessibilityLabel("Extensions")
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
    static func close(_ id: String) { open[id]?.window.close() }
    static func closeAll(of session: BrowserSession) {
        session.extensions?.available.forEach { item in
            if let shown = open[item.id], shown.session === session { shown.window.close() }
        }
    }
    private weak var session: BrowserSession?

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
        session?.addTab(url: url)
        return .cancel
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, AddressResolver.isWebURL(url) { session?.addTab(url: url) }
        return nil
    }
    func webViewDidClose(_ webView: WKWebView) { window.close() }
    func windowWillClose(_ notification: Notification) {
        page.stopLoading()
        Self.open[item.id] = nil
    }
}
