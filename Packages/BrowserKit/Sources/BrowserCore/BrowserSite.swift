import Darwin
import Foundation
import os

/// Site boundaries include the private section of the Public Suffix List,
/// so separate tenants of a shared hosting service stay separate.
public struct BrowserSite: Hashable, Sendable {
    public let domain: String

    public init?(url: URL) {
        guard AddressResolver.isWebURL(url), let host = url.host else { return nil }
        self.init(host: host)
    }

    public init?(host: String) {
        guard let host = Self.normalizedHost(host) else { return nil }
        domain = Self.suffixes?.registrableDomain(host) ?? host
    }

    /// Parse the Public Suffix List off the main thread so the first site lookup
    /// does not stall launch or navigation. Safe to call repeatedly.
    public static func warmUp() {
        SuffixLoader.shared.warmUp()
    }

    static var isSuffixListLoaded: Bool {
        SuffixLoader.shared.isLoaded
    }

    public func contains(_ url: URL) -> Bool { BrowserSite(url: url) == self }
    public func contains(host: String) -> Bool { BrowserSite(host: host) == self }

    public static var suffixLicense: String {
        guard let url = Bundle.module.url(forResource: "MPL-2.0", withExtension: "txt") else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    private static func isHostnameByte(_ byte: UInt8) -> Bool {
        (byte >= 0x61 && byte <= 0x7A) // a-z
            || (byte >= 0x30 && byte <= 0x39) // 0-9
            || byte == 0x2D // -
            || byte == 0x2E // .
            || byte == 0x5F // _
    }

    private static func isValidNormalizedASCIIHost(_ host: String) -> Bool {
        var previousWasDot = false
        for byte in host.utf8 {
            guard isHostnameByte(byte) else { return false }
            if byte == 0x2E {
                if previousWasDot { return false }
                previousWasDot = true
            } else {
                previousWasDot = false
            }
        }
        return true
    }

    private static func normalizedHost(_ value: String) -> String? {
        var slice = value[...]
        while slice.first == "." { slice = slice.dropFirst() }
        while slice.last == "." { slice = slice.dropLast() }
        guard !slice.isEmpty else { return nil }

        let utf8 = slice.utf8
        let firstByte = utf8[utf8.startIndex]
        let isASCII = utf8.allSatisfy { $0 < 128 }
        let needsLowercase = !isASCII || utf8.contains { $0 >= 0x41 && $0 <= 0x5A }
        let host = needsLowercase ? slice.lowercased() : String(slice)

        // WebKit canonicalizes IP literals before exposing them as URLs or cookie domains.
        // inet_aton also handles legacy shortened IPv4 spellings in older history.
        // Fast-path: IPv6 literals always contain ':', and inet_aton inputs always start with an ASCII digit.
        if firstByte >= 0x30 && firstByte <= 0x39 {
            var ipv4 = in_addr()
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            if inet_aton(host, &ipv4) == 1, inet_ntop(AF_INET, &ipv4, &buffer, socklen_t(buffer.count)) != nil {
                return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            }
        }
        if host.utf8.contains(0x3A) { // ':'
            let ip = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
            var ipv6 = in6_addr()
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            if inet_pton(AF_INET6, ip, &ipv6) == 1, inet_ntop(AF_INET6, &ipv6, &buffer, socklen_t(buffer.count)) != nil {
                return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            }
        }

        let ascii = isASCII ? host : URL(string: "https://" + host)?.host?.lowercased()
        guard let ascii, !ascii.isEmpty, isValidNormalizedASCIIHost(ascii) else { return nil }
        return ascii
    }

    private static var suffixes: SuffixRules? { SuffixLoader.shared.rules }

    private final class SuffixLoader: @unchecked Sendable {
        static let shared = SuffixLoader()
        private let lock = OSAllocatedUnfairLock(initialState: State())

        private struct State: @unchecked Sendable {
            var workItem: DispatchWorkItem?
            var syncGroup: DispatchGroup?
            var loaded = false
            var rules: SuffixRules?
        }

        private struct WorkBox: @unchecked Sendable {
            let item: DispatchWorkItem
        }

        private enum Action: @unchecked Sendable {
            case ready(SuffixRules?)
            case waitWorkItem(DispatchWorkItem)
            case waitGroup(DispatchGroup)
            case loadSync(DispatchGroup)
        }

        var isLoaded: Bool {
            lock.withLock(\.loaded)
        }

        func warmUp() {
            let box: WorkBox? = lock.withLock { state in
                guard !state.loaded, state.workItem == nil, state.syncGroup == nil else { return nil }
                let item = DispatchWorkItem(qos: .utility) { [self] in
                    let parsed = Self.loadRules()
                    lock.withLock { state in
                        state.rules = parsed
                        state.loaded = true
                        state.workItem = nil
                    }
                }
                state.workItem = item
                return WorkBox(item: item)
            }
            if let box {
                DispatchQueue.global(qos: .utility).async(execute: box.item)
            }
        }

        var rules: SuffixRules? {
            let action: Action = lock.withLock { state in
                if state.loaded { return .ready(state.rules) }
                if let workItem = state.workItem { return .waitWorkItem(workItem) }
                if let group = state.syncGroup { return .waitGroup(group) }
                let group = DispatchGroup()
                group.enter()
                state.syncGroup = group
                return .loadSync(group)
            }
            switch action {
            case .ready(let rules):
                return rules
            case .waitWorkItem(let workItem):
                // DispatchWorkItem.wait() propagates QoS to avoid priority inversion.
                workItem.wait()
                return lock.withLock(\.rules)
            case .waitGroup(let group):
                group.wait()
                return lock.withLock(\.rules)
            case .loadSync(let group):
                let parsed = Self.loadRules()
                lock.withLock { state in
                    state.rules = parsed
                    state.loaded = true
                    state.syncGroup = nil
                }
                group.leave()
                return parsed
            }
        }

        private static func loadRules() -> SuffixRules? {
            guard let url = Bundle.module.url(forResource: "public_suffix_list", withExtension: "dat"),
                  let list = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return SuffixRules(list)
        }
    }

    struct SuffixRules: Sendable, Equatable {
        var exact = Set<String>()
        var wildcard = Set<String>()
        var exceptions = Set<String>()

        init(_ list: String) {
            exact.reserveCapacity(10_500)
            wildcard.reserveCapacity(256)
            exceptions.reserveCapacity(64)
            let utf8 = list.utf8
            var index = utf8.startIndex
            let end = utf8.endIndex
            while index < end {
                var lineEnd = index
                while lineEnd < end {
                    let b = utf8[lineEnd]
                    if b == 0x0A || b == 0x0D { break }
                    utf8.formIndex(after: &lineEnd)
                }
                defer {
                    index = lineEnd
                    while index < end && (utf8[index] == 0x0A || utf8[index] == 0x0D) {
                        utf8.formIndex(after: &index)
                    }
                }
                // Skip leading ASCII whitespace on line, then check for empty or "//" comment.
                var tokenStart = index
                while tokenStart < lineEnd && (utf8[tokenStart] == 0x20 || utf8[tokenStart] == 0x09) {
                    utf8.formIndex(after: &tokenStart)
                }
                guard tokenStart < lineEnd else { continue }
                if utf8[tokenStart] == 0x2F {
                    let next = utf8.index(after: tokenStart)
                    if next < lineEnd && utf8[next] == 0x2F { continue }
                }
                var tokenEnd = tokenStart
                while tokenEnd < lineEnd && utf8[tokenEnd] != 0x20 && utf8[tokenEnd] != 0x09 {
                    utf8.formIndex(after: &tokenEnd)
                }
                let first = utf8[tokenStart]
                if first == 0x21 { // '!'
                    let ruleStart = utf8.index(after: tokenStart)
                    if let host = BrowserSite.normalizedHost(String(decoding: utf8[ruleStart..<tokenEnd], as: UTF8.self)) {
                        exceptions.insert(host)
                    }
                } else if first == 0x2A { // '*'
                    let second = utf8.index(after: tokenStart)
                    if second < tokenEnd && utf8[second] == 0x2E { // '.'
                        let ruleStart = utf8.index(after: second)
                        if let host = BrowserSite.normalizedHost(String(decoding: utf8[ruleStart..<tokenEnd], as: UTF8.self)) {
                            wildcard.insert(host)
                        }
                    } else if let host = BrowserSite.normalizedHost(String(decoding: utf8[tokenStart..<tokenEnd], as: UTF8.self)) {
                        exact.insert(host)
                    }
                } else if let host = BrowserSite.normalizedHost(String(decoding: utf8[tokenStart..<tokenEnd], as: UTF8.self)) {
                    exact.insert(host)
                }
            }
        }

        func registrableDomain(_ host: String) -> String {
            var ipv4 = in_addr()
            guard !host.contains(":"), inet_pton(AF_INET, host, &ipv4) != 1 else { return host }
            let labels = host.split(separator: ".")
            var suffixLength = 1
            for start in labels.indices {
                let suffix = labels[start...].joined(separator: ".")
                let length = labels.count - start
                if exceptions.contains(suffix) {
                    suffixLength = length - 1
                    break
                }
                if exact.contains(suffix) { suffixLength = max(suffixLength, length) }
                if start > 0, wildcard.contains(suffix) { suffixLength = max(suffixLength, length + 1) }
            }
            return labels.count > suffixLength ? labels.suffix(suffixLength + 1).joined(separator: ".") : host
        }
    }
}

public struct SiteHistoryDeletion: Hashable, Sendable {
    public let site: BrowserSite
    public let through: Date

    public init(site: BrowserSite, through: Date) {
        self.site = site
        self.through = through
    }

    static func cutoffs(_ deletions: some Sequence<Self>) -> [BrowserSite: Date] {
        Dictionary(deletions.map { ($0.site, $0.through) }, uniquingKeysWith: max)
    }
}
