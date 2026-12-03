#if os(macOS) && ORIV_BENCH
import Foundation
import WebKit

/// Only compiled into the optimized benchmark build.
public enum BenchmarkOptions {
    public static let disabled = Set((ProcessInfo.processInfo.environment["ORIV_BENCH_DISABLE"] ?? "").split(separator: ",").map(String.init))
    public static let tabMapEnabled = ProcessInfo.processInfo.environment["ORIV_BENCH_TABMAP"] == "1"
    /// Overrides the live-tab budget (8) for like-for-like live-site runs; nil keeps the shipping value.
    public static let liveTabBudget = ProcessInfo.processInfo.environment["ORIV_BENCH_LIVE_TABS"].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }

    static let networkRuleLimit: Int? = {
        guard let raw = ProcessInfo.processInfo.environment["ORIV_BENCH_NETWORK_RULES"],
              let limit = Int(raw), limit >= 0 else { return nil }
        return limit
    }()
    static let keepNetworkExceptions = ProcessInfo.processInfo.environment["ORIV_BENCH_NETWORK_EXCEPTIONS"] != "off"
    /// A directory laid out like the bundled `Privacy` resources (manifest plus lists), used in their
    /// place so one session can compare two list builds.
    /// `ORIV_BENCH_IDLE_DISCARD=<seconds>` replaces the 10-minute idle age for discarding background tabs.
    static let idleDiscardInterval = ProcessInfo.processInfo.environment["ORIV_BENCH_IDLE_DISCARD"]
        .flatMap(TimeInterval.init).flatMap { $0 > 0 ? $0 : nil }
    static let privacyRulesDirectory = ProcessInfo.processInfo.environment["ORIV_BENCH_PRIVACY_RULES"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    static func trace(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    @MainActor private static var didReportNetworkRules = false

    @MainActor static func reportNetworkRuleCount(_ count: Int) {
        guard !didReportNetworkRules else { return }
        didReportNetworkRules = true
        FileHandle.standardOutput.write(Data("ORIV_BENCH_NETWORK_RULE_COUNT \(count)\n".utf8))
    }

    /// Count non-exception rules against the budget. Each retained chunk keeps its
    /// own exceptions in source order because they only affect earlier rules in that list.
    static func trimNetworkChunk(_ rules: [[String: Any]], limit: Int, keepExceptions: Bool)
        -> (rules: [[String: Any]], blockCount: Int) {
        guard limit > 0 else { return ([], 0) }
        var blockCount = 0
        let kept = rules.filter { rule in
            if (rule["action"] as? [String: Any])?["type"] as? String == "ignore-previous-rules" {
                return keepExceptions
            }
            guard blockCount < limit else { return false }
            blockCount += 1
            return true
        }
        return (blockCount > 0 ? kept : [], blockCount)
    }

    @MainActor public static var onTabMapChange: (() -> Void)?

    @MainActor public static func notifyTabMapChange() {
        guard tabMapEnabled else { return }
        onTabMapChange?()
    }

    @MainActor private static var namesBySource: [String: String] = [:]

    @MainActor public static func noteScript(_ name: String, source: String) {
        namesBySource[source] = name
    }

    @MainActor public static func installedScripts(in controller: WKUserContentController) -> [[String: Any]] {
        controller.userScripts.map { script in
            ["name": namesBySource[script.source] ?? "unknown",
             "mainFrameOnly": script.isForMainFrameOnly,
             "time": script.injectionTime == .atDocumentStart ? "start" : "end"]
        }
    }
}
#endif
