#if os(macOS)
import Foundation
import Testing
@testable import BrowserCore

struct CrashReportTests {
    typealias Record = [String: Any]
    let id = "local.example.browser"
    let uuid = "01234567-89AB-4CDE-8FAB-FEDCBA987654"
    let secret = "PrivateMarker"
    var app: Record {
        ["name": "Oriv", "path": "/PrivateMarker/Oriv.app/Contents/MacOS/Oriv", "uuid": uuid,
         "arch": "arm64", "size": 65536, "base": 3456789012, "CFBundleIdentifier": secret]
    }
    var system: Record {
        ["name": "AppKit", "path": "/System/Library/Frameworks/AppKit.framework/AppKit",
         "uuid": uuid, "arch": "arm64e", "size": 32768]
    }
    var frame: Record { ["imageIndex": 0, "imageOffset": 128, "symbol": "@objc Print.didRun(_:)", "symbolLocation": 4] }
    var systemFrame: Record { ["imageIndex": 1, "imageOffset": 256, "symbol": "-[NSView display]"] }

    func fixture(header: Record = [:], body: Record = [:]) throws -> Data {
        var h: Record = ["bundleID": id, "bug_type": "309", "app_version": "1.7.1", "build_version": "110",
                         "incident_id": secret, "timestamp": secret, "name": secret, "app_name": secret]
        var b: Record = ["bundleInfo": ["CFBundleIdentifier": id], "bug_type": "309", "cpuType": "ARM-64",
            "translated": false, "modelCode": "Mac15,3", "osVersion": ["train": "macOS 26.7.4", "build": secret],
            "exception": ["type": "EXC_BREAKPOINT", "signal": "SIGTRAP", "rawCodes": [1, 3456789012],
                          "codes": secret, "message": secret, "reason": secret, "arguments": secret] as Record,
            "termination": ["code": 5, "namespace": "SIGNAL", "indicator": "Trace/BPT trap: 5", "byProc": secret] as Record,
            "usedImages": [app, system], "faultingThread": 1,
            "threads": [["frames": [systemFrame]], ["frames": [frame], "queue": secret, "name": secret, "threadState": secret]] as [Record],
            "lastExceptionBacktrace": [systemFrame]]
        for key in ["crashReporterKey", "incident", "procPath", "parentProc", "coalitionName", "userID", "pid",
                    "teamID", "bootSessionUUID", "sleepWakeUUID", "asi", "storeInfo", "trialInfo", "instructionByteStream",
                    "vmRegionInfo", "vmSummary", "exceptionReason", "terminationReason", "applicationSpecificInformation",
                    "deviceIdentifier", "hostname", "region", "locale", "tabs", "profile", "history", "extensions"] {
            b[key] = secret + " https://private.example/contact @someone"
        }
        h.merge(header) { _, v in v }
        b.merge(body) { _, v in v }
        return try JSONSerialization.data(withJSONObject: h) + Data([10]) + JSONSerialization.data(withJSONObject: b, options: .prettyPrinted)
    }

