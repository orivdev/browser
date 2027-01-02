import BrowserCore
import CryptoKit
import Darwin
import Foundation
import Observation
import OSLog
import WebKit

public enum AdBlockingMode: String, CaseIterable, Identifiable, Sendable {
    case off = "Off", balanced = "Balanced", strict = "Strict"
    public var id: String { rawValue }
    public var detail: String {
        switch self {
        case .off: "Allow ads and trackers."
        case .balanced: "Block known advertising networks and common trackers."
        case .strict: "Also block analytics and disguised trackers and hide common ad slots. Uses extra storage. Some sites may need an exception."
        }
    }
}

/// Compiled rules contain no browsing data or site exceptions. Only the user's
/// regular-site exceptions are saved; private exceptions never reach the rule store.
@MainActor @Observable
public final class AdBlocker {
    public private(set) var mode: AdBlockingMode
    public private(set) var regularExceptions: Set<String>
    public private(set) var privateExceptions: Set<String> = []
    /// Leave blocking off on the bundled `SiteCompatibility` sites unless the person turns it on there.
    public private(set) var allowsListedSites: Bool
    /// Listed-site hosts where the person turned blocking back on. Private ones stay in memory.
    public private(set) var regularListedOverrides: Set<String>
    public private(set) var privateListedOverrides: Set<String> = []
    public private(set) var isPreparing = false
    public private(set) var preparationError: String?
    public var isPreparingCNAME: Bool { mode == .strict && preparingCNAME }
    public var cnamePreparationError: String? { mode == .strict ? cnameError : nil }
    private var preparingCNAME = false
    private var cnameError: String?
    public static let rulesVersion = (try? BundledPrivacyRules.manifest().rulesVersion) ?? "Unavailable"
    public var cookieBannersEnabled = false
    @ObservationIgnored public var privacy: BrowserPrivacy?
    public private(set) var compilationMeasurements: [RuleCompilationMeasurement] = []
    @ObservationIgnored public var onChange: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let cacheNamespace: String
    @ObservationIgnored private let fixtureSource: [String: String]?
    @ObservationIgnored private let cnameFixture: (@Sendable () async throws -> String)?
    @ObservationIgnored private var lists: [String: WKContentRuleList] = [:]
    private struct CompiledList {
        let list: WKContentRuleList
        let measurement: RuleCompilationMeasurement?
    }
    private struct CompiledRules {
        let lists: [String: WKContentRuleList]
        let measurements: [RuleCompilationMeasurement]
    }
    private struct RuleSource: Sendable {
        let key: String
        let digest: String
        let read: @Sendable () throws -> String

        init(key: String, digest: String, read: @escaping @Sendable () throws -> String) {
            self.key = key; self.digest = digest; self.read = read
        }

        init(_ resource: BundledPrivacyRules.Resource) {
            self.init(key: resource.key, digest: resource.sha256, read: resource.read)
        }

        init(key: String, json: String) {
            self.init(key: key, digest: BundledPrivacyRules.digest(Data(json.utf8)), read: { json })
        }
    }
    /// One compiled list's lookup in WebKit's store. It starts at once and is awaited later.
    @MainActor private final class RuleLookup {
        private var list: WKContentRuleList?
        private var isDone = false
        private var waiter: CheckedContinuation<WKContentRuleList?, Never>?

        init(_ identifier: String, in store: WKContentRuleListStore) {
            store.lookUpContentRuleList(forIdentifier: identifier) { [self] list, _ in
                self.list = list; isDone = true
                waiter?.resume(returning: list); waiter = nil
            }
        }

        /// Nil when the list isn't compiled yet, or its saved copy can't be used.
        func value() async -> WKContentRuleList? {
            isDone ? list : await withCheckedContinuation { waiter = $0 }
        }
    }
    /// Every list but the CNAME trackers, for one namespace. Each is looked up, and compiled when WebKit
    /// doesn't have it, at most once for all profiles. A page waits only for the lists it uses.
    @MainActor private final class CoreLists {
        /// The compiled list's name in WebKit's store, by the list's own name. It holds a digest of the
        /// rules, so an update compiles only the lists it changes.
        let identifiers: [String: String]
        private let namespace: String
        private let sources: [String: RuleSource]
        private let removesStale: Bool
        private var pending: [String: Task<CompiledList, Error>] = [:]
        private var remaining: Task<Bool, Never>?
        private var ready: [String: CompiledList] = [:]
        private let blockers = NSHashTable<AdBlocker>.weakObjects()

