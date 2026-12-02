#if os(macOS) && ORIV_BENCH
import Foundation
import WebKit

/// Only compiled into the optimized benchmark build.
public enum BenchmarkOptions {
    public static let disabled = Set((ProcessInfo.processInfo.environment["ORIV_BENCH_DISABLE"] ?? "").split(separator: ",").map(String.init))
    public static let tabMapEnabled = ProcessInfo.processInfo.environment["ORIV_BENCH_TABMAP"] == "1"
    /// Overrides the live-tab budget (8) for like-for-like live-site runs; nil keeps the shipping value.
    public static let liveTabBudget = ProcessInfo.processInfo.environment["ORIV_BENCH_LIVE_TABS"].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }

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
