import Foundation

final class AssistantTransport: NSObject, URLSessionTaskDelegate {
    static func configuration(_ protocolClass: URLProtocol.Type?) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        if let protocolClass { config.protocolClasses = [protocolClass] }
        return config
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }

    static func retryAfter(_ response: HTTPURLResponse, now: Date = Date()) -> TimeInterval? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After") else { return nil }
        if let seconds = Double(value), seconds.isFinite, seconds >= 0 { return seconds }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value).map { max(0, $0.timeIntervalSince(now)) }
    }
}

extension AssistantTransport {
    #if os(macOS)
    static func planData(_ request: URLRequest, protocolClass: URLProtocol.Type?) async throws -> Data {
        let session = URLSession(configuration: configuration(protocolClass), delegate: AssistantTransport(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, reply) = try await session.bytes(for: request)
            guard let http = reply as? HTTPURLResponse else { throw AssistantProblem.failed(status: nil) }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 2 * 1024 * 1024 else { throw AssistantProblem.failed(status: http.statusCode) }
                data.append(byte)
            }
            guard http.statusCode == 200 else {
                guard !(300..<400).contains(http.statusCode) else { throw AssistantProblem.failed(status: http.statusCode) }
                let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                throw AssistantStream.problem(body, status: http.statusCode, retryAfter: retryAfter(http), plan: true)
            }
            return data
        } catch let problem as AssistantProblem { throw problem }
        catch { throw AssistantProblem.offline }
    }
    #endif

    static func send(_ request: URLRequest, service: AssistantService, output: AssistantOutput,
                     protocolClass: URLProtocol.Type?, plan: Bool = false) async throws {
        let endpoint = service == .anthropic ? "https://api.anthropic.com/v1/messages" : "https://api.openai.com/v1/responses"
        guard request.url?.scheme == "https", request.url?.absoluteString == endpoint else { throw AssistantProblem.failed(status: nil) }
        var retried = false
        while true {
            try Task.checkCancellation()
            let session = URLSession(configuration: AssistantTransport.configuration(protocolClass), delegate: AssistantTransport(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            do {
                try await withTaskCancellationHandler {
                    let (bytes, reply) = try await session.bytes(for: request)
                    guard let http = reply as? HTTPURLResponse else { throw AssistantProblem.failed(status: nil) }
                    let delay = AssistantTransport.retryAfter(http)
                    guard http.statusCode == 200 else {
                        guard !(300..<400).contains(http.statusCode) else { throw AssistantProblem.failed(status: http.statusCode) }
                        var data = Data()
                        for try await byte in bytes {
                            if data.count >= 64 * 1024 { break }
                            data.append(byte)
                        }
                        let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                        let problem = AssistantStream.problem(body, status: http.statusCode, retryAfter: delay, plan: plan)
                        if http.value(forHTTPHeaderField: "x-should-retry") == "false" { throw NoRetry(problem: problem) }
                        throw problem
                    }
                    var sse = AssistantSSE(), events = AssistantStream(service: service, retryAfter: delay)
                    events.plan = plan
                    for try await byte in bytes {
                        guard let data = try sse.push(byte) else { continue }
                        try Task.checkCancellation()
                        switch try events.read(data) {
                        case .skip: continue
                        case .emit(let event): await output.emit(event)
                        case .end: return
                        case .cutShort: await output.emit(.cutShort); return
                        }
                    }
                    throw AssistantProblem.failed(status: nil)
                } onCancel: {
                    session.invalidateAndCancel()
                }
                return
            } catch let failure as NoRetry {
                throw failure.problem
            } catch AssistantProblem.busy(let delay) {
                guard !retried, (delay ?? 0) <= 1, await !output.started else { throw AssistantProblem.busy(retryAfter: delay) }
                retried = true
                session.invalidateAndCancel()
                try await Task.sleep(for: .seconds(delay ?? 0.3))
            } catch let error as URLError {
                switch error.code {
                case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                     .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff: throw AssistantProblem.offline
                default: throw AssistantProblem.failed(status: nil)
                }
            }
        }
    }

    private struct NoRetry: Error { let problem: AssistantProblem }
}