        /// Reads only the small index, not the lists.
        init(namespace: String, fixture: [String: String]?) throws {
            var rules = try fixture.map { $0.map { RuleSource(key: $0.key, json: $0.value) } }
                ?? BundledPrivacyRules.resources().map(RuleSource.init)
                + [RuleSource(key: "original-strict", json: AdBlockingRules.bundled[.strict]!)]
            #if os(macOS) && ORIV_BENCH
            if BenchmarkOptions.disabled.contains("cosmetics") { rules = try AdBlocker.removingCosmetics(from: rules) }
            removesStale = false  // bench arms alternate list builds in one container
            #else
            removesStale = namespace == AdBlocker.bundledNamespace && fixture == nil
            #endif
            guard !rules.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            self.namespace = namespace
            identifiers = Dictionary(uniqueKeysWithValues: rules.map { ($0.key, "\(namespace).\($0.digest)") })
            sources = Dictionary(rules.map { ("\(namespace).\($0.digest)", $0) }, uniquingKeysWith: { first, _ in first })
        }

        /// Hands this blocker every list as soon as it's ready, whoever asked for it.
        func tell(_ blocker: AdBlocker) {
            blockers.add(blocker)
            for compiled in ready.values { blocker.add(compiled) }
        }

        /// Starts at once. At launch the main thread builds the window without a pause, and a task only
        /// begins afterwards, so WebKit is asked for the compiled list before that.
        @discardableResult func start(_ key: String, priority: TaskPriority = .userInitiated) -> Task<CompiledList, Error> {
            guard let identifier = identifiers[key], let source = sources[identifier], let store = ruleStore else {
                return Task { throw CocoaError(.fileReadNoSuchFile) }
            }
            if let started = pending[identifier] { return started }
            let lookup = RuleLookup(identifier, in: store)
            let task = Task(priority: priority) { @MainActor in
                do {
                    let compiled = try await AdBlocker.list(source, identifier: identifier, lookup: lookup, in: store, priority: priority)
                    self.ready[identifier] = compiled
                    for blocker in self.blockers.allObjects { blocker.add(compiled) }
                    return compiled
                } catch {
                    self.pending[identifier] = nil  // so the next page tries again
                    throw error
                }
            }
            pending[identifier] = task
            return task
        }

        /// Prepares the lists no page has asked for yet, one at a time after the others, so that another
        /// mode has them at hand. False if one failed.
        func startRemaining() -> Task<Bool, Never> {
            if let remaining { return remaining }
            let task = Task(priority: .background) { @MainActor in
                for asked in Array(self.pending.values) { _ = try? await asked.value }
                for key in self.identifiers.keys.sorted() {
                    do { _ = try await self.start(key, priority: .background).value }
                    catch { logger.error("Privacy rules failed to prepare (code \((error as NSError).code, privacy: .public))") }
                }
                if self.removesStale { AdBlocker.removeStaleCoreLists(namespace: self.namespace, keeping: Set(self.identifiers.values)) }
                let isComplete = Set(self.identifiers.values).isSubset(of: self.ready.keys)
                if !isComplete { self.remaining = nil }
                return isComplete
            }
            remaining = task
            return task
        }
    }
    private static let ruleStore = WKContentRuleListStore.default()
    private static let logger = Logger(subsystem: "Oriv", category: "ContentBlocking")
    private static let bundledNamespace = "oriv.privacy"
    private static var sharedCore: CoreLists?
    private static var sharedCNAMECompilation: Task<CompiledRules, Error>?
    private static var cnameCleanup: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var core: CoreLists?
    @ObservationIgnored private var didStartRemaining = false
    @ObservationIgnored private var didStartCNAME = false
    /// After a failed CNAME compilation, the next one waits so navigation doesn't retry it in a loop.
    @ObservationIgnored private var cnameRetryAfter: ContinuousClock.Instant?
    @ObservationIgnored private var cnameFailures = 0
    @ObservationIgnored private var isWarming = false
    private final class Installation {
        var host: String?
        var isPrivate = false
        var lists: [String: WKContentRuleList] = [:]
    }
    // Keep only the current policy host in memory, including during provisional
    // navigation when WKWebView.url may describe the previous document.
    @ObservationIgnored private let installations = NSMapTable<WKUserContentController, Installation>(keyOptions: .weakMemory, valueOptions: .strongMemory)

    public convenience init(defaults: UserDefaults? = nil, rules: [AdBlockingMode: String]? = nil, cookieRules: String? = nil, cacheNamespace: String = "oriv.privacy") {
        self.init(defaults: defaults, rules: rules, cookieRules: cookieRules, cacheNamespace: cacheNamespace, cnameFixture: nil)
    }

    init(defaults: UserDefaults? = nil, rules: [AdBlockingMode: String]? = nil, cookieRules: String? = nil,
         cacheNamespace: String, cnameFixture: (@Sendable () async throws -> String)?) {
        self.cacheNamespace = cacheNamespace
        self.defaults = defaults
        self.cnameFixture = cnameFixture
        mode = defaults?.string(forKey: "adBlockingMode").flatMap(AdBlockingMode.init(rawValue:)) ?? .balanced
        regularExceptions = Set(defaults?.stringArray(forKey: "adBlockingExceptions") ?? [])
        allowsListedSites = defaults?.object(forKey: "adBlockingAllowsListedSites") as? Bool ?? true
        regularListedOverrides = Set(defaults?.stringArray(forKey: "adBlockingListedOverrides") ?? [])
        fixtureSource = rules.map { rules in
            var source = Dictionary(uniqueKeysWithValues: rules.map { ($0.key.rawValue, $0.value) })
            source["cookies-fixture"] = cookieRules
            return source
        }
    }

