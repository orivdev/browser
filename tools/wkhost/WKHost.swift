import AppKit
import WebKit

private struct Frame {
    let x: CGFloat
    let y: CGFloat
    let width: CGFloat
    let height: CGFloat

    init?(_ raw: String) {
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",", omittingEmptySubsequences: false)
        let values = parts.compactMap { Double($0) }
        guard parts.count == 4, values.count == 4, values.allSatisfy(\.isFinite),
              values[2] > 0, values[3] > 0 else { return nil }
        (x, y, width, height) = (CGFloat(values[0]), CGFloat(values[1]), CGFloat(values[2]), CGFloat(values[3]))
    }

    @MainActor var cocoa: NSRect {
        let screen = NSScreen.screens.first?.frame ?? .zero
        return NSRect(x: screen.minX + x, y: screen.maxY - y - height, width: width, height: height)
    }
}

private struct Options {
    var ephemeral = false
    var showVersion = false
    var resetProfile = false
    var frame: Frame?
    var controlDirectory: URL?
    var urls: [URL] = []

    struct InvalidArgument: Error { let argument: String }

    init(_ arguments: [String]) throws {
        var arguments = arguments.dropFirst().makeIterator()
        while let argument = arguments.next() {
            switch argument {
            case "--ephemeral": ephemeral = true
            case "--version": showVersion = true
            case "--reset-profile": resetProfile = true
            case "--frame":
                guard let raw = arguments.next(), let frame = Frame(raw) else { throw InvalidArgument(argument: argument) }
                self.frame = frame
            case "--control-dir":
                guard let path = arguments.next(), !path.isEmpty else { throw InvalidArgument(argument: argument) }
                controlDirectory = URL(fileURLWithPath: path, isDirectory: true)
            default:
                guard let url = URL(string: argument), url.scheme != nil else { throw InvalidArgument(argument: argument) }
                urls.append(url)
            }
        }
    }
}

private final class HostWindow: NSWindow {
    let webView: WKWebView
    private(set) var requestedURL: URL?

    init(configuration: WKWebViewConfiguration, frame: NSRect?) {
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        tabbingMode = .preferred
        title = "WKHost"
        contentView = webView
        if let frame { setFrame(frame, display: false) } else { center() }
    }

    func load(_ url: URL) {
        requestedURL = url
        title = url.host ?? url.absoluteString
        if url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: url))
        }
    }
}

@MainActor private final class Host: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let options: Options
    private lazy var dataStore: WKWebsiteDataStore = options.ephemeral ? .nonPersistent() : .default()
    private var windows: [HostWindow] = []
    private var pendingURLs: [URL]
    private var ready = false
    private var signals: [any DispatchSourceSignal] = []
    private var front: HostWindow? { (NSApp.keyWindow as? HostWindow) ?? windows.last }

    init(options: Options) {
        self.options = options
        pendingURLs = options.urls
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        listen(for: SIGTERM) { NSApp.terminate(nil) }
        if options.resetProfile {
            WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {
                NSApp.terminate(nil)
            }
            return
        }
        if options.controlDirectory != nil {
            listen(for: SIGUSR1) { [weak self] in self?.placeWindow() }
        }
        ready = true
        if pendingURLs.isEmpty { show(makeWindow()) } else { open(pendingURLs) }
        pendingURLs.removeAll()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if options.resetProfile { return }
        if ready { open(urls) } else { pendingURLs += urls }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func windowWillClose(_ notification: Notification) {
        windows.removeAll { $0 === notification.object as? NSWindow }
    }

    private func open(_ urls: [URL]) {
        for url in urls {
            let window: HostWindow
            if windows.count == 1, let first = windows.first, first.requestedURL == nil {
                window = first
            } else {
                window = makeWindow()
            }
            window.load(url)
            show(window)
        }
    }

    private func makeWindow() -> HostWindow {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        let previous = front
        let window = HostWindow(configuration: configuration, frame: previous?.frame ?? options.frame?.cocoa)
        window.delegate = self
        windows.append(window)
        previous?.addTabbedWindow(window, ordered: .above)
        return window
    }

    private func show(_ window: HostWindow) {
        window.tabGroup?.selectedWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        writeState(front: window)
    }

    private func listen(for number: Int32, action: @escaping @MainActor @Sendable () -> Void) {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { action() } }
        source.resume()
        signals.append(source)
    }

    private func placeWindow() {
        guard let directory = options.controlDirectory, let front,
              let raw = try? String(contentsOf: directory.appendingPathComponent("frame"), encoding: .utf8),
              let frame = Frame(raw) else { return }
        front.setFrame(frame.cocoa, display: true)
        writeState(front: front)
    }

    private func writeState(front: HostWindow) {
        guard let directory = options.controlDirectory else { return }
        let groups = Set(windows.map { $0.tabGroup.map(ObjectIdentifier.init) ?? ObjectIdentifier($0) })
        let selected = (front.tabGroup?.selectedWindow as? HostWindow) ?? front
        let frame = selected.frame
        let state: [String: Any] = [
            "windows": groups.count,
            "tabs": front.tabGroup?.windows.count ?? 1,
            "selected": selected.requestedURL?.absoluteString ?? "about:blank",
            "frame": [frame.minX, frame.minY, frame.width, frame.height]
        ]
        do {
            let data = try JSONSerialization.data(withJSONObject: state)
            try data.write(to: directory.appendingPathComponent("state.json"), options: .atomic)
        } catch {
            FileHandle.standardError.write(Data("WKHost could not write its window state: \(error)\n".utf8))
        }
    }
}

@main
struct WKHost {
    @MainActor static func main() {
        do {
            let options = try Options(CommandLine.arguments)
            if options.showVersion {
                print(Bundle(for: WKWebView.self).object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown")
                return
            }
            let app = NSApplication.shared
            app.setActivationPolicy(options.resetProfile ? .prohibited : .regular)
            NSWindow.allowsAutomaticWindowTabbing = false // Add tabs explicitly, independent of system preferences.
            let host = Host(options: options)
            app.delegate = host
            withExtendedLifetime(host) { app.run() }
        } catch {
            let argument = (error as? Options.InvalidArgument)?.argument ?? ""
            FileHandle.standardError.write(Data("WKHost: invalid argument \(argument)\n".utf8))
            exit(2)
        }
    }
}
