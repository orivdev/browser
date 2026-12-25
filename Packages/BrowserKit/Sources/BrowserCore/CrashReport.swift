#if os(macOS)
import Foundation

/// Only formatted, allowlisted fields survive parsing. Never surface a decoder error
/// to the UI because it can include text from the original report.
public struct CrashReport: Sendable {
    public enum Failure: Error { case tooLarge, wrongApp, notCrash, invalid }
    public static let fileLimit = 20 * 1024 * 1024
    public static let issueLimit = 2_000
    public static let title = "Oriv closed unexpectedly on Mac"
    public let text: String
    public let issueBody: String
    public let issueURL: URL

    public init(data: Data, bundleID: String) throws {
        guard data.count <= Self.fileLimit else { throw Failure.tooLarge }
        guard let split = data.firstIndex(of: 10), data.distance(from: data.startIndex, to: split) <= 16_384,
              Self.bounded(data) else { throw Failure.invalid }
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data[..<split]) else { throw Failure.invalid }
        guard header.bug_type == "309" else { throw Failure.notCrash }
        guard !bundleID.isEmpty, header.bundleID == bundleID else { throw Failure.wrongApp }
        guard let body = try? decoder.decode(Body.self, from: data[(split + 1)...]) else { throw Failure.invalid }
        guard body.bug_type == nil || body.bug_type == "309" else { throw Failure.notCrash }
        guard body.bundleInfo?.CFBundleIdentifier == nil || body.bundleInfo?.CFBundleIdentifier == bundleID else {
            throw Failure.wrongApp
        }
        guard body.threads.count <= 256, body.usedImages.count <= 2048,
              body.threads.indices.contains(body.faultingThread),
              body.threads.allSatisfy({ $0.frames.count <= 4096 }),
              (body.lastExceptionBacktrace?.count ?? 0) <= 4096 else { throw Failure.invalid }
        let summary = body.summary(header) + ["", "Crashed thread"]
        let top = body.frames(body.threads[body.faultingThread].frames)
        guard !top.isEmpty else { throw Failure.invalid }
        var lines = summary + top
        if body.threads[body.faultingThread].frames.count > 128 { lines.append("Stack shortened.") }
        if let backtrace = body.lastExceptionBacktrace { lines += body.section("Last exception", backtrace) }
        for (index, thread) in body.threads.enumerated() where index != body.faultingThread && lines.count < 512 {
            lines += body.section("Thread \(index)", thread.frames)
        }
        text = lines.joined(separator: "\n")

        // Measure the escaped URL including the closing fence, never slice a frame.
        let fence = String(repeating: "\u{60}", count: 3)
        for count in (1...min(24, top.count)).reversed() {
            var compact = summary + top.prefix(count)
            if lines.count > compact.count { compact.append("Report shortened.") }
            let body = fence + "text\n" + compact.joined(separator: "\n") + "\n" + fence
            if let url = Self.issue(body), url.absoluteString.utf8.count <= Self.issueLimit {
                issueBody = body
                issueURL = url
                return
            }
        }
        throw Failure.invalid
    }

    /// A regular GitHub tab may redirect through sign-in with the draft URL
    /// nested inside return_to. Keep both forms out of saved tabs and visits.
    public static func containsDraft(_ url: URL) -> Bool {
        guard url.host == "github.com", let query = url.query, query.contains("Oriv") else { return false }
        var decoded = query
        for _ in 0..<3 {
            decoded = (decoded.removingPercentEncoding ?? decoded).replacingOccurrences(of: "+", with: " ")
            if decoded.contains("title=" + title) && decoded.contains("Oriv for Mac") { return true }
        }
        return false
    }

    private static func issue(_ body: String) -> URL? {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let title = title.addingPercentEncoding(withAllowedCharacters: safe),
              let body = body.addingPercentEncoding(withAllowedCharacters: safe) else { return nil }
        return URL(string: "https://github.com/orivdev/browser/issues/new?title=\(title)&body=\(body)")
    }

    // Bound decoder work even for discarded properties. Reject NULs to prevent
    // UTF-16/32 input from bypassing the byte scan.
    private static func bounded(_ data: Data) -> Bool {
        var quoted = false, escaped = false, depth = 0, tokens = 0
        for byte in data {
            if byte == 0 { return false }
            if escaped { escaped = false; continue }
            if quoted && byte == 92 { escaped = true; continue }
            if byte == 34 { quoted.toggle(); continue }
            if quoted { continue }
            switch byte {
            case 91, 123: depth += 1; tokens += 1
            case 93, 125: depth -= 1
            case 44, 58: tokens += 1
            default: continue
            }
            if depth < 0 || depth > 32 || tokens > 250_000 { return false }
        }
        return !quoted && depth == 0
    }
}