    #if DEBUG
    /// Lets a test hold a list back, fail it or give it other rules.
    static var beforeCompiling: ((String) async throws -> String?)?
    #endif

    /// The compiled list, from WebKit's store when it has one.
    private static func list(_ rule: RuleSource, identifier: String, lookup: RuleLookup, in store: WKContentRuleListStore,
                             priority: TaskPriority) async throws -> CompiledList {
        #if DEBUG
        let started = ProcessInfo.processInfo.systemUptime
        let before = RuleCompilationMeasurement.residentBytes()
        #endif
        let cached = await lookup.value()
        var list = cached
        if list == nil {
            #if DEBUG
            let given = try await beforeCompiling?(rule.key)
            let read = given.map { given in { @Sendable in given } } ?? rule.read
            #else
            let read = rule.read
            #endif
            let json = try await Task.detached(priority: priority, operation: read).value
            list = try await store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json)
        }
        guard let list else { throw CocoaError(.coderReadCorrupt) }
        #if DEBUG
        return CompiledList(list: list, measurement: RuleCompilationMeasurement(component: rule.key, identifier: identifier,
            peakProcessResident: RuleCompilationMeasurement.peakResidentBytes(), cached: cached != nil,
            seconds: ProcessInfo.processInfo.systemUptime - started,
            residentBefore: before, residentAfter: RuleCompilationMeasurement.residentBytes()))
        #else
        return CompiledList(list: list, measurement: nil)
        #endif
    }

    /// The CNAME trackers, one list at a time in the background, after `core`.
    private static func compileCNAME(namespace: String, after core: Task<Bool, Never>?,
                                     fixture: (@Sendable () async throws -> String)? = nil) -> Task<CompiledRules, Error> {
        let priority = TaskPriority.background
        let cleanup = cnameCleanup[namespace]
        return Task(priority: priority) { @MainActor in
            _ = await core?.value
            await cleanup?.value
            guard let store = ruleStore else { throw CocoaError(.fileReadNoSuchFile) }
            let rules = try await Task.detached(priority: priority) {
                if let fixture { return [RuleSource(key: BundledPrivacyRules.cnameComponent, json: try await fixture())] }
                return try BundledPrivacyRules.resources(cnameOnly: true).map(RuleSource.init)
            }.value
            guard !rules.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            var result: [String: WKContentRuleList] = [:]
            var measurements: [RuleCompilationMeasurement] = []
            for rule in rules.sorted(by: { $0.key < $1.key }) {
                let identifier = "\(namespace).cname.\(rule.digest)"
                let compiled = try await list(rule, identifier: identifier, lookup: RuleLookup(identifier, in: store), in: store, priority: priority)
                result[rule.key] = compiled.list
                if let measurement = compiled.measurement { measurements.append(measurement) }
            }
            return CompiledRules(lists: result, measurements: measurements)
        }
    }

    /// A list update leaves the previous build's compiled lists (tens of MB) in WebKit's store.
    /// Once the current core lists are compiled, remove the namespace's other core lists. CNAME
    /// lists have their own cleanup.
    @discardableResult
    static func removeStaleCoreLists(namespace: String, keeping current: Set<String>) -> Task<Void, Never> {
        Task(priority: .background) {
            guard let store = ruleStore else { return }
            let identifiers = await store.availableIdentifiers() ?? []
            for identifier in identifiers where identifier.hasPrefix("\(namespace).")
                && !identifier.hasPrefix("\(namespace).cname.") && !current.contains(identifier) {
                do { try await store.removeContentRuleList(forIdentifier: identifier) }
                catch { logger.error("Could not remove stale privacy rules (code \((error as NSError).code, privacy: .public))") }
            }
        }
    }

    /// Run once against the saved profiles at app startup. A Strict profile can
    /// need the cache even if its controller has not been created yet.
    static func prepareCNAMEAtLaunch(hasStrictProfile: @escaping @MainActor () -> Bool) {
        let needsCNAME = hasStrictProfile()
        if sharedCNAMECompilation == nil {
            removeCNAMECache(namespace: bundledNamespace, legacyOnly: needsCNAME)
        }
        guard needsCNAME else { return }
        #if os(macOS) && ORIV_BENCH
        guard !BenchmarkOptions.disabled.contains("content-blocker") else { return }
        #endif
        guard let core = try? sharedCoreLists() else { return }
        // The task begins once the main thread is free. By then the open profile has asked for its lists.
        Task(priority: .background) {
            guard await core.startRemaining().value, hasStrictProfile() else { return }
            _ = prepareSharedCNAME()
        }
    }

    /// Enumerate identifiers without looking up compiled lists. Include the
    /// current bundle's legacy digest-only identifiers for Phase 6 upgrades.
    @discardableResult
    static func removeCNAMECache(namespace: String, legacyOnly: Bool = false) -> Task<Void, Never> {
        if let pending = cnameCleanup[namespace] { return pending }
        let pending = Task(priority: .background) {
            defer { cnameCleanup[namespace] = nil }
            guard let store = ruleStore else { return }
            let prefix = "\(namespace).cname."
            let legacy = (try? BundledPrivacyRules.manifest().outputs[BundledPrivacyRules.cnameComponent]) ?? []
            let legacyIdentifiers = Set(legacy.map { "\(namespace).\($0.sha256)" })
            let identifiers = await store.availableIdentifiers() ?? []
            for identifier in identifiers
                where (!legacyOnly && identifier.hasPrefix(prefix)) || legacyIdentifiers.contains(identifier) {
                do { try await store.removeContentRuleList(forIdentifier: identifier) }
                catch { logger.error("Could not remove cached CNAME tracker rules (code \((error as NSError).code, privacy: .public))") }
            }
        }
        cnameCleanup[namespace] = pending
        return pending
    }

    private static func sharedCoreLists() throws -> CoreLists {
        if let sharedCore { return sharedCore }
        let lists = try CoreLists(namespace: bundledNamespace, fixture: nil)
        sharedCore = lists
        return lists
    }

    private static func prepareSharedCNAME() -> Task<CompiledRules, Error> {
        if let sharedCNAMECompilation { return sharedCNAMECompilation }
        let pending = compileCNAME(namespace: bundledNamespace, after: sharedCore?.startRemaining())
        sharedCNAMECompilation = pending
        return pending
    }

    #if os(macOS) && ORIV_BENCH
    private static func removingCosmetics(from sources: [RuleSource]) throws -> [RuleSource] {
        try sources.compactMap { source in
            if source.key.hasPrefix("cosmetics") { return nil }
            // The converter puts no hiding rule in the network lists. Oriv's own supplement has one.
            guard source.key == "original-strict" else { return source }
            guard let rules = try JSONSerialization.jsonObject(with: Data(source.read().utf8)) as? [[String: Any]] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let kept = rules.filter { ($0["action"] as? [String: Any])?["type"] as? String != "css-display-none" }
            let data = try JSONSerialization.data(withJSONObject: kept, options: .sortedKeys)
            return RuleSource(key: source.key, json: String(decoding: data, as: UTF8.self))
        }
    }
    #endif

    public static func host(for url: URL?) -> String? {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasSuffix(".") ? String(host.dropLast()) : host
    }

    public func isException(_ url: URL?, isPrivate: Bool) -> Bool {
        isException(host: Self.host(for: url), isPrivate: isPrivate)
    }

    private func isException(host: String?, isPrivate: Bool) -> Bool {
        guard let host else { return false }
        if (isPrivate ? privateExceptions : regularExceptions).contains(host) { return true }
        return listedSite(host: host) != nil && !(isPrivate ? privateListedOverrides : regularListedOverrides).contains(host)
    }

    private func listedSite(host: String?) -> SiteCompatibility.Site? {
        allowsListedSites ? SiteCompatibility.site(forHost: host) : nil
    }

    /// The listed site when blocking is off here only because of the built-in list.
    public func listedSiteDefault(for url: URL?, isPrivate: Bool) -> SiteCompatibility.Site? {
        guard let host = Self.host(for: url), let site = listedSite(host: host),
              !(isPrivate ? privateExceptions : regularExceptions).contains(host),
              !(isPrivate ? privateListedOverrides : regularListedOverrides).contains(host) else { return nil }
        return site
    }

    public func setAllowsListedSites(_ value: Bool) {
        guard allowsListedSites != value else { return }
        allowsListedSites = value
        defaults?.set(value, forKey: "adBlockingAllowsListedSites")
        onChange?()
    }

    public func isEnabled(for url: URL?, isPrivate: Bool) -> Bool {
        mode != .off && !isException(url, isPrivate: isPrivate)
    }

    public func setMode(_ value: AdBlockingMode) {
        guard mode != value else { return }
        let wasStrict = mode == .strict
        if hasLists(for: mode) { earlierMode = mode }
        mode = value
        if value == .off { preparationError = nil } else { dropSettledError() }
        defaults?.set(value.rawValue, forKey: "adBlockingMode")
        if wasStrict || value == .strict { refreshInstalledRules() }
        if value == .strict { warmUp() }
        onChange?()
    }

    public func setException(_ allowed: Bool, for url: URL?, isPrivate: Bool) {
        guard let host = Self.host(for: url) else { return }
        // On a listed site, turning blocking on records an override of the built-in default.
        let overrides = !allowed && listedSite(host: host) != nil
        if isPrivate {
            if allowed { privateExceptions.insert(host) } else { privateExceptions.remove(host) }
            if overrides { privateListedOverrides.insert(host) } else { privateListedOverrides.remove(host) }
        } else {
            if allowed { regularExceptions.insert(host) } else { regularExceptions.remove(host) }
            if overrides { regularListedOverrides.insert(host) } else { regularListedOverrides.remove(host) }
            saveRegularSites()
        }
        onChange?()
    }

    /// Return a site to its default: blocking on, or off for a listed site.
    public func resetSite(_ url: URL?, isPrivate: Bool) {
        guard let host = Self.host(for: url) else { return }
        if isPrivate {
            privateExceptions.remove(host); privateListedOverrides.remove(host)
        } else {
            regularExceptions.remove(host); regularListedOverrides.remove(host)
            saveRegularSites()
        }
        onChange?()
    }

    private func saveRegularSites() {
        defaults?.set(regularExceptions.sorted(), forKey: "adBlockingExceptions")
        defaults?.set(regularListedOverrides.sorted(), forKey: "adBlockingListedOverrides")
    }

    public func removeRegularException(_ host: String) {
        regularExceptions.remove(host)
        defaults?.set(regularExceptions.sorted(), forKey: "adBlockingExceptions")
        onChange?()
    }

    public func applyRegularExceptions(_ incoming: Set<String>) {
        guard incoming.count <= 1_000, incoming.allSatisfy({ host in
            host.count <= 253 && URL(string: "https://" + host).flatMap(Self.host) == host
        }), regularExceptions != incoming else { return }
        regularExceptions = incoming
        defaults?.set(incoming.sorted(), forKey: "adBlockingExceptions"); onChange?()
    }
    public func endPrivateSession() { privateExceptions.removeAll(); privateListedOverrides.removeAll() }

    func warmUp() {
        if cookieBannersEnabled && !usesCookieHideRules {
            CookieConsent.warmUp()
        }
        guard requiresRulePreparation, !isWarming else { return }
        if canApplyWithoutPreparing {
            startCNAMEPreparation()
            return
        }
        isWarming = true
        #if os(macOS) && ORIV_BENCH
        let starts = !BenchmarkOptions.disabled.contains("content-blocker")
        #else
        let starts = true
        #endif
        if starts {
            _ = try? startMissingLists()
            startCNAMEPreparation()  // it waits for those lists, and Settings shows it from the start
        }
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer { self.isWarming = false }
            // A core failure is reported by prepare() and retried on navigation.
            try? await self.prepare()
        }
    }

    private func coreLists() throws -> CoreLists {
        if let core { return core }
        let sharesBundledRules = fixtureSource == nil && cacheNamespace == Self.bundledNamespace
        let lists = try sharesBundledRules ? Self.sharedCoreLists() : CoreLists(namespace: cacheNamespace, fixture: fixtureSource)
        core = lists
        lists.tell(self)
        return lists
    }

    /// The lists a page has to wait for with the present settings.
    func usedLists() throws -> [String] { try coreLists().identifiers.keys.filter { usesList($0) }.sorted() }

    /// The lists a page would use now that aren't ready, all started together.
    private func startMissingLists() throws -> [(key: String, list: Task<CompiledList, Error>)] {
        let core = try coreLists()
        let missing = try usedLists().filter { lists[$0] == nil }
        guard !missing.isEmpty else { return [] }
        isPreparing = true
        preparationError = nil
        return missing.map { ($0, core.start($0)) }
    }

    /// Open pages get the list at once, even while others are still missing or have failed.
    private func add(_ compiled: CompiledList) {
        // Two lists with the same rules are one compiled list.
        let keys = (core?.identifiers ?? [:]).filter { $0.value == compiled.list.identifier && lists[$0.key] == nil }.keys
        guard !keys.isEmpty else { return }
        for key in keys { lists[key] = compiled.list }
        if let measurement = compiled.measurement { compilationMeasurements.append(measurement) }
        dropSettledError()
        refreshInstalledRules()
    }

    /// An earlier failure no longer matters once everything the present settings need is ready.
    func dropSettledError() {
        if preparationError != nil, canApplyWithoutPreparing { preparationError = nil }
    }

    /// Returns once every list a page uses now is ready.
    public func prepare() async throws {
        #if os(macOS) && ORIV_BENCH
        guard !BenchmarkOptions.disabled.contains("content-blocker") else { return }
        #endif
        do {
            // The mode can change during a wait, so each round looks again at what a page uses.
            while let next = try startMissingLists().first {
                do { _ = try await next.list.value }
                catch { if usesList(next.key) { throw error } }
            }
        } catch {
            isPreparing = false
            preparationError = "Privacy filtering could not start. Try again or choose Off and turn off cookie-banner handling to load without filtering."
            throw error
        }
        isPreparing = false
        startRemainingLists()
        startCNAMEPreparation()
    }

    /// The other mode's lists, so that changing it later doesn't have to wait.
    private func startRemainingLists() {
        guard !didStartRemaining, requiresRulePreparation, let core else { return }
        didStartRemaining = true
        _ = core.startRemaining()
    }

    private func startCNAMEPreparation() {
        guard mode == .strict, !lists.isEmpty, !didStartCNAME, fixtureSource == nil || cnameFixture != nil,
              cnameRetryAfter.map({ ContinuousClock.now >= $0 }) ?? true else { return }
        didStartCNAME = true
        preparingCNAME = true
        let pending: Task<CompiledRules, Error>
        if cacheNamespace == Self.bundledNamespace, cnameFixture == nil {
            pending = Self.prepareSharedCNAME()
        } else {
            pending = Self.compileCNAME(namespace: cacheNamespace, after: core?.startRemaining(), fixture: cnameFixture)
        }
        // Join only from a background task, never from the navigation gate.
        Task(priority: .background) { [weak self] in
            do {
                let compiled = try await pending.value
                guard let self else { return }
                self.lists.merge(compiled.lists) { _, new in new }
                self.compilationMeasurements += compiled.measurements
                if self.mode == .strict { self.refreshInstalledRules() }
                self.preparingCNAME = false; self.cnameError = nil; self.cnameFailures = 0; self.cnameRetryAfter = nil
            } catch {
                Self.logger.error("CNAME tracker rules failed to prepare (code \((error as NSError).code, privacy: .public))")
                if Self.sharedCNAMECompilation == pending { Self.sharedCNAMECompilation = nil }
                guard let self else { return }
                self.cnameError = "Additional tracker protection is unavailable. Other privacy filters are still active."
                self.preparingCNAME = false
                // Try again on a later page load: after 1, 2, 4… minutes, at most an hour apart.
                self.cnameFailures += 1
                self.cnameRetryAfter = .now + .seconds(60 * min(60, 1 << min(self.cnameFailures - 1, 6)))
                self.didStartCNAME = false
            }
        }
    }

    private func refreshInstalledRules() {
        for case let controller as WKUserContentController in installations.keyEnumerator().allObjects {
            guard let installation = installations.object(forKey: controller) else { continue }
            let hideCookies = usesCookieHideRules &&
                (privacy?.isEnabled(.cookieBanners, forHost: installation.host, isPrivate: installation.isPrivate) ?? true)
            updateRules(on: controller, installation: installation, hideCookies: hideCookies)
        }
    }

    private var usesCookieHideRules: Bool {
        cookieBannersEnabled && (privacy?.cookieBannerMode != .reject || !CookieConsent.isAvailable)
    }

    public var requiresRulePreparation: Bool { mode != .off || usesCookieHideRules }

    public func apply(to controller: WKUserContentController, url: URL?, isPrivate: Bool) async throws {
        if requiresRulePreparation { try await prepare() }
        applyPrepared(to: controller, url: url, isPrivate: isPrivate)
    }

    /// The prepared hot path needs no actor hop. A partial/failed preparation
    /// cannot enter it, preserving the first-navigation protection gate.
    var canApplyWithoutPreparing: Bool {
        guard requiresRulePreparation else { return true }
        guard let core else { return false }
        return core.identifiers.keys.allSatisfy { !usesList($0) || lists[$0] != nil }
    }

    /// The last mode that had all its lists. While a new mode waits for some of its own, this one's stay
    /// attached too, so open pages and the windows they open never have less than before the change.
    @ObservationIgnored private var earlierMode: AdBlockingMode?
    private var modesInForce: [AdBlockingMode] {
        guard mode != .off, !hasLists(for: mode), let earlierMode else { return [mode] }
        return [earlierMode, mode]
    }

    /// Whether every ad list of this mode is ready. Off needs none.
    private func hasLists(for mode: AdBlockingMode) -> Bool {
        guard mode != .off else { return true }
        return core?.identifiers.keys.allSatisfy { !Self.blocksAds($0, in: mode) || lists[$0] != nil } ?? false
    }

    private static func blocksAds(_ key: String, in mode: AdBlockingMode) -> Bool {
        guard mode != .off, !key.hasPrefix("cookies") else { return false }
        if key.hasPrefix(BundledPrivacyRules.cnameComponent) { return mode == .strict }
        return key == mode.rawValue || key.hasPrefix("network") || key.hasPrefix(mode == .strict ? "cosmetics-strict" : "cosmetics-light")
            || key == "original-strict" && mode == .strict
    }

    /// Whether pages wait for this list with the present settings. With Off, a page that waits for the
    /// cookie rules waits for all, so that turning blocking on finds them ready. Balanced waits for all
    /// that Strict stops from loading. Only Strict's larger list of ad spaces to hide may follow later.
    private func usesList(_ key: String) -> Bool {
        if key.hasPrefix("cookies") || mode == .off { return usesCookieHideRules }
        return key == "original-strict" || Self.blocksAds(key, in: mode)
    }

    func applyIfPrepared(to controller:WKUserContentController,url:URL?,isPrivate:Bool) -> Bool {
        guard canApplyWithoutPreparing else { return false }
        applyPrepared(to:controller,url:url,isPrivate:isPrivate)
        return true
    }

    #if DEBUG || (os(macOS) && ORIV_BENCH)
    public func installedRuleComponents(in controller: WKUserContentController) -> [String] {
        let installed = installations.object(forKey: controller)?.lists ?? [:]
        return lists.keys.filter { key in
            lists[key].map { installed[$0.identifier] != nil } ?? false
        }.sorted()
    }
    #endif

    /// Compiled components contain no profile or private site data.
    func applyPrepared(to controller: WKUserContentController, url: URL?, isPrivate: Bool) {
        let installation: Installation
        if let existing = installations.object(forKey: controller) {
            installation = existing
        } else {
            installation = Installation()
            installations.setObject(installation, forKey: controller)
        }
        installation.host = Self.host(for: url)
        installation.isPrivate = isPrivate
        applyPolicy(to: controller, installation: installation)
    }

    func detach(from controller: WKUserContentController) {
        installations.removeObject(forKey: controller)
    }

    func refreshPrepared(on controller: WKUserContentController) {
        guard let installation = installations.object(forKey: controller) else { return }
        applyPolicy(to: controller, installation: installation)
    }

    private func applyPolicy(to controller: WKUserContentController, installation: Installation) {
        let host = installation.host
        let isPrivate = installation.isPrivate
        var youtubeSource: String?
        if let host, YouTubeProtection.isAvailable, YouTubeProtection.hosts.contains(host), mode != .off, !isException(host: host, isPrivate: isPrivate),
           let privacy, privacy.isEnabled(.youtubeAds, forHost: host, isPrivate: isPrivate) {
            let disabled = YouTubeProtection.hosts.filter { host in
                let frameURL = URL(string: "https://" + host)
                return !isEnabled(for: frameURL, isPrivate: isPrivate)
                    || !privacy.isEnabled(.youtubeAds, for: frameURL, isPrivate: isPrivate)
            }
            youtubeSource = YouTubeProtection.source(disabledHosts: disabled, skipAds: privacy.skipYouTubeAds)
        }
        YouTubeProtection.update(controller, source: youtubeSource)
        let handleCookies = cookieBannersEnabled && (privacy?.isEnabled(.cookieBanners, forHost: host, isPrivate: isPrivate) ?? true)
        let hideCookies = handleCookies && usesCookieHideRules
        CookieConsent.update(controller, enabled: handleCookies && !hideCookies && host != nil)
        CookieBannerRestoration.update(controller, enabled: hideCookies)
        updateRules(on: controller, installation: installation, hideCookies: hideCookies)
        startCNAMEPreparation()
    }

    /// Attaches what is ready now. Off and a site's exception therefore count at once.
    private func updateRules(on controller: WKUserContentController, installation: Installation, hideCookies: Bool) {
        let modes = isException(host: installation.host, isPrivate: installation.isPrivate) ? [] : modesInForce
        var desired: [String: WKContentRuleList] = [:]
        for (key, list) in lists where key.hasPrefix("cookies") ? hideCookies : modes.contains(where: { Self.blocksAds(key, in: $0) }) {
            desired[list.identifier] = list
        }
        let installed = installation.lists
        for (id,list) in installed where desired[id] == nil { controller.remove(list) }
        for (id,list) in desired where installed[id] == nil { controller.add(list) }
        installation.lists = desired
    }

}

