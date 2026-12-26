import Foundation
import JavaScriptCore
import WebKit

@MainActor final class CookieConsent: NSObject, WKScriptMessageHandlerWithReply {
    static let world = WKContentWorld.world(name: "OrivCookieConsent")
    static let handler = "orivConsent"
    private static let prefix = "// Oriv cookie consent policy\n"
    private static let cmpDomains = [
        "sp-prod.net", "privacy-mgmt.com", "consentmanager.net", "trustarc.com", "truste.com",
        "cookielaw.org", "cookiebot.com", "quantcast.mgr.consensu.org", "privacy-center.org"
    ]
    private static let privacyRoot = Bundle.module.url(forResource: "Privacy", withExtension: nil)
    static let resourceRoot = privacyRoot?.appendingPathComponent("Autoconsent", isDirectory: true)

    struct Manifest: Decodable, Sendable {
        let version: String
        let files: [String: String]
    }

    struct PreparedBundle: Sendable {
        let runtime: String
        let source: String
        let probe: ProbeIndex
    }

    /// Cheap, synchronous manifest presence check so `isAvailable` never reads
    /// or hashes the 712 KB Autoconsent payload on the main thread.
    private static let manifestPresent: Bool = {
        guard let root = resourceRoot, let privacyRoot,
              let manifestData = try? Data(contentsOf: root.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: manifestData),
              manifest.version == "18.9.0",
              manifest.files["autoconsent.cjs.js"] != nil,
              manifest.files["compact-rules.json"] != nil else { return false }
        let fm = FileManager.default
        return fm.fileExists(atPath: root.appendingPathComponent("autoconsent.cjs.js").path)
            && fm.fileExists(atPath: root.appendingPathComponent("compact-rules.json").path)
            && fm.fileExists(atPath: privacyRoot.appendingPathComponent("autoconsent-oriv.js").path)
    }()

    private static var bundleTask: Task<PreparedBundle?, Never>?
    private static var bundleVerifiedUnavailable = false
    private static var fallbackTask: Task<PreparedFallbackRules, Never>?
    private static var snippetsTask: Task<[String: String], Never>?

    /// Start off-main-thread verification and rule compilation at launch so the
    /// first page load never stalls the main actor.
    static func warmUp() {
        #if os(macOS) && ORIV_BENCH
        guard !BenchmarkOptions.disabled.contains("cookie-consent") else { return }
        #endif
        guard manifestPresent else { return }
        _ = startBundlePreparation()
        _ = startFallbackPreparation()
    }

    @discardableResult
    private static func startBundlePreparation() -> Task<PreparedBundle?, Never> {
        if let bundleTask { return bundleTask }
        let root = resourceRoot
        let privacy = privacyRoot
        let task = Task.detached(priority: .utility) { () -> PreparedBundle? in
            Self.loadAndVerifyBundle(resourceRoot: root, privacyRoot: privacy)
        }
        bundleTask = task
        return task
    }

    static func preparedBundle() async -> PreparedBundle? {
        guard manifestPresent else { return nil }
        let prepared = await startBundlePreparation().value
        if prepared == nil { bundleVerifiedUnavailable = true }
        return prepared
    }

    @discardableResult
    private static func startFallbackPreparation() -> Task<PreparedFallbackRules, Never> {
        if let fallbackTask { return fallbackTask }
        let task = Task.detached(priority: .utility) { () -> PreparedFallbackRules in
            guard let resource = try? BundledPrivacyRules.resources().first(where: { $0.key == "cookies-cosmetics-0" }),
                  let json = try? resource.read() else { return PreparedFallbackRules.empty }
            return PreparedFallbackRules(json: json)
        }
        fallbackTask = task
        return task
    }

    static func preparedFallbackRules() async -> PreparedFallbackRules {
        await startFallbackPreparation().value
    }

    private static func warmUpSnippets(runtime: String) {
        if snippetsTask == nil {
            snippetsTask = Task.detached(priority: .utility) {
                Self.extractSnippets(runtime: runtime)
            }
        }
    }

    static func preparedSnippets() async -> [String: String] {
        if let snippetsTask { return await snippetsTask.value }
        guard let bundle = await preparedBundle() else { return [:] }
        warmUpSnippets(runtime: bundle.runtime)
        return await snippetsTask?.value ?? [:]
    }