private struct Header: Decodable {
    let bug_type: String
    let bundleID, app_version, build_version: String?
}

private struct Body: Decodable {
    struct BundleInfo: Decodable { let CFBundleIdentifier: String? }
    struct OS: Decodable { let train: String? }
    struct Exception: Decodable {
        struct Codes: Decodable {
            let first: UInt8?
            init(from decoder: Decoder) throws {
                var values = try decoder.unkeyedContainer()
                first = try? values.decode(UInt8.self)
            }
        }
        let type, signal, name: String?
        let rawCodes: Codes?
    }
    struct Termination: Decodable { let namespace, indicator: String?; let code: UInt32? }
    struct Thread: Decodable { let frames: [Frame] }
    struct Frame: Decodable { let imageIndex: Int; let imageOffset, symbolLocation: UInt64?; let symbol: String? }
    struct Image: Decodable { let name, path, uuid, arch: String?; let size: UInt64? }
    let bug_type, modelCode, cpuType: String?
    let bundleInfo: BundleInfo?
    let osVersion: OS?
    let translated: Bool?
    let exception: Exception?
    let termination: Termination?
    let faultingThread: Int
    let threads: [Thread]
    let usedImages: [Image]
    let lastExceptionBacktrace: [Frame]?

    func summary(_ header: Header) -> [String] {
        var lines = ["Oriv for Mac"]
        if let version = checked(header.app_version, #"[0-9]{1,4}(?:\.[0-9]{1,4}){1,3}"#) { lines[0] += " \(version)" }
        if let build = checked(header.build_version, #"[0-9]{1,10}"#) { lines[0] += " (\(build))" }
        if let os = checked(osVersion?.train, #"macOS [0-9]{1,3}(?:\.[0-9]{1,3}){0,2}"#) { lines.append(os) }
        if let model = checked(modelCode, #"(?:Mac|MacBook|MacBookPro|MacBookAir|Macmini|MacPro|iMac|iMacPro)[0-9]{1,3},[0-9]{1,3}"#) {
            lines.append("Model \(model)")
        }
        if let cpuType, ["ARM-64", "ARM-64E", "X86-64", "x86_64", "arm64", "arm64e"].contains(cpuType) {
            lines.append("CPU \(cpuType)" + (translated == true ? " (translated)" : ""))
        }
        if let type = exception?.type, ["EXC_BAD_ACCESS", "EXC_BAD_INSTRUCTION", "EXC_ARITHMETIC",
            "EXC_BREAKPOINT", "EXC_CRASH", "EXC_GUARD", "EXC_RESOURCE", "EXC_SOFTWARE"].contains(type) {
            var line = type
            // Only small Mach status codes. The second word is often a memory address.
            if let first = exception?.rawCodes?.first { line += " code \(first)" }
            lines.append(line)
        }
        if let name = exception?.name, ["NSInvalidArgumentException", "NSRangeException", "NSGenericException",
            "NSInternalInconsistencyException", "NSUnknownKeyException", "NSMallocException"].contains(name) {
            lines.append(name)
        }
        if let signal = exception?.signal, ["SIGABRT", "SIGSEGV", "SIGBUS", "SIGILL", "SIGTRAP", "SIGKILL",
            "SIGFPE", "SIGQUIT", "SIGTERM", "SIGSYS"].contains(signal) { lines.append(signal) }
        if let ns = termination?.namespace, ["SIGNAL", "DYLD", "CODESIGNING", "TCC", "LIBSYSTEM",
            "RUNNINGBOARD", "FRONTBOARD", "WATCHDOG", "GUARD", "RESOURCE"].contains(ns), let code = termination?.code {
            var line = "Termination \(ns) \(code)"
            if let label = termination?.indicator, ["Trace/BPT trap: 5", "Abort trap: 6", "Segmentation fault: 11",
                "Illegal instruction: 4", "Bus error: 10", "Killed: 9"].contains(label) { line += " (\(label))" }
            lines.append(line)
        }
        return lines
    }

    func section(_ title: String, _ input: [Frame]) -> [String] {
        let stack = frames(input)
        return stack.isEmpty ? [] : ["", title] + stack
    }

    func frames(_ input: [Frame]) -> [String] {
        var output = [String]()
        for (index, frame) in input.prefix(128).enumerated() {
            guard usedImages.indices.contains(frame.imageIndex) else { continue }
            let image = usedImages[frame.imageIndex]
            guard let name = image.name, name.utf8.count <= 64, let path = image.path, path.utf8.count <= 1024,
                  path.hasSuffix("/" + name), !path.contains("/../"),
                  let id = image.uuid, id.utf8.count == 36, let uuid = UUID(uuidString: id),
                  let arch = image.arch, ["arm64", "arm64e", "x86_64", "x86_64h"].contains(arch),
                  let offset = frame.imageOffset, let size = image.size, offset < size, size <= 1 << 32 else { continue }
            let system = (path.hasPrefix("/System/Library/") || path.hasPrefix("/usr/lib/")) && Self.systemImages.contains(name)
            let own = Self.appImages.contains(name) && path.hasSuffix(".app/Contents/MacOS/" + name)
            guard system || own else { continue }
            var line = "#\(index) \(name) \(arch) \(uuid.uuidString) +0x\(String(offset, radix: 16))"
            if let symbol = safeSymbol(frame.symbol) {
                line += " \(symbol)"
                if let delta = frame.symbolLocation, delta <= offset { line += " +\(delta)" }
            }
            output.append(line)
        }
        return output
    }

    static let appImages: Set<String> = ["Oriv", "Oriv-Dev", "Oriv-Continuity-Dev", "Oriv.debug.dylib",
                                         "Oriv-Dev.debug.dylib", "Oriv-Continuity-Dev.debug.dylib"]
    static let systemImages: Set<String> = [
        "AppKit", "Foundation", "CoreFoundation", "CoreGraphics", "CoreText", "CoreImage", "CoreData",
        "CoreServices", "WebKit", "JavaScriptCore", "WebCore", "SwiftUI", "SwiftUICore", "AttributeGraph",
        "Combine", "QuartzCore", "PDFKit", "Security", "CFNetwork", "Metal", "Network", "dyld",
        "libobjc.A.dylib", "libc++.1.dylib", "libc++abi.dylib", "libdispatch.dylib", "libdyld.dylib",
        "libswiftCore.dylib", "libswift_Concurrency.dylib", "libswiftObservation.dylib", "libswiftDispatch.dylib",
        "libsystem_c.dylib", "libsystem_kernel.dylib", "libsystem_pthread.dylib", "libsystem_malloc.dylib",
        "libsystem_platform.dylib", "libsystem_trace.dylib", "libxpc.dylib"
    ]
}

private func checked(_ value: String?, _ pattern: String) -> String? {
    guard let value, value.utf8.count <= 144,
          value.range(of: #"\A(?:"# + pattern + #")\z"#, options: .regularExpression) != nil else { return nil }
    return value
}

private func safeSymbol(_ value: String?) -> String? {
    guard var value, value.utf8.count <= 144 else { return nil }
    if value.hasPrefix("@objc ") { value.removeFirst(6) }
    // C identifiers, Objective-C selectors, and simple Swift methods with argument labels.
    return checked(value, #"[A-Za-z_$][A-Za-z0-9_$]*(?:\.cold\.[0-9]+)?|[-+]\[[A-Za-z_][A-Za-z0-9_]* [A-Za-z_][A-Za-z0-9_:]*\]|(?:[A-Za-z_][A-Za-z0-9_]*\.){0,5}[A-Za-z_][A-Za-z0-9_]*\([A-Za-z0-9_:]*\)"#)
}
#endif