/// Original Strict first-party supplement. The default source also includes maintained lists.
/// Original, deliberately bounded rules. No downloaded executable code, browsing
/// telemetry, cosmetic page script or third-party extension is involved.
public enum AdBlockingRules {
    public static var bundled: [AdBlockingMode: String] {
        let advertising = [
            "doubleclick.net", "googlesyndication.com", "googleadservices.com", "googletagservices.com",
            "adservice.google.com", "amazon-adsystem.com", "adsystem.com", "adnxs.com", "adsrvr.org",
            "advertising.com", "adform.net", "adition.com", "adroll.com", "ads-twitter.com",
            "bidswitch.net", "casalemedia.com", "criteo.com", "criteo.net", "demdex.net", "dotomi.com",
            "exelator.com", "eyeota.net", "flashtalking.com", "gumgum.com", "indexww.com",
            "lijit.com", "mathtag.com", "media.net", "moatads.com", "mookie1.com", "openx.net",
            "outbrain.com", "pubmatic.com", "quantserve.com", "revcontent.com", "rfihub.com",
            "rubiconproject.com", "scorecardresearch.com", "sharethrough.com", "smartadserver.com",
            "smartadsserver.com", "spotxchange.com", "spotx.tv", "taboola.com", "tapad.com",
            "teads.tv", "tremorhub.com", "tribalfusion.com", "triplelift.com", "turn.com",
            "undertone.com", "yieldmo.com", "yieldlab.net", "zedo.com"
        ]
        let analytics = ["google-analytics.com", "analytics.google.com", "googletagmanager.com",
                         "hotjar.com", "hotjar.io", "clarity.ms", "mixpanel.com", "segment.io",
                         "segment.com", "amplitude.com", "mouseflow.com", "fullstory.com", "crazyegg.com"]
        func rules(_ domains: [String], thirdPartyOnly: Bool) -> [[String: Any]] {
            domains.map { domain in
                var trigger: [String: Any] = [
                    "url-filter": "^https?://([a-z0-9-]+\\.)*" + domain.replacingOccurrences(of: ".", with: "\\.") + "[:/]",
                    // Never block top-level navigation, media files, fonts or styles.
                    "resource-type": ["image", "script", "raw", "fetch", "ping", "child-document", "svg-document"]
                ]
                if thirdPartyOnly { trigger["load-type"] = ["third-party"] }
                return ["trigger": trigger, "action": ["type": "block"]]
            }
        }
        let balanced = rules(advertising, thirdPartyOnly: true)
        let strict = rules(advertising + analytics, thirdPartyOnly: false) + [
            ["trigger": ["url-filter": ".*"],
             "action": ["type": "css-display-none", "selector": "ins.adsbygoogle, [data-ad-slot], [data-ad-unit], .ad-banner, .advertisement, #ad-banner"]]
        ]
        return [.balanced: encode(balanced), .strict: encode(strict)]
    }

