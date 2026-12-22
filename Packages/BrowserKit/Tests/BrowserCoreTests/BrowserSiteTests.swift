import Darwin
import Foundation
import Testing
@testable import BrowserCore

@Suite struct BrowserSiteTests {
    @Test func warmUpParsesPublicSuffixListAndMatchesReferenceParser() async throws {
        BrowserSite.warmUp()
        let site = try #require(BrowserSite(host: "sub.example.co.uk"))
        #expect(site.domain == "example.co.uk")
        #expect(BrowserSite.isSuffixListLoaded)

        // Verify the optimized SuffixRules parser produces identical rule sets
        // to a clean reference parse of the bundled public_suffix_list.dat.
        let pslURL = try #require(
            BrowserSite.suffixLicense.isEmpty ? nil :
                Bundle.allBundles.compactMap { $0.url(forResource: "public_suffix_list", withExtension: "dat") }.first
        )
        let list = try String(contentsOf: pslURL, encoding: .utf8)

        let started = ContinuousClock.now
        let parsed = BrowserSite.SuffixRules(list)
        let elapsed = ContinuousClock.now - started
        #expect(parsed.exact.count > 8_000)
        #expect(!parsed.wildcard.isEmpty)
        #expect(!parsed.exceptions.isEmpty)

        // Spot-check representative ICANN, private, wildcard, exception, and IDN entries.
        #expect(parsed.registrableDomain("www.bbc.co.uk") == "bbc.co.uk")
        #expect(parsed.registrableDomain("a.foo.github.io") == "foo.github.io")
        #expect(parsed.registrableDomain("a.b.ck") == "a.b.ck")
        #expect(parsed.registrableDomain("a.www.ck") == "www.ck")
        #expect(parsed.registrableDomain("a.xn--85x722f.xn--55qx5d.cn") == "xn--85x722f.xn--55qx5d.cn")
        #expect(parsed.registrableDomain("127.0.0.1") == "127.0.0.1")
        #expect(parsed.registrableDomain("::1") == "::1")

        // Reference comparison using the original normalization rules.
        let hostnameBytes = Set("abcdefghijklmnopqrstuvwxyz0123456789-._".utf8)
        func referenceNormalize(_ value: String) -> String? {
            let host = value.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            guard !host.isEmpty else { return nil }
            let ip = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
            var ipv4 = in_addr()
            var ipv6 = in6_addr()
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            if inet_aton(ip, &ipv4) == 1, inet_ntop(AF_INET, &ipv4, &buffer, socklen_t(buffer.count)) != nil {
                return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            }
            if inet_pton(AF_INET6, ip, &ipv6) == 1, inet_ntop(AF_INET6, &ipv6, &buffer, socklen_t(buffer.count)) != nil {
                return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            }
            let ascii = host.utf8.allSatisfy { $0 < 128 } ? host : URL(string: "https://" + host)?.host?.lowercased()
            guard let ascii,
                  ascii.utf8.allSatisfy(hostnameBytes.contains),
                  ascii.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty }) else { return nil }
            return ascii
        }
        var refExact = Set<String>(), refWildcard = Set<String>(), refExceptions = Set<String>()
        let refStart = ContinuousClock.now
        for line in list.split(whereSeparator: \.isNewline) where !line.hasPrefix("//") {
            let rule = line.split(whereSeparator: \.isWhitespace).first ?? ""
            if rule.hasPrefix("!"), let host = referenceNormalize(String(rule.dropFirst())) {
                refExceptions.insert(host)
            } else if rule.hasPrefix("*."), let host = referenceNormalize(String(rule.dropFirst(2))) {
                refWildcard.insert(host)
            } else if let host = referenceNormalize(String(rule)) {
                refExact.insert(host)
            }
        }
        let refElapsed = ContinuousClock.now - refStart

        #expect(parsed.exact == refExact)
        #expect(parsed.wildcard == refWildcard)
        #expect(parsed.exceptions == refExceptions)
        print("PSL_PARSE_INDICATIVE optimized_ms=\(elapsed / .milliseconds(1)) reference_ms=\(refElapsed / .milliseconds(1))")
    }

    @Test func rejectsInvalidHostsAndNormalizesEdgeCases() {
        #expect(BrowserSite(host: "") == nil)
        #expect(BrowserSite(host: "...") == nil)
        #expect(BrowserSite(host: "a..b.com") == nil)
        #expect(BrowserSite(host: "bad host.com") == nil)
        #expect(BrowserSite(host: "0x7f.1")?.domain == "127.0.0.1")
        #expect(BrowserSite(host: "[::1]")?.domain == "::1")
        #expect(BrowserSite(host: "::1")?.domain == "::1")
        #expect(BrowserSite(host: "A.Example.COM.")?.domain == "example.com")
    }

    /// Many first lookups racing the warm-up must all get the same answer (a second
    /// DispatchWorkItem.wait() used to trap here).
    @Test func concurrentFirstLookupsDuringWarmUp() async {
        BrowserSite.warmUp()
        let domains = await withTaskGroup(of: String?.self) { group in
            for i in 0..<64 {
                group.addTask { BrowserSite(host: "a\(i).example.co.uk")?.domain }
            }
            return await group.reduce(into: [String?]()) { $0.append($1) }
        }
        #expect(domains.count == 64)
        #expect(domains.allSatisfy { $0 == "example.co.uk" })
    }

    /// The host normalisation is unchanged from 0.30: dots-only IDNA results and bracketed
    /// IPv4 literals keep their old answers.
    @Test func normalisationMatchesTheOriginal() {
        #expect(BrowserSite(host: "example\u{3002}") == nil)
        #expect(BrowserSite(host: "[127.0.0.1]")?.domain == "127.0.0.1")
        #expect(BrowserSite(host: "WWW.Example.COM.")?.domain == "example.com")
    }
}