    private nonisolated static func loadAndVerifyBundle(resourceRoot: URL?, privacyRoot: URL?) -> PreparedBundle? {
        guard let root = resourceRoot, let privacyRoot,
              let manifestData = try? Data(contentsOf: root.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: manifestData),
              manifest.version == "18.9.0" else { return nil }
        func verified(_ name: String) -> (Data, String)? {
            guard let digest = manifest.files[name],
                  let bytes = try? Data(contentsOf: root.appendingPathComponent(name)),
                  BundledPrivacyRules.digest(bytes) == digest,
                  let text = String(data: bytes, encoding: .utf8) else { return nil }
            return (bytes, text)
        }
        guard let (_, runtime) = verified("autoconsent.cjs.js"),
              let (rulesData, rules) = verified("compact-rules.json"),
              let bridge = try? String(contentsOf: privacyRoot.appendingPathComponent("autoconsent-oriv.js"), encoding: .utf8),
              let probe = ProbeIndex(compactRulesData: rulesData) else { return nil }
        let source = """
            (() => {
                const module = { exports: {} };
                \(runtime)
                const indexedRules = \(rules);
                \(bridge)
            })();
            """
        return PreparedBundle(runtime: runtime, source: source, probe: probe)
    }

    // Reviewed detection and rejection operations. The CJS module is executed
    // without any DOM or native bridge to extract these functions as source.
    private nonisolated static func extractSnippets(runtime: String) -> [String: String] {
        let allowed = [
            "EVAL_COOKIEBOT_1", "EVAL_COOKIEBOT_2", "EVAL_COOKIEBOT_3", "EVAL_COOKIEBOT_4", "EVAL_COOKIEBOT_5",
            "EVAL_DIDOMI_OPT_OUT", "EVAL_DIDOMI_TEST", "EVAL_ONETRUST_1",
            "EVAL_CONSENTMANAGER_1", "EVAL_CONSENTMANAGER_2", "EVAL_CONSENTMANAGER_3",
            "EVAL_CONSENTMANAGER_5", "EVAL_CONSENTMANAGER_NCMP_REJECT",
            "EVAL_COOKIEINFORMATION_0", "EVAL_FIDES_DETECT_POPUP", "EVAL_IFRAME_SHOWN",
            "EVAL_OSANO_DETECT", "EVAL_SOURCEPOINT_RESTORE_SCROLL", "EVAL_TRUSTARC_FRAME_TEST",
            "EVAL_TRUSTARC_TOP"
        ]
        guard let context = JSContext(),
              let exports = context.evaluateScript("""
              (() => { const module = { exports: {} }; \(runtime)
              return module.exports.evalSnippets; })()
              """), !exports.isUndefined else { return [:] }
        return allowed.reduce(into: [:]) { result, name in
            if let function = exports.forProperty(name), !function.isUndefined, let source = function.toString() {
                result[name] = source
            }
        }
    }

    // MARK: - Precompiled Fallback Cosmetic Rules

    struct CosmeticRule: Decodable, Sendable {
        let trigger: [String: Filter]
        let action: Action
        struct Action: Decodable, Sendable { let selector: String }

        enum Filter: Decodable, Sendable {
            case patterns([String]), other
            init(from decoder: Decoder) throws {
                if let patterns = try? decoder.singleValueContainer().decode([String].self) { self = .patterns(patterns) }
                else { self = .other }
            }
        }
    }

    struct PreparedFallbackRules: @unchecked Sendable {
        static let empty = PreparedFallbackRules(rules: [])

        private struct CompiledRule {
            let selector: String
            let ifDomains: DomainMatcher?
            let unlessDomains: DomainMatcher?
            let ifTopURL: [NSRegularExpression]?
            let unlessTopURL: [NSRegularExpression]?
            let unsupported: Bool

            func matches(topString: NSString, topRange: NSRange, host: String) -> Bool {
                guard !unsupported else { return false }
                if let ifDomains, !ifDomains.matches(host) { return false }
                if let unlessDomains, unlessDomains.matches(host) { return false }
                if let ifTopURL {
                    let matched = ifTopURL.contains { $0.firstMatch(in: topString as String, options: [], range: topRange) != nil }
                    if !matched { return false }
                }
                if let unlessTopURL {
                    let matched = unlessTopURL.contains { $0.firstMatch(in: topString as String, options: [], range: topRange) != nil }
                    if matched { return false }
                }
                return true
            }
        }

        private struct DomainMatcher {
            let exact: Set<String>
            let suffixes: Set<String>

