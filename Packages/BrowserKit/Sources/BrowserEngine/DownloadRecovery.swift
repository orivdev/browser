import Foundation

/// When a failed download may be resumed or fetched again, shared by the Mac and iPhone apps.
public enum DownloadRecovery {
    /// Consecutive automatic resumes that made no progress before giving up.
    public static let maxAutomaticAttempts = 5

    /// The wait before automatic attempt `attempt` (1-based): 1, 2, 4, 8, 16 seconds, at most 30.
    public static func delay(forAttempt attempt: Int) -> Duration {
        .seconds(min(30, 1 << min(max(attempt - 1, 0), 5)))
    }

    /// Failures a working connection would fix, worth resuming without asking.
    public static func isTransientNetworkFailure(_ error: Error) -> Bool {
        let error = error as NSError
        guard error.domain == NSURLErrorDomain else { return false }
        return [NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut,
                NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
                NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff].contains(error.code)
    }

    /// Only a plain web GET can be fetched again without the page that started it: a POST
    /// would resubmit a form, and blob: or data: URLs belong to the original page.
    public static func retryableRequest(_ request: URLRequest) -> URLRequest? {
        guard let url = request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              (request.httpMethod ?? "GET").uppercased() == "GET",
              request.httpBody == nil, request.httpBodyStream == nil else { return nil }
        return request
    }
}
