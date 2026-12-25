import Foundation

/// Frame bytes before decoding UTF-8. Bound both a single line and an event made of many lines.
struct AssistantSSE {
    private var line = Data()
    private var data = Data()
    private var afterCR = false
    let limit: Int

    init(limit: Int = 2 * 1024 * 1024) { self.limit = limit }

    mutating func push(_ byte: UInt8) throws -> Data? {
        if afterCR && byte == 10 { afterCR = false; return nil }
        afterCR = byte == 13
        if !afterCR && byte != 10 {
            guard line.count < limit else { throw AssistantProblem.failed(status: nil) }
            line.append(byte)
            return nil
        }
        defer { line.removeAll(keepingCapacity: true) }
        if line.isEmpty {
            guard !data.isEmpty else { return nil }
            defer { data = Data() }
            data.removeLast()
            return data
        }
        if line.starts(with: "data:".utf8) || line == Data("data".utf8) {
            var value = line.dropFirst(5)
            if value.first == 32 { value = value.dropFirst() }
            guard data.count + value.count <= limit else { throw AssistantProblem.failed(status: nil) }
            data.append(value)
            data.append(10)
        }
        return nil
    }
}

struct AssistantStream {
    let service: AssistantService
    let retryAfter: TimeInterval?
    var plan = false
    private var stop: String?
    private var thinking = false

    init(service: AssistantService, retryAfter: TimeInterval?) {
        self.service = service
        self.retryAfter = retryAfter
    }

    enum Step: Equatable { case skip, emit(AssistantEvent), end, cutShort }

    mutating func read(_ data: Data) throws -> Step {
        guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = event["type"] as? String else { throw AssistantProblem.failed(status: nil) }
        if type == "error" { throw Self.problem(event, retryAfter: retryAfter, plan: plan) }
        if service == .anthropic {
            let delta = event["delta"] as? [String: Any]
            switch type {
            case "content_block_start":
                let block = event["content_block"] as? [String: Any]
                let kind = block?["type"] as? String
                thinking = kind == "thinking" || kind == "redacted_thinking"
                if thinking { return .emit(.thinking) }
                if kind == "text", let value = block?["text"] as? String, !value.isEmpty { return .emit(.text(value)) }
            case "content_block_stop": thinking = false
            case "content_block_delta":
                switch delta?["type"] as? String {
                case "thinking_delta": return .emit(.thinking)
                case "text_delta" where !thinking:
                    guard let text = delta?["text"] as? String else { throw AssistantProblem.failed(status: nil) }
                    return .emit(.text(text))
                default: break
                }
            case "message_delta":
                if let reason = delta?["stop_reason"] as? String {
                    if reason == "refusal" { throw AssistantProblem.declined }
                    stop = reason
                }
            case "message_stop":
                switch stop {
                case nil: throw AssistantProblem.failed(status: nil)
                case "max_tokens", "model_context_window_exceeded": return .cutShort
                case "end_turn", "stop_sequence": return .end
                default: return .cutShort
                }
            default: break
            }
        } else {
            let response = event["response"] as? [String: Any]
            switch type {
            case "response.output_text.delta":
                guard let text = event["delta"] as? String else { throw AssistantProblem.failed(status: nil) }
                return .emit(.text(text))
            case "response.output_item.added":
                if let item = event["item"] as? [String: Any], item["type"] as? String == "reasoning" { return .emit(.thinking) }
            case "response.refusal.delta", "response.refusal.done": throw AssistantProblem.declined
            case "response.failed": throw Self.problem(response, retryAfter: retryAfter, plan: plan)
            case "response.incomplete":
                let details = response?["incomplete_details"] as? [String: Any]
                if details?["reason"] as? String == "content_filter" { throw AssistantProblem.declined }
                return .cutShort
            case "response.completed":
                if let items = response?["output"] as? [[String: Any]], items.contains(where: { item in
                    (item["content"] as? [[String: Any]])?.contains { $0["type"] as? String == "refusal" } == true
                }) { throw AssistantProblem.declined }
                return .end
            default: break
            }
        }
        return .skip
    }

    static func problem(_ body: [String: Any]?, status: Int? = nil, retryAfter: TimeInterval? = nil, plan: Bool = false) -> AssistantProblem {
        let error = body?["error"] as? [String: Any] ?? body
        if plan {
            let code = error?["code"] as? String ?? body?["error"] as? String
            switch code {
            case "subscription_sharing_usage_limit_exceeded": return .planLimit
            case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable":
                return .busy(retryAfter: retryAfter)
            case "subscription_sharing_unsupported_capability", "subscription_sharing_route_not_supported": return .planUnsupported
            case "subscription_sharing_user_not_eligible", "chatpass_v2_scope_not_authorized",
                 "chatpass_v2_invalid_authorization_context": return .planRestricted
            case "subscription_sharing_invalid_user", "invalid_token", "invalid_authentication",
                 "authentication_error", "invalid_api_key": return .planExpired
            case "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated",
                 "refresh_token_reused", "token_revoked", "access_token_revoked": return .planRevoked
            case "invalid_client": return .planRegistration
            case "invalid_grant": return .planRetry
            default: break
            }
            if status == 401 { return .planExpired }
            if status == 403 { return .planRestricted }
            if status == 503 { return .busy(retryAfter: retryAfter) }
        }
        let details = error?["details"] as? [String: Any]
        for case let code as String in [details?["error_code"], error?["code"], error?["type"]] {
            switch code {
            case "invalid_api_key", "authentication_error", "permission_error", "invalid_authentication": return .keyRefused
            case "billing_error", "insufficient_quota", "credit_balance_exhausted", "enforced_spend_limit_reached",
                 "contract_spend_limit_reached", "linked_organization_spend_limit_reached",
                 "organization_spend_limit_exceeded", "project_spend_limit_exceeded", "api_key_spend_limit_exceeded",
                 "organization_usage_limit_exceeded", "billing_hard_limit_reached": return .noCredit
            case "request_too_large", "request_body_too_large_after_decoding", "request_json_values_limit_exceeded",
                 "context_length_exceeded", "prompt_too_long", "input_too_long": return .tooMuchText
            case "not_found_error", "model_not_found": return .modelMissing
            case "content_filter", "content_policy_violation", "refusal": return .declined
            case "rate_limit_error", "rate_limit_exceeded", "overloaded_error", "service_unavailable_error",
                 "server_error", "timeout_error", "api_error": return .busy(retryAfter: retryAfter)
            default: continue
            }
        }
        switch status {
        case 401, 403: return .keyRefused
        case 402: return .noCredit
        case 404: return .modelMissing
        case 413: return .tooMuchText
        case 408, 429, 500, 502, 503, 504, 529: return .busy(retryAfter: retryAfter)
        default: return .failed(status: status)
        }
    }
}