    private static func encode(_ rules: [[String: Any]]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys]), encoding: .utf8)!
    }
}


public struct RuleCompilationMeasurement: Codable, Sendable {
    public var component: String
    public var identifier: String
    public var peakProcessResident: UInt64
    public var cached: Bool
    public var seconds: Double
    public var residentBefore: UInt64
    public var residentAfter: UInt64
    static func peakResidentBytes() -> UInt64 {
        var usage = rusage()
        return getrusage(RUSAGE_SELF, &usage) == 0 ? UInt64(max(0, usage.ru_maxrss)) : 0
    }
    static func residentBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? info.resident_size : 0
    }
}

public enum BundledPrivacyRules {
    static let cnameComponent = "network-cname"
    public static var acknowledgements: String {
        guard let root = Bundle.module.url(forResource: "Privacy", withExtension: nil) else { return "Privacy acknowledgments could not be read." }
        let notice = (try? String(contentsOf: root.appendingPathComponent("NOTICE.txt"), encoding: .utf8)) ?? ""
        let license = (try? String(contentsOf: root.appendingPathComponent("CC-BY-SA-3.0.txt"), encoding: .utf8)) ?? ""
        let consent = ["NOTICE.txt", "MPL-2.0.txt"].compactMap {
            try? String(contentsOf: root.appendingPathComponent("Autoconsent").appendingPathComponent($0), encoding: .utf8)
        }
        let cname = (try? String(contentsOf: root.appendingPathComponent("AdGuard-MIT.txt"), encoding: .utf8)) ?? ""
        let suffixes = "Mozilla Public Suffix List (https://publicsuffix.org/list/), distributed under MPL 2.0.\n\n" + BrowserSite.suffixLicense
        return ([notice, license, cname, suffixes] + consent).joined(separator: "\n\n")
    }
    struct Manifest: Decodable { let rulesVersion: String; let outputs: [String: [Entry]] }
    struct Entry: Decodable { let file: String; let sha256: String }
    private static let root = Bundle.module.url(forResource: "Privacy", withExtension: nil)

