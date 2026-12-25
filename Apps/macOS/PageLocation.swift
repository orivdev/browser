import AppKit
import CoreLocation
import WebKit

/// Where a page's position comes from. Tests supply their own, so they never ask macOS.
@MainActor protocol LocationSource: AnyObject {
    var onPosition: ((CLLocation) -> Void)? { get set }
    var onFailure: (() -> Void)? { get set }
    /// macOS, or the person, has turned location off for Oriv.
    var isRefused: Bool { get }
    func start()
    func stop()
    func setHighAccuracy(_ on: Bool)
}

/// Gives pages their position once someone allows it. WebKit asks through `MacWebUIDelegate` first, but
/// on the Mac it leaves finding the position to the app. Without a provider, an allowed page only times out.
@MainActor final class PageLocation {
    static let shared = PageLocation(source: SystemLocation())

    var source: any LocationSource { didSet { connect() } }
    /// WebKit's location managers now waiting for positions. There is one for each group of pages.
    private var waiting: Set<Manager> = []
    private(set) var latest: CLLocation?
    #if DEBUG
    private(set) var providersSet = 0
    #endif

    init(source: any LocationSource) { self.source = source; connect() }
    private func connect() {
        source.onPosition = { [weak self] position in
            // Core Location can deliver one more after it is told to stop.
            guard let self, !waiting.isEmpty else { return }
            latest = position
            waiting.forEach { WebKitLocation.send(position, to: $0) }
        }
        source.onFailure = { [weak self] in self?.waiting.forEach(WebKitLocation.fail) }
    }

    /// Makes this the web view's source of positions. False when this WebKit no longer allows it.
    func attach(to webView: WKWebView) -> Bool {
        guard let manager = WebKitLocation.manager(of: webView) else { return false }
        // Set it every time: a new manager can have the address of one WebKit has freed. One that is
        // waiting is in use, and keeps the provider that will be told when it stops.
        if waiting.contains(manager) { return true }
        guard WebKitLocation.setProvider(on: manager) else { return false }
        #if DEBUG
        providersSet += 1
        #endif
        return true
    }

    fileprivate func start(_ manager: Manager) {
        let first = waiting.isEmpty
        waiting.insert(manager)
        if first { source.start() }
        // Another page is already being told, so this one needn't wait for the next change.
        else if let latest, latest.timestamp.timeIntervalSinceNow > -30 { WebKitLocation.send(latest, to: manager) }
    }
    fileprivate func stop(_ manager: Manager) {
        guard waiting.remove(manager) != nil, waiting.isEmpty else { return }
        latest = nil
        source.stop()
        source.setHighAccuracy(false)
    }
}

/// Positions from macOS, which asks once whether Oriv may use them.
@MainActor final class SystemLocation: NSObject, LocationSource, CLLocationManagerDelegate {
    var onPosition: ((CLLocation) -> Void)?
    var onFailure: (() -> Void)?
    private let makeManager: () -> CLLocationManager
    private lazy var manager: CLLocationManager = {
        let manager = makeManager()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        return manager
    }()

    /// Tests supply a manager that never reaches macOS.
    init(makeManager: @escaping () -> CLLocationManager = { CLLocationManager() }) { self.makeManager = makeManager }

    var isRefused: Bool { [.denied, .restricted].contains(manager.authorizationStatus) }
    func start() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.startUpdatingLocation()
    }
    func stop() { manager.stopUpdatingLocation() }
    func setHighAccuracy(_ on: Bool) { manager.desiredAccuracy = on ? kCLLocationAccuracyBest : kCLLocationAccuracyHundredMeters }

    // Core Location calls back on the thread that made the manager, which is the main one.
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let position = locations.last, position.horizontalAccuracy >= 0 else { return }
        MainActor.assumeIsolated { onPosition?(position) }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        // "Unknown" only means not yet; Core Location keeps trying.
        guard (error as? CLError)?.code != .locationUnknown else { return }
        MainActor.assumeIsolated { onFailure?() }
    }
}