            init(patterns: [String]) {
                var exact = Set<String>()
                var suffixes = Set<String>()
                for pattern in patterns {
                    if pattern.hasPrefix("*") {
                        suffixes.insert(String(pattern.dropFirst()))
                    } else {
                        exact.insert(pattern)
                    }
                }
                self.exact = exact
                self.suffixes = suffixes
            }

            func matches(_ host: String) -> Bool {
                if exact.contains(host) { return true }
                guard !suffixes.isEmpty else { return false }
                if suffixes.contains(host) { return true }
                var start = host.startIndex
                while let dot = host[start...].firstIndex(of: ".") {
                    let next = host.index(after: dot)
                    if next < host.endIndex, suffixes.contains(String(host[next...])) {
                        return true
                    }
                    start = next
                }
                return false
            }
        }

        private let rules: [CompiledRule]
        private let globalRuleIndices: [Int]
        private let exactDomainIndex: [String: [Int]]
        private let suffixDomainIndex: [String: [Int]]
        let compiledRegexCount: Int
        var ruleCount: Int { rules.count }

        init(json: String) {
            let decoded = (try? JSONDecoder().decode([CosmeticRule].self, from: Data(json.utf8))) ?? []
            self.init(rules: decoded)
        }

        init(rules rawRules: [CosmeticRule]) {
            var compiled: [CompiledRule] = []
            compiled.reserveCapacity(rawRules.count)
            var globalIndices: [Int] = []
            var exactIndex: [String: [Int]] = [:]
            var suffixIndex: [String: [Int]] = [:]
            var regexCache: [String: NSRegularExpression] = [:]

            func compileRegexes(_ patterns: [String]) -> [NSRegularExpression] {
                patterns.compactMap { pattern in
                    if let cached = regexCache[pattern] { return cached }
                    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                        return nil
                    }
                    regexCache[pattern] = regex
                    return regex
                }
            }

            for raw in rawRules {
                var ifDomains: DomainMatcher?
                var unlessDomains: DomainMatcher?
                var ifTopURL: [NSRegularExpression]?
                var unlessTopURL: [NSRegularExpression]?
                var unsupported = false

                for (condition, filter) in raw.trigger {
                    guard case .patterns(let patterns) = filter else { continue }
                    switch condition {
                    case "if-domain":
                        ifDomains = DomainMatcher(patterns: patterns)
                    case "unless-domain":
                        unlessDomains = DomainMatcher(patterns: patterns)
                    case "if-top-url":
                        ifTopURL = compileRegexes(patterns)
                    case "unless-top-url":
                        unlessTopURL = compileRegexes(patterns)
                    default:
                        unsupported = true
                    }
                }

                let index = compiled.count
                compiled.append(CompiledRule(
                    selector: raw.action.selector,
                    ifDomains: ifDomains,
                    unlessDomains: unlessDomains,
                    ifTopURL: ifTopURL,
                    unlessTopURL: unlessTopURL,
                    unsupported: unsupported
                ))

                guard !unsupported else { continue }
                if let ifDomains {
                    for host in ifDomains.exact { exactIndex[host, default: []].append(index) }
                    for suffix in ifDomains.suffixes { suffixIndex[suffix, default: []].append(index) }
                } else {
                    globalIndices.append(index)
                }
            }

            self.rules = compiled
            self.globalRuleIndices = globalIndices
            self.exactDomainIndex = exactIndex
            self.suffixDomainIndex = suffixIndex
            self.compiledRegexCount = regexCache.count
        }

