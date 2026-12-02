import Foundation
import XCTest
@testable import BrowserEngine

final class DownloadRecoveryTests: XCTestCase {
    func testOnlyNetworkFailuresResumeAutomatically() {
        for code in [NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut] {
            XCTAssertTrue(DownloadRecovery.isTransientNetworkFailure(NSError(domain: NSURLErrorDomain, code: code)))
        }
        for code in [NSURLErrorCancelled, NSURLErrorBadServerResponse, NSURLErrorCannotWriteToFile, NSURLErrorServerCertificateUntrusted] {
            XCTAssertFalse(DownloadRecovery.isTransientNetworkFailure(NSError(domain: NSURLErrorDomain, code: code)))
        }
        XCTAssertFalse(DownloadRecovery.isTransientNetworkFailure(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))))
    }
    func testOnlyPlainWebGetDownloadsCanBeRetried() throws {
        let page = try XCTUnwrap(URL(string: "https://example.test/file.zip"))
        XCTAssertNotNil(DownloadRecovery.retryableRequest(URLRequest(url: page)))
        var form = URLRequest(url: page); form.httpMethod = "POST"
        XCTAssertNil(DownloadRecovery.retryableRequest(form))
        var body = URLRequest(url: page); body.httpBody = Data("a=1".utf8)
        XCTAssertNil(DownloadRecovery.retryableRequest(body))
        XCTAssertNil(DownloadRecovery.retryableRequest(URLRequest(url: try XCTUnwrap(URL(string: "blob:https://example.test/1")))))
        XCTAssertNil(DownloadRecovery.retryableRequest(URLRequest(url: try XCTUnwrap(URL(string: "data:text/plain,hi")))))
    }
    func testBackoffDoublesAndIsCapped() {
        XCTAssertEqual((1...7).map(DownloadRecovery.delay(forAttempt:)),
                       [1, 2, 4, 8, 16, 30, 30].map { Duration.seconds($0) })
        XCTAssertEqual(DownloadRecovery.delay(forAttempt: 0), .seconds(1))
    }
}