    @Test func onlyAllowedFieldsAndFaultingThreadFirst() throws {
        let report = try CrashReport(data: fixture(), bundleID: id)
        #expect(report.text == """
        Oriv for Mac 1.7.1 (110)
        macOS 26.7.4
        Model Mac15,3
        CPU ARM-64
        EXC_BREAKPOINT code 1
        SIGTRAP
        Termination SIGNAL 5 (Trace/BPT trap: 5)

        Crashed thread
        #0 Oriv arm64 \(uuid) +0x80 Print.didRun(_:) +4

        Last exception
        #0 AppKit arm64e \(uuid) +0x100 -[NSView display]

        Thread 0
        #0 AppKit arm64e \(uuid) +0x100 -[NSView display]
        """)
        #expect(!report.issueBody.contains(secret))
        #expect(!report.issueBody.contains("AppKit"))
    }

    @Test func exactIssuePreviewAndFrameBoundary() throws {
        var long = systemFrame
        long["symbol"] = "SomeType." + String(repeating: "x", count: 122) + "()"
        let report = try CrashReport(data: fixture(body: ["threads": [["frames": []], ["frames": Array(repeating: long, count: 4000)]]]), bundleID: id)
        let url = report.issueURL
        #expect(url.absoluteString.utf8.count <= CrashReport.issueLimit)
        #expect(url.scheme == "https" && url.host == "github.com" && url.path == "/orivdev/browser/issues/new")
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems == [
            URLQueryItem(name: "title", value: CrashReport.title), URLQueryItem(name: "body", value: report.issueBody)])
        let lines = report.issueBody.components(separatedBy: "\n")
        #expect(lines.first == "\u{60}\u{60}\u{60}text" && lines.last == "\u{60}\u{60}\u{60}")
        #expect(lines.dropLast().last == "Report shortened.")
        #expect(lines.dropLast(2).last?.hasSuffix("()") == true)
        #expect(report.text.contains("#127 AppKit") && !report.text.contains("#128 AppKit"))
    }

    @Test func shortIssueDoesNotClaimTruncation() throws {
        let report = try CrashReport(data: fixture(body: ["faultingThread": 0, "threads": [["frames": [frame]]],
                                                         "lastExceptionBacktrace": []]), bundleID: id)
        #expect(report.issueBody.contains(report.text) && !report.issueBody.contains("shortened"))
    }

    @Test func rejectsOtherApplicationsAndNonCrashes() throws {
        for data in try [fixture(header: ["bundleID": "unrelated"]), fixture(body: ["bundleInfo": ["CFBundleIdentifier": "other"]])] {
            #expect(throws: CrashReport.Failure.wrongApp) { try CrashReport(data: data, bundleID: id) }
        }
        for data in try [fixture(header: ["bug_type": "142"]), fixture(body: ["bug_type": "288"])] {
            #expect(throws: CrashReport.Failure.notCrash) { try CrashReport(data: data, bundleID: id) }
        }
    }

    @Test func rejectsInvalidInputAndResourceExhaustion() throws {
        let valid = try fixture()
        let deep = String(repeating: "[", count: 40) + String(repeating: "]", count: 40)
        for data in [Data(), Data([0, 10, 255]), Data("null\n{}".utf8), valid.dropLast(), valid + Data(deep.utf8),
                     Data(String(repeating: ",", count: 260_000).utf8) + valid,
                     try fixture(body: ["faultingThread": -1]), try fixture(body: ["faultingThread": 3]),
                     try fixture(body: ["faultingThread": true]), try fixture(body: ["usedImages": []]),
                     try fixture(body: ["threads": Array(repeating: ["frames": [frame]], count: 257)]),
                     try fixture(body: ["lastExceptionBacktrace": Array(repeating: frame, count: 4097)])] {
            #expect(throws: CrashReport.Failure.invalid) { try CrashReport(data: data, bundleID: id) }
        }
        #expect(throws: CrashReport.Failure.tooLarge) {
            try CrashReport(data: Data(count: CrashReport.fileLimit + 1), bundleID: id)
        }
    }

    @Test func dropsHostileTextAndAddresses() throws {
        for value in ["@someone", "\n\u{60}\u{60}\u{60}<b>", "example.org", "/private/secret", "a\u{202e}b", "a\n",
                      "link](https://private.example)", "abc\u{0}def", String(repeating: "A", count: 1000)] {
            var bad = frame
            bad["symbol"] = value
            let body: Record = ["modelCode": value, "osVersion": ["train": value], "cpuType": value,
                "termination": ["namespace": "SIGNAL", "code": 5, "indicator": value] as Record,
                "exception": ["type": "EXC_BAD_ACCESS", "signal": value, "rawCodes": [3456789012, 3456789013]] as Record,
                "threads": [["frames": []], ["frames": [bad]]]]
            let report = try CrashReport(data: fixture(header: ["app_version": value, "build_version": value], body: body), bundleID: id)
            #expect(!report.text.contains(value) && !report.issueBody.contains(value))
            #expect(!report.text.contains("3456789") && !report.text.contains("@"))
        }
    }

    @Test func dropsBadImagesAndOutOfRangeOffsets() throws {
        for change: Record in [["name": "PrivateMarker"], ["path": "/PrivateMarker/Oriv"],
            ["name": "AppKit", "path": "/Plugins/AppKit"], ["uuid": "xxx"], ["size": 128], ["arch": secret]] {
            let bad = app.merging(change) { _, v in v }
            let data = try fixture(body: ["usedImages": [bad, system], "threads": [["frames": []],
                ["frames": [frame, ["imageIndex": -1], ["imageIndex": 4], systemFrame]]]])
            let report = try CrashReport(data: data, bundleID: id)
            #expect(!report.text.contains("Print") && !report.text.contains(secret))
            #expect(report.text.contains("#3 AppKit"))
        }
    }
}
#endif