        func selectors(for top: URL, host: String) -> [String] {
            let topString = top.absoluteString as NSString
            let topRange = NSRange(location: 0, length: topString.length)

            var domainCandidates: [Int] = []
            if let exact = exactDomainIndex[host] {
                domainCandidates.append(contentsOf: exact)
            }
            if let suffix = suffixDomainIndex[host] {
                domainCandidates.append(contentsOf: suffix)
            }
            var start = host.startIndex
            while let dot = host[start...].firstIndex(of: ".") {
                let next = host.index(after: dot)
                if next < host.endIndex, let suffix = suffixDomainIndex[String(host[next...])] {
                    domainCandidates.append(contentsOf: suffix)
                }
                start = next
            }

            if domainCandidates.isEmpty {
                return globalRuleIndices.compactMap { index in
                    let rule = rules[index]
                    return rule.matches(topString: topString, topRange: topRange, host: host) ? rule.selector : nil
                }
            }

            // Merge global and domain-indexed candidates in exact original rule order without duplicates.
            var seen = Set<Int>(minimumCapacity: globalRuleIndices.count + domainCandidates.count)
            var candidates: [Int] = []
            candidates.reserveCapacity(globalRuleIndices.count + domainCandidates.count)
            for index in globalRuleIndices where seen.insert(index).inserted {
                candidates.append(index)
            }
            for index in domainCandidates where seen.insert(index).inserted {
                candidates.append(index)
            }
            candidates.sort()

            var result: [String] = []
            result.reserveCapacity(candidates.count)
            for index in candidates {
                let rule = rules[index]
                if rule.matches(topString: topString, topRange: topRange, host: host) {
                    result.append(rule.selector)
                }
            }
            return result
        }
    }

    // MARK: - Cheap CMP Probe Index

    struct ProbeIndex: @unchecked Sendable {
        /// Generic CSS selectors grouped into small chunks for fast native querySelector evaluation.
        let genericSelectorGroups: [[String]]
        let specificDomainPatterns: [String: [NSRegularExpression]]
        let specificFallbackPatterns: [NSRegularExpression]

        private static let builtInCMPSelectors: [String] = [
            // TrustArc-top
            "#truste-show-consent", "#truste-consent-track", "#truste-consent-button",
            "#truste-consent-content", "#trustarc-banner-overlay",
            // Cookiebot (DOM dialog or script tag hints for main-world window.Cookiebot)
            "#CybotCookiebotDialog", "[id^='CybotCookiebot']", "script#Cookiebot", "script[src*='cookiebot']",
            // ConsentManager (DOM box or script tag hints for main-world window.__cmp)
            "#cmpbox", "#cmpwrapper", "script[src*='consentmanager']", "script[src*='consensu']",
            // Evidon
            "#_evidon_banner", "#_evidon-barrier-wrapper",
            // OneTrust
            "#onetrust-banner-sdk", "#onetrust-pc-sdk", "script[src*='cookielaw.org']", "script[src*='onetrust']",
            // Klaro
            ".klaro > .cookie-modal", ".klaro > .cookie-notice",
            // Uniconsent
            "#uniccmp", ".unic",
            // TikTok
            "tiktok-cookie-banner",
            // Admiral
            "div > div[class*=Card] > div[class*=Frame] > div[class*=Pills] > button[class*=Pills__StyledPill]",
            "script[src*='admiral']",
            // Sourcepoint main-frame container
            "div[id^='sp_message_container_']", "#sp_privacy_manager_container"
        ]

        /// CSS supersets for the 4 XPath detectCmp selectors in compact-rules 18.9.0.
        private static let xpathCSSSupersets: [String: String] = [
            #"xpath///*[@id="modal"]/div/header"#: "#modal > div > header",
            "xpath///div[@id='cookie']//a[contains(@class,'remove_cookie') and contains(@onclick,'/cookie/close') and (normalize-space(.)='OK' or normalize-space(.)='x' or normalize-space(.)='×')]": "div#cookie a.remove_cookie",
            "xpath///div[@id='qtip-growl-container']/div[contains(@class,'qtip-jgrowl')][.//div[contains(@class,'qtip-title')][contains(., 'ookie')]]": "div#qtip-growl-container > div.qtip-jgrowl",
            "xpath///div[contains(@class,'cookie-box__in')]//*[contains(concat(' ',normalize-space(@class),' '),' cookie-box__btn ')][normalize-space()='OK' or normalize-space()='ＯＫ' or normalize-space()='確認しました' or normalize-space()='閉じる']": "div.cookie-box__in"
        ]

        private static let simpleDomainPatternRegex: NSRegularExpression? = try? NSRegularExpression(
            pattern: #"^\^https\??://(?:\((?:\?:)?(?:www|\\w\+|\[[^\]]+\][+*]?|\[\^/\]\+|\.\*)\??\\\.\)\??|(?:www\\\.)\?)?([a-z0-9-]+(?:\\\.[a-z0-9-]+)+)(?:/|\$|\\?|\(\?|$)"#,
            options: [.caseInsensitive]
        )

        private static let sourcepointPaths: Set<String> = [
            "/index.html", "/privacy-manager/index.html", "/ccpa_pm/index.html", "/us_pm/index.html"
        ]

        private static let sourcepointParams: Set<String> = [
            "message_id", "requestUUID", "consentUUID"
        ]

        /// Close unclosed attribute brackets (e.g. `a[href^="...`) that CSS EOF
        /// recovery accepts standalone but that break when joined with `,`.
        private static func normalizeSelectorForGrouping(_ selector: String) -> String {
            var quote: Character?
            var escaped = false
            var openBrackets = 0
            for ch in selector {
                if escaped { escaped = false; continue }
                if ch == "\\" { escaped = true; continue }
                if let activeQuote = quote {
                    if ch == activeQuote { quote = nil }
                    continue
                }
                if ch == "\"" || ch == "'" { quote = ch }
                else if ch == "[" { openBrackets += 1 }
                else if ch == "]", openBrackets > 0 { openBrackets -= 1 }
            }
            guard openBrackets > 0 else { return selector }
            return selector + String(repeating: "]", count: openBrackets)
        }

        init?(compactRulesData: Data) {
            guard let root = try? JSONSerialization.jsonObject(with: compactRulesData) as? [String: Any],
                  let strings = root["s"] as? [String],
                  let rules = root["r"] as? [[Any]],
                  let index = root["index"] as? [String: Any],
                  let genericRange = index["genericRuleRange"] as? [Int], genericRange.count == 2,
                  let specificRange = index["specificRuleRange"] as? [Int], specificRange.count == 2 else { return nil }

            func collectSelectors(from steps: Any, into set: inout Set<String>) {
                guard let array = steps as? [[String: Any]] else { return }
                for step in array {
                    if let negated = step["negated"] as? Bool, negated { continue }
                    if let e = step["e"] as? Int, strings.indices.contains(e) {
                        set.insert(strings[e])
                    } else if let e = step["e"] as? String {
                        set.insert(e)
                    } else if let v = step["v"] as? Int, strings.indices.contains(v) {
                        set.insert(strings[v])
                    } else if let v = step["v"] as? String {
                        set.insert(v)
                    } else if let exists = step["exists"] as? String {
                        set.insert(exists)
                    } else if let chain = step["exists"] as? [String], let hostSelector = chain.first {
                        set.insert(hostSelector)
                    } else if let anySteps = step["any"] {
                        collectSelectors(from: anySteps, into: &set)
                    }
                }
            }

            var rawGenericSelectors = Set<String>(Self.builtInCMPSelectors)
            let gStart = max(0, genericRange[0])
            let gEnd = min(rules.count, genericRange[1])
            if gStart < gEnd {
                for i in gStart..<gEnd {
                    let rule = rules[i]
                    guard rule.count >= 7,
                          let cosmetic = rule[2] as? Int, cosmetic != 1, // enableCosmeticRules: false
                          let runContext = rule[4] as? Int, runContext != 1 else { continue } // main-frame applicable
                    collectSelectors(from: rule[6], into: &rawGenericSelectors)
                }
            }

            var cssSelectors: [String] = []
            cssSelectors.reserveCapacity(rawGenericSelectors.count)
            for selector in rawGenericSelectors.sorted() {
                if let superset = Self.xpathCSSSupersets[selector] {
                    cssSelectors.append(superset)
                } else if selector.hasPrefix("xpath/") || selector.hasPrefix("text/") || selector.contains(":contains(") {
                    continue
                } else if !selector.isEmpty {
                    cssSelectors.append(Self.normalizeSelectorForGrouping(selector))
                }
            }

            let chunkSize = 40
            var groups: [[String]] = []
            groups.reserveCapacity((cssSelectors.count + chunkSize - 1) / chunkSize)
            var offset = 0
            while offset < cssSelectors.count {
                let end = min(offset + chunkSize, cssSelectors.count)
                groups.append(Array(cssSelectors[offset..<end]))
                offset = end
            }
            self.genericSelectorGroups = groups

            var domainPatterns: [String: [NSRegularExpression]] = [:]
            var fallbackPatterns: [NSRegularExpression] = []
            var seenPatterns = Set<String>()
            let sStart = max(0, specificRange[0])
            let sEnd = min(rules.count, specificRange[1])
            if sStart < sEnd {
                for i in sStart..<sEnd {
                    let rule = rules[i]
                    guard rule.count >= 5,
                          let cosmetic = rule[2] as? Int, cosmetic != 1,
                          let runContext = rule[4] as? Int, runContext != 1,
                          let pattern = rule[3] as? String, !pattern.isEmpty,
                          seenPatterns.insert(pattern).inserted,
                          let regex = try? NSRegularExpression(pattern: pattern, options: []) else { continue }
                    if let domainRegex = Self.simpleDomainPatternRegex,
                       let match = domainRegex.firstMatch(in: pattern, range: NSRange(pattern.startIndex..., in: pattern)),
                       let range = Range(match.range(at: 1), in: pattern),
                       Self.domainEndsPattern(pattern[range.upperBound...]), !pattern.contains("|") {
                        let domain = pattern[range].replacingOccurrences(of: "\\.", with: ".").lowercased()
                        domainPatterns[domain, default: []].append(regex)
                    } else {
                        fallbackPatterns.append(regex)
                    }
                }
            }
            self.specificDomainPatterns = domainPatterns
            self.specificFallbackPatterns = fallbackPatterns
        }

        /// A pattern is indexed under its domain only when nothing after the domain can widen
        /// the host (e.g. `music\.amazon\.(com|co\.uk)` or a trailing optional group); anything
        /// else stays in the fallback list, which is checked for every page.
        static func domainEndsPattern(_ rest: Substring) -> Bool {
            rest.isEmpty || rest.hasPrefix("/") || rest.hasPrefix("\\/") || rest.hasPrefix("$")
        }

        func matchesSpecificURL(_ url: URL, host: String) -> Bool {
            if host == "ccpa-notice.sp-prod.net" || host == "ccpa-pm.sp-prod.net" {
                return true
            }
            if Self.sourcepointPaths.contains(url.path),
               let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
               items.contains(where: { Self.sourcepointParams.contains($0.name) }) {
                return true
            }

            let urlString = url.absoluteString
            let fullRange = NSRange(location: 0, length: (urlString as NSString).length)

            if let patterns = specificDomainPatterns[host],
               patterns.contains(where: { $0.firstMatch(in: urlString, range: fullRange) != nil }) {
                return true
            }
            var start = host.startIndex
            while let dot = host[start...].firstIndex(of: ".") {
                let next = host.index(after: dot)
                if next < host.endIndex,
                   let patterns = specificDomainPatterns[String(host[next...])],
                   patterns.contains(where: { $0.firstMatch(in: urlString, range: fullRange) != nil }) {
                    return true
                }
                start = next
            }
            return specificFallbackPatterns.contains { $0.firstMatch(in: urlString, range: fullRange) != nil }
        }
    }

    static var isAvailable: Bool { manifestPresent && !bundleVerifiedUnavailable }

    private static let mainProbeSource: String = prefix + """
        (() => {
            if (window !== window.top || !/^https?:$/.test(location.protocol)) return;
            const doc = window.__orivConsentDoc || (window.__orivConsentDoc = Math.random().toString(36).slice(2));
            void window.webkit.messageHandlers.orivConsent.postMessage({ type: 'probeMain', doc }).catch(() => {});
        })();
        """

    private static let frameProbeSource: String = {
        let domains = cmpDomains.map { "'\($0)'" }.joined(separator: ",")
        return prefix + """
            (() => {
                if (window === window.top || !/^https?:$/.test(location.protocol)) return;
                const host = location.hostname.replace(/\\.$/, '');
                if ([\(domains)].some(domain => host === domain || host.endsWith('.' + domain))) {
                    void window.webkit.messageHandlers.orivConsent.postMessage({ type: 'startFrame' }).catch(() => {});
                }
            })();
            """
    }()

    /// Looks for any generic CMP selector. It never waits in the page: WebKit pauses a page that
    /// leaves the window, so a timer there might never fire, and the pending call would keep the
    /// web view of a closed or sleeping tab alive.
    static let domProbeScript = """
        for (const group of groups) {
            try {
                if (document.querySelector(group.join(','))) return true;
            } catch {
                for (const selector of group) {
                    try {
                        if (document.querySelector(selector)) return true;
                    } catch {}
                }
            }
        }
        return false;
        """

    weak var tab: BrowserTab?
    init(tab: BrowserTab) { self.tab = tab }

    static func update(_ controller: WKUserContentController, enabled: Bool) {
        let shouldInstall = enabled && isAvailable
        let current = controller.userScripts.filter { $0.source.hasPrefix(prefix) }.count
        if current == (shouldInstall ? 2 : 0) { return }
        controller.removeUserScripts { $0.source.hasPrefix(prefix) }
        if shouldInstall {
            warmUp()
            controller.addUserScript(WKUserScript(source: mainProbeSource, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world))
            controller.addUserScript(WKUserScript(source: frameProbeSource, injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: world))
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        if message.frameInfo.isMainFrame, let body = message.body as? [String: Any], body["type"] as? String == "probeMain" {
            let page = ProbedPage(view: message.webView, frame: message.frameInfo, doc: body["doc"] as? String)
            return (await probeMain(page), nil)
        }
        guard let tab, let view = message.webView, let top = view.url, let topHost = AdBlocker.host(for: top),
              let frameHost = AdBlocker.host(for: message.frameInfo.request.url),
              tab.allowsCookieRejection(on: top), tab.allowsCookieRejection(on: message.frameInfo.request.url),
              message.frameInfo.isMainFrame || Self.cmpDomains.contains(where: { frameHost == $0 || frameHost.hasSuffix("." + $0) }),
              let body = message.body as? [String: Any], let type = body["type"] as? String else { return (false, nil) }

        let frame = message.frameInfo
        switch type {
        case "startFrame" where !frame.isMainFrame:
            if let bundle = await Self.preparedBundle(),
               view.url == top, tab.allowsCookieRejection(on: top) {
                Self.warmUpSnippets(runtime: bundle.runtime)
                _ = try? await view.evaluateJavaScript(bundle.source, in: frame, contentWorld: Self.world)
            }
        case "eval":
            guard let name = body["snippet"] as? String else { return (false, nil) }
            let snippets = await Self.preparedSnippets()
            guard let source = snippets[name] else { return (false, nil) }
            let result = try? await view.callAsyncJavaScript("return Boolean((\(source))());",
                arguments: [:], in: frame, contentWorld: .page)
            return (result as? Bool ?? false, nil)
        case "hide":
            guard let doc = body["doc"] as? String, !doc.isEmpty else { return (false, nil) }
            await runFallback(tab: tab, view: view, frame: frame, top: top, topHost: topHost, doc: doc)
        case "handled":
            if let cmp = body["cmp"] as? String, cmp.count <= 100, view.url == top {
                tab.cookieBannerResult = "Opt-out rule completed (\(cmp))"
            }
        default: break
        }
        return (true, nil)
    }

    /// Finds out whether a page needs the full Autoconsent bundle, and injects it or hides the banner.
    ///
    /// This waits (for the rules, and half a second before looking again), so it holds the tab and
    /// its web view only while it uses them. After each wait it checks that the frame still shows
    /// the same document. A same-document URL change (replaceState, a fragment, a client-side
    /// redirect) keeps it, and the current URL is what rules match against.
    private func probeMain(_ page: ProbedPage) async -> Bool {
        guard page.allowed(for: tab) != nil, AdBlocker.host(for: page.frame.request.url) != nil,
              tab?.allowsCookieRejection(on: page.frame.request.url) == true,
              let bundle = await Self.preparedBundle(),
              await page.isSameDocument(), let (url, host) = page.allowed(for: tab) else { return false }
        if bundle.probe.matchesSpecificURL(url, host: host) {
            Self.warmUpSnippets(runtime: bundle.runtime)
            await page.inject(bundle.source)
            return true
        }
        let groups: [String: Any] = ["groups": bundle.probe.genericSelectorGroups]
        var detected = await page.call(Self.domProbeScript, groups, in: Self.world)
        if !detected {
            // Once more after 500 ms, matching Autoconsent's `detectRetries: 1`.
            try? await Task.sleep(for: .milliseconds(500))
            detected = await page.call(Self.domProbeScript, groups, in: Self.world)
        }
        if !detected {
            // Cookiebot and ConsentManager are detected by page globals that a renamed or inlined
            // loader can hide from the DOM probe; checking them costs one tiny evaluation.
            detected = await page.call(Self.pageGlobalsProbe, in: .page)
        }
        guard await page.isSameDocument(), let (url, host) = page.allowed(for: tab) else { return false }
        if detected {
            Self.warmUpSnippets(runtime: bundle.runtime)
            await page.inject(bundle.source)
        } else {
            _ = await Self.preparedFallbackRules()
            guard let tab, let view = page.view, let doc = page.doc else { return false }
            await runFallback(tab: tab, view: view, frame: page.frame, top: url, topHost: host, doc: doc)
        }
        return true
    }

    /// A page being probed. Its web view is held weakly, so closing the tab or putting it to sleep
    /// releases the page at once. Every script it runs answers without waiting.
    @MainActor private struct ProbedPage {
        weak var view: WKWebView?
        let frame: WKFrameInfo
        /// The mark that `mainProbeSource` left on the document that asked.
        let doc: String?

        /// The current URL and host, if cookie handling is allowed there.
        func allowed(for tab: BrowserTab?) -> (URL, String)? {
            guard let tab, let url = view?.url, let host = AdBlocker.host(for: url),
                  tab.allowsCookieRejection(on: url) else { return nil }
            return (url, host)
        }
        func isSameDocument() async -> Bool {
            guard let doc else { return true }
            return await call("return window.__orivConsentDoc === doc;", ["doc": doc], in: CookieConsent.world)
        }
        func call(_ script: String, _ arguments: [String: Any] = [:], in world: WKContentWorld) async -> Bool {
            guard let view else { return false }
            return (try? await view.callAsyncJavaScript(script, arguments: arguments, in: frame, contentWorld: world)) as? Bool ?? false
        }
        func inject(_ source: String) async {
            guard let view else { return }
            _ = try? await view.evaluateJavaScript(source, in: frame, contentWorld: CookieConsent.world)
        }
    }

    static let pageGlobalsProbe = "return typeof window.Cookiebot === 'object' && window.Cookiebot !== null || typeof window.__cmp === 'function';"

    /// Adds the hiding rules to the document that asked for them, named by its mark `doc`.
    private func runFallback(tab: BrowserTab, view: WKWebView, frame: WKFrameInfo, top: URL, topHost: String, doc: String) async {
        let revision = tab.documentRevision
        let rules = await Self.preparedFallbackRules()
        guard view.url?.host == top.host, tab.allowsCookieRejection(on: top) else { return }
        // Close to a thousand patterns. The rules never change, so they're matched away from the main thread.
        let selectors = await Task.detached(priority: .userInitiated) { rules.selectors(for: top, host: topHost) }.value
        guard view.url?.host == top.host, tab.allowsCookieRejection(on: top) else { return }
        guard await applyFallback(selectors, to: view, frame: frame, doc: doc) else { return }
        // The main frame answers when someone asks (`checkCookieBanner`). A platform's own frame may
        // be gone by then, so it answers now; there are few of these.
        if !frame.isMainFrame, await Self.hidesBanner(in: view, frame: frame), view === tab.webViewIfLoaded,
           tab.documentRevision == revision, view.url?.host == top.host, tab.cookieBannerResult == nil {
            tab.cookieBannerResult = Self.hiddenOnly
        }
    }

    fileprivate static let hiddenOnly = "Hidden only"

    /// Whether the rules hide anything in the frame now. One search for each rule, hundreds in all.
    fileprivate static func hidesBanner(in view: WKWebView, frame: WKFrameInfo?) async -> Bool {
        let value = try? await view.callAsyncJavaScript("""
            return (window.__orivConsentSheets ?? []).some(sheet => Array.from(sheet.cssRules)
                .some(rule => rule.selectorText && document.querySelector(rule.selectorText)));
            """, arguments: [:], in: frame, contentWorld: world)
        return value as? Bool ?? false
    }

    /// Returns false if the page moved on while its rules were matched.
    private func applyFallback(_ selectors: [String], to view: WKWebView, frame: WKFrameInfo, doc: String) async -> Bool {
        do {
            return try await view.callAsyncJavaScript("""
                if (!doc || window.__orivConsentDoc !== doc) return false;
                const sheet = new CSSStyleSheet();
                sheet.replaceSync(selectors.map(selector => selector + '{display:none!important}').join('\\n'));
                document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
                (window.__orivConsentSheets ??= []).push(sheet);
                \(CookieBannerRestoration.source)
                return true;
                """, arguments: ["selectors": selectors, "doc": doc], in: frame, contentWorld: Self.world) as? Bool ?? false
        } catch {
            #if DEBUG
            print("Oriv: cookie fallback CSS could not be applied: \(error.localizedDescription)")
            #endif
            return false
        }
    }
}

extension BrowserTab {
    /// Works out whether hiding rules hide anything on this page, for the privacy popover. Pages
    /// aren't searched for it until someone looks.
    public func checkCookieBanner() async {
        guard cookieBannerResult == nil, let view = webViewIfLoaded else { return }
        let revision = documentRevision
        guard await CookieConsent.hidesBanner(in: view, frame: nil), documentRevision == revision,
              cookieBannerResult == nil else { return }
        cookieBannerResult = CookieConsent.hiddenOnly
    }
}
