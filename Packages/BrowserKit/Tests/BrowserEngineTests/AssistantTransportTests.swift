import Foundation
import Synchronization
import XCTest
@testable import BrowserEngine

private final class AssistantStub: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = ""
        var error: URLError.Code?
        var hang = false
    }
    struct State: Sendable {
        var replies: [Reply]
        var requests: [URLRequest] = []
        var stopped: XCTestExpectation?
    }
    static let state = Mutex(State(replies: []))
    static var requests: [URLRequest] { state.withLock { $0.requests } }
    private var stopped: XCTestExpectation?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var captured = request
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4096), body = Data()
            while true {
                let size = stream.read(&bytes, maxLength: bytes.count)
                if size <= 0 { break }
                body.append(contentsOf: bytes.prefix(size))
            }
            captured.httpBody = body
        }
        let reply = Self.state.withLock { state in
            state.requests.append(captured)
            stopped = state.stopped
            return state.replies.isEmpty ? Reply(status: 418) : state.replies.removeFirst()
        }
        if let error = reply.error { client?.urlProtocol(self, didFailWithError: URLError(error)); return }
        let headers = ["Content-Type": reply.status == 200 ? "text/event-stream" : "application/json"].merging(reply.headers) { $1 }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for byte in reply.body.utf8 { client?.urlProtocol(self, didLoad: Data([byte])) }
        if !reply.hang { client?.urlProtocolDidFinishLoading(self) }
    }
    override func stopLoading() { stopped?.fulfill() }
}