    static func manifest() throws -> Manifest {
        guard let root else { throw CocoaError(.fileReadNoSuchFile) }
        return try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: root.appendingPathComponent("manifest.json")))
    }

    struct Resource: Sendable {
        let file: URL
        let sha256: String
        var key: String { file.deletingPathExtension().lastPathComponent }

        func read() throws -> String {
            let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n", maxSplits: 1)
            guard lines.count == 2,
                  let header = try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any],
                  header["sha256"] as? String == sha256,
                  let limit = header["decodedBytes"] as? Int, (1...50_000_000).contains(limit),
                  let encoded = Data(base64Encoded: String(lines[1]).trimmingCharacters(in: .whitespacesAndNewlines)),
                  let decoded = try (encoded as NSData).decompressed(using: .zlib) as Data?, decoded.count == limit,
                  BundledPrivacyRules.digest(decoded) == sha256,
                  let json = String(data: decoded, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
            return json
        }
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func resources(cnameOnly: Bool = false) throws -> [Resource] {
        guard let root else { throw CocoaError(.fileReadNoSuchFile) }
        let entries = try manifest().outputs.filter { ($0.key == cnameComponent) == cnameOnly }.values.flatMap { $0 }
        guard !entries.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return entries.map { Resource(file: root.appendingPathComponent($0.file), sha256: $0.sha256) }
    }
}