private struct Manager: Hashable, @unchecked Sendable { let ref: UnsafeRawPointer }

/// WebKit's own functions for supplying positions, which every macOS version Oriv supports exports but
/// no header lists. They're looked up by name, so a WebKit without one only leaves location unavailable.
@MainActor private enum WebKitLocation {
    private typealias Ref = UnsafeRawPointer
    private struct Provider {
        var version: Int32 = 1
        var info: UnsafeRawPointer?
        var start: @convention(c) (UnsafeRawPointer, UnsafeRawPointer?) -> Void
        var stop: @convention(c) (UnsafeRawPointer, UnsafeRawPointer?) -> Void
        var setHighAccuracy: @convention(c) (UnsafeRawPointer, Bool, UnsafeRawPointer?) -> Void
    }
    private static func function<T>(_ name: String, as type: T.Type) -> T? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) }
    }
    private static let pageContext = function("WKPageGetContext", as: (@convention(c) (Ref) -> Ref?).self)
    private static let contextManager = function("WKContextGetGeolocationManager", as: (@convention(c) (Ref) -> Ref?).self)
    private static let set = function("WKGeolocationManagerSetProvider", as: (@convention(c) (Ref, Ref?) -> Void).self)
    private static let changed = function("WKGeolocationManagerProviderDidChangePosition", as: (@convention(c) (Ref, Ref) -> Void).self)
    private static let failed = function("WKGeolocationManagerProviderDidFailToDeterminePosition", as: (@convention(c) (Ref) -> Void).self)
    private static let release = function("WKRelease", as: (@convention(c) (Ref) -> Void).self)
    /// Time, latitude, longitude and accuracy, then whether each of altitude, its accuracy, heading, speed and floor is known, with its value.
    private static let position = function("WKGeolocationPositionCreate_c", as: (@convention(c) (
        Double, Double, Double, Double, Bool, Double, Bool, Double, Bool, Double, Bool, Double, Bool, Double) -> Ref?).self)

    static func manager(of webView: WKWebView) -> Manager? {
        let selector = NSSelectorFromString("_pageRefForTransitionToWKWebView")
        guard webView.responds(to: selector), let pageContext, let contextManager,
              set != nil, changed != nil, failed != nil, release != nil, position != nil else { return nil }
        typealias Page = @convention(c) (AnyObject, Selector) -> Ref?
        return unsafeBitCast(webView.method(for: selector), to: Page.self)(webView, selector)
            .flatMap(pageContext).flatMap(contextManager).map(Manager.init)
    }
    static func setProvider(on manager: Manager) -> Bool {
        guard let set else { return false }
        // WebKit copies this, and calls back on the main thread.
        var provider = Provider(
            start: { ref, _ in let manager = Manager(ref: ref); MainActor.assumeIsolated { PageLocation.shared.start(manager) } },
            stop: { ref, _ in let manager = Manager(ref: ref); MainActor.assumeIsolated { PageLocation.shared.stop(manager) } },
            setHighAccuracy: { _, on, _ in MainActor.assumeIsolated { PageLocation.shared.source.setHighAccuracy(on) } })
        withUnsafePointer(to: &provider) { set(manager.ref, $0) }
        return true
    }
    static func send(_ location: CLLocation, to manager: Manager) {
        let altitude = location.verticalAccuracy > 0
        guard let ref = position?(location.timestamp.timeIntervalSince1970, location.coordinate.latitude, location.coordinate.longitude,
                                  location.horizontalAccuracy, altitude, location.altitude, altitude, location.verticalAccuracy,
                                  location.course >= 0, location.course, location.speed >= 0, location.speed, false, 0) else { return }
        changed?(manager.ref, ref)
        release?(ref)
    }
    static func fail(_ manager: Manager) { failed?(manager.ref) }
}