final class AssistantTransportTests: XCTestCase, @unchecked Sendable {
    private let engine = AssistantEngine(credential: { _ in try AssistantCredential(key: "sample") }, protocolClass: AssistantStub.self)
    private let question = AssistantMessage(role: .person, text: "When?", pages: [
        .init(title: "Sailing", url: URL(string: "https://example.com"), text: "The ferry sails at noon.", isPartial: false)
    ])
    private let text = #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"Noon ⛵️"}}"#
    private let openText = #"{"type":"response.output_text.delta","delta":"Noon ⛵️"}"#
    private let openEnd = #"{"type":"response.completed","response":{"status":"completed"}}"#
    private let stop = #"{"type":"message_stop"}"#
    private func reason(_ value: String) -> String { #"{"type":"message_delta","delta":{"stop_reason":"\#(value)"}}"# }
    private func sse(_ events: String...) -> String { events.map { "data: \($0)\r\n\r\n" }.joined() }

    private func run(_ replies: [AssistantStub.Reply], service: AssistantService = .anthropic, model: AssistantModel? = nil,
                     conversation: [AssistantMessage]? = nil, problem: AssistantProblem? = nil,
                     file: StaticString = #filePath, line: UInt = #line) async -> [AssistantEvent] {
        AssistantStub.state.withLock { $0 = .init(replies: replies) }
        var events: [AssistantEvent] = []
        do {
            for try await event in engine.answer(conversation ?? [question], model: model ?? AssistantEngine.defaultModel(for: service)) {
                events.append(event)
            }
            XCTAssertNil(problem, file: file, line: line)
        } catch {
            XCTAssertNotNil(problem, file: file, line: line)
            XCTAssertEqual(error as? AssistantProblem, problem, file: file, line: line)
        }
        return events
    }

    func testIndividualEventsCannotBuildAnUnboundedAnswer() throws {
        let chunk = String(repeating: "a", count: 512 * 1024)
        for service in [AssistantService.openAI, .anthropic] {
            var stream = AssistantStream(service: service, retryAfter: nil)
            let event = service == .openAI
                ? #"{"type":"response.output_text.delta","delta":"\#(chunk)"}"#
                : #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"\#(chunk)"}}"#
            let bytes = Data(event.utf8)
            for _ in 0..<16 { XCTAssertEqual(try stream.read(bytes), .emit(.text(chunk))) }
            XCTAssertEqual(try stream.read(bytes), .cutShort)
        }
    }

    func testRequestsAndCachedPrefixAcrossTurns() async throws {
        let config = AssistantTransport.configuration(nil)
        XCTAssertNil(config.urlCache)
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertNil(config.urlCredentialStorage)
        XCTAssertFalse(config.httpShouldSetCookies)
        for model in AssistantEngine.models where model.service != .onDevice {
            let claude = model.service == .anthropic
            let reply = AssistantStub.Reply(body: claude ? sse(text, reason("end_turn"), stop) : sse(openText, openEnd))
            var prefix: Data?
            for conversation in [[question], [question, .init(role: .assistant, text: "Noon"), .init(role: .person, text: "Sure?")]] {
                let events = await run([reply], model: model, conversation: conversation)
                XCTAssertEqual(events, [.text("Noon ⛵️")])
                let request = try XCTUnwrap(AssistantStub.requests.first)
                XCTAssertEqual(request.url?.absoluteString, claude ? "https://api.anthropic.com/v1/messages" : "https://api.openai.com/v1/responses")
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Oriv")
                XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
                XCTAssertNil(request.value(forHTTPHeaderField: "Referer"))
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                XCTAssertTrue(request.value(forHTTPHeaderField: "x-api-key") == (claude ? "sample" : nil))
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization") == (claude ? nil : "Bearer sample"))
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
                XCTAssertEqual(body["model"] as? String, model.id)
                XCTAssertEqual(body["stream"] as? Bool, true)
                XCTAssertEqual(body[claude ? "system" : "instructions"] as? String, AssistantPrompt.instructions)
                XCTAssertNil(body["tools"])
                let messages = try XCTUnwrap(body[claude ? "messages" : "input"] as? [[String: Any]])
                XCTAssertEqual(messages.count, conversation.count)
                XCTAssertEqual(messages.last?["role"] as? String, "user")
                if messages.count > 1 { XCTAssertEqual(messages[1]["role"] as? String, "assistant") }
                let first = try JSONSerialization.data(withJSONObject: messages[0], options: .sortedKeys)
                if let prefix { XCTAssertEqual(first, prefix) }
                prefix = first
                if claude {
                    let fallback = model.id != "claude-haiku-5-5"
                    XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2026-10-21")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-beta"), fallback ? "server-side-fallback-2026-07-01" : nil)
                    XCTAssertEqual(body["fallbacks"] as? String, fallback ? "default" : nil)
                    XCTAssertEqual(body["max_tokens"] as? Int, 64_000)
                    XCTAssertEqual(body["output_config"] as? [String: String], ["effort": "low"])
                    for key in ["thinking", "budget_tokens", "temperature", "top_p", "top_k"] { XCTAssertNil(body[key]) }
                    let blocks = try XCTUnwrap(messages[0]["content"] as? [[String: Any]])
                    XCTAssertEqual(blocks.first?["cache_control"] as? [String: String], ["type": "ephemeral"])
                    XCTAssertTrue((blocks.first?["text"] as? String)?.contains("The ferry") == true)
                    XCTAssertEqual(blocks.last?["text"] as? String, "When?")
                } else {
                    XCTAssertEqual(body["store"] as? Bool, false)
                    XCTAssertEqual(body["truncation"] as? String, "disabled")
                    let content = try XCTUnwrap(messages.first?["content"] as? String)
                    XCTAssertTrue(content.contains("The ferry"))
                    XCTAssertTrue(content.hasSuffix("When?"))
                }
            }
        }
    }

    func testStopsThinkingAndInterruptedStreams() async {
        for value in ["end_turn", "stop_sequence", "max_tokens", "model_context_window_exceeded", "future", "tool_use", "pause_turn"] {
            let stream = sse(#"{"type":"ping"}"#, #"{"type":"content_block_start","content_block":{"type":"thinking"}}"#,
                             #"{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"hidden"}}"#,
                             #"{"type":"content_block_stop"}"#, #"{"type":"future","extra":true}"#, text, reason(value), stop)
            let events = await run([.init(body: stream)])
            let complete = ["end_turn", "stop_sequence"].contains(value)
            XCTAssertEqual(events, [.thinking, .text("Noon ⛵️")] + (complete ? [] : [.cutShort]))
        }
        _ = await run([.init(body: sse(reason("refusal"), stop))], problem: .declined)
        for stream in [sse(text), sse(text, reason("end_turn")), sse(stop), "data: {bad}\n\n", ""] {
            _ = await run([.init(body: stream)], problem: .failed(status: nil))
        }
        let overload = #"{"type":"error","error":{"type":"overloaded_error","message":"private"}}"#
        let events = await run([.init(body: sse(text, overload))], problem: .busy(retryAfter: nil))
        XCTAssertEqual(events, [.text("Noon ⛵️")])
        XCTAssertEqual(AssistantStub.requests.count, 1)
    }

    func testResponsesErrorsAndIncomplete() async {
        let partial = #"{"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"}}}"#
        let events = await run([.init(body: sse(openText, partial))], service: .openAI)
        XCTAssertEqual(events, [.text("Noon ⛵️"), .cutShort])
        for event in [#"{"type":"response.refusal.delta","delta":"private"}"#, #"{"type":"response.refusal.done"}"#,
                      #"{"type":"response.incomplete","response":{"incomplete_details":{"reason":"content_filter"}}}"#,
                      #"{"type":"response.completed","response":{"output":[{"content":[{"type":"refusal"}]}]}}"#] {
            _ = await run([.init(body: sse(event))], service: .openAI, problem: .declined)
        }
        _ = await run([.init(body: sse(openText))], service: .openAI, problem: .failed(status: nil))
        _ = await run([.init(body: sse(#"{"type":"error","code":"invalid_api_key"}"#))], service: .openAI, problem: .keyRefused)
        let failed = #"{"type":"response.failed","response":{"error":{"code":"context_length_exceeded"}}}"#
        _ = await run([.init(body: sse(openText, failed))], service: .openAI, problem: .tooMuchText)
    }

    func testStatusesRetryAndRedirectRefusal() async throws {
        let codes: [(Int, AssistantProblem)] = [(400, .failed(status: 400)), (401, .keyRefused), (402, .noCredit),
            (403, .keyRefused), (404, .modelMissing), (413, .tooMuchText), (418, .failed(status: 418))]
        for (status, problem) in codes { _ = await run([.init(status: status)], problem: problem) }
        for status in [408, 429, 500, 502, 503, 504, 529] {
            _ = await run([.init(status: status, headers: ["Retry-After": "12"])], problem: .busy(retryAfter: 12))
            XCTAssertEqual(AssistantStub.requests.count, 1)
        }
        let billing = #"{"error":{"type":"rate_limit_error","details":{"error_code":"enforced_spend_limit_reached"}}}"#
        _ = await run([.init(status: 429, body: billing)], problem: .noCredit)
        _ = await run([.init(error: .notConnectedToInternet)], problem: .offline)
        _ = await run([.init(status: 500, headers: ["x-should-retry": "false"])], problem: .busy(retryAfter: nil))
        let busy = AssistantStub.Reply(status: 429, headers: ["Retry-After": "0"])
        _ = await run([busy, busy, busy], problem: .busy(retryAfter: 0))
        XCTAssertEqual(AssistantStub.requests.count, 2)
        let events = await run([busy, .init(body: sse(text, reason("end_turn"), stop))])
        XCTAssertEqual(events, [.text("Noon ⛵️")])
        XCTAssertEqual(AssistantStub.requests.count, 2)
        _ = await run([.init(status: 307, headers: ["Location": "https://example.com"])], problem: .failed(status: 307))
        XCTAssertEqual(AssistantStub.requests.count, 1)
        let request = try XCTUnwrap(AssistantStub.requests.first)
        let session = URLSession(configuration: AssistantTransport.configuration(AssistantStub.self))
        defer { session.invalidateAndCancel() }
        let redirect = HTTPURLResponse(url: request.url!, statusCode: 307, httpVersion: nil, headerFields: nil)!
        let next = await AssistantTransport().urlSession(session, task: session.dataTask(with: request), willPerformHTTPRedirection: redirect,
                                                         newRequest: URLRequest(url: URL(string: "https://example.com")!))
        XCTAssertNil(next)
    }

    func testCancellationStopsAHangingRequest() async {
        let received = expectation(description: "first word"), stopped = expectation(description: "cancelled request")
        let reply = AssistantStub.Reply(body: sse(text), hang: true)
        AssistantStub.state.withLock { $0 = .init(replies: [reply], stopped: stopped) }
        let task = Task {
            for try await _ in engine.answer([question], model: AssistantEngine.defaultModel(for: .anthropic)) { received.fulfill() }
        }
        await fulfillment(of: [received], timeout: 2)
        task.cancel()
        await fulfillment(of: [stopped], timeout: 2)
        _ = await task.result
    }

    func testCoalescingAndNoRequestForOversizeOrPrefill() async {
        let events = await run([.init(body: String(repeating: sse(text), count: 30) + sse(reason("end_turn"), stop))])
        XCTAssertLessThan(events.count, 30)
        XCTAssertEqual(events.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(),
                       String(repeating: "Noon ⛵️", count: 30))
        for service in [AssistantService.openAI, .anthropic] {
            _ = await run([], service: service, conversation: [.init(role: .person, text: String(repeating: "a", count: 1_100_000))],
                          problem: .tooMuchText)
            XCTAssertTrue(AssistantStub.requests.isEmpty)
        }
        _ = await run([], conversation: [question, .init(role: .assistant, text: "Already")], problem: .failed(status: nil))
        XCTAssertTrue(AssistantStub.requests.isEmpty)
    }
}
