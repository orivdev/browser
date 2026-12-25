#if os(macOS)
import CryptoKit
import Security
import Synchronization
import XCTest
@testable import BrowserEngine

@MainActor final class AssistantChatGPTTests: XCTestCase {
    private final class Memory: Sendable { let store = Mutex<ChatGPTStore?>(nil) }
    private let memory = Memory()
    private var keychain: ChatGPTKeychain {
        ChatGPTKeychain(read: { [memory] in memory.store.withLock { $0 } },
                        write: { [memory] store in memory.store.withLock { $0 = store } }, lock: { nil })
    }
    private let api = ChatGPTAPI(protocolClass: AssistantStub.self)
    private let models = AssistantStub.Reply(body: """
        {"models":[{"slug":"hidden","display_name":"Hidden","visibility":"hide"},
        {"slug":"gpt-6.2-sol","display_name":"Sol","visibility":"list"},
        {"slug":"another","display_name":"Another","visibility":"list"}]}
        """)
    private let question = [AssistantMessage(role: .person, text: "When?")]
    private let success = AssistantStub.Reply(body: "data: {\"type\":\"response.completed\"}\n\n")

    private func stub(_ replies: [AssistantStub.Reply]) {
        AssistantStub.state.withLock { $0 = .init(replies: replies) }
    }

    private func finish(_ plan: ChatGPTPlan) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while plan.pending, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(plan.pending)
    }

    private func json(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

    private func signed(nonce: String, changes: [String: Any] = [:]) throws -> (String, Data) {
        let attrs = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2048] as CFDictionary
        let key = try XCTUnwrap(SecKeyCreateRandomKey(attrs, nil))
        let publicKey = try XCTUnwrap(SecKeyCopyPublicKey(key))
        let der = try XCTUnwrap(SecKeyCopyExternalRepresentation(publicKey, nil) as Data?)
        // 2048-bit test key, leading sign octet and 65537 exponent.
        guard der.count == 270 else { throw AssistantProblem.planIdentity }
        let jwks = try json(["keys": [["kty":"RSA", "kid":"one", "n":der.subdata(in: 9..<265).chatGPTBase64, "e":"AQAB"]]])
        let header = try json(["kid":"one", "alg":"RS256"]).chatGPTBase64
        let now = Int(Date().timeIntervalSince1970)
        var claims: [String: Any] = ["iss":ChatGPTAPI.issuer, "aud":"issued", "nonce":nonce, "sub":"subject",
                                     "iat":now, "exp":now+60, "email":"reader@example.test"]
        claims.merge(changes) { $1 }
        let message = try header + "." + json(claims).chatGPTBase64
        let signature = try XCTUnwrap(SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(message.utf8) as CFData, nil) as Data?)
        return (message + "." + signature.chatGPTBase64, jwks)
    }

    func testRejectsInvalidIdentityAndSignature() throws {
        for change: [String: Any] in [["iss":"other"], ["sub":""], ["aud":"other"], ["exp":0],
                                      ["nonce":"other"], ["aud":["issued","other"]], ["azp":"other"],
                                      ["nbf":Int.max], ["at_hash":"wrong"],
                                      ["iat":Int(Date().timeIntervalSince1970) + 600, "exp":Int(Date().timeIntervalSince1970) + 4200], [:]] {
            let (jwt, jwks) = try signed(nonce: "expected", changes: change)
            let keys = try JSONDecoder().decode(ChatGPTIdentity.Keys.self, from: jwks)
            let invalid = change.isEmpty ? jwt + "A" : jwt
            XCTAssertThrowsError(try ChatGPTIdentity.verify(invalid, keys: keys, client: "issued", nonce: "expected", access: "sample")) {
                XCTAssertTrue($0 as? AssistantProblem == .planIdentity)
            }
        }
    }

    func testAcceptsAMacClockThatIsALittleSlow() throws {
        let now = Int(Date().timeIntervalSince1970)
        let (jwt, jwks) = try signed(nonce: "expected", changes: ["iat":now + 30, "nbf":now + 30, "exp":now + 3630])
        let keys = try JSONDecoder().decode(ChatGPTIdentity.Keys.self, from: jwks)
        XCTAssertNoThrow(try ChatGPTIdentity.verify(jwt, keys: keys, client: "issued", nonce: "expected", access: "sample"))
    }

    func testAuthorizationAndLoopback() async throws {
        let attempt = ChatGPTAttempt(host: "host", client: nil, consent: false)
        let listener = ChatGPTLoopback(attempt)
        var redirect = ""
        let result = try await listener.wait(timeout: .seconds(3)) { url in
            let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
            XCTAssertTrue(value("client_id") == "dynamic_agent_client" && value("agent_name_hint") == "Oriv")
            XCTAssertTrue(value("code_challenge") == Data(SHA256.hash(data: Data(attempt.verifier.utf8))).chatGPTBase64)
            XCTAssertTrue(value("nonce") == attempt.nonce && value("scope") == ChatGPTAPI.scopes)
            XCTAssertTrue(value("state") == attempt.state && value("prompt") == nil)
            guard let uri = value("redirect_uri"), let local = URL(string: uri), local.host == "127.0.0.1",
                  local.scheme == "http", local.path == "/auth/callback", local.port != nil else { throw AssistantProblem.planRegistration }
            redirect = uri
            Task {
                let session = URLSession(configuration: .ephemeral)
                defer { session.invalidateAndCancel() }
                for target in [uri + "?state=incorrect", uri + "?state=incorrect&state=" + attempt.state,
                               uri.replacingOccurrences(of: "/auth/", with: "/other/") + "?state=" + attempt.state,
                               uri + "?code=example&client_id=issued&state=" + attempt.state] {
                    guard let address = URL(string: target) else { continue }
                    _ = try? await session.data(from: address)
                }
            }
        }
        XCTAssertTrue(result.client == "issued" && result.code == "example" && result.redirect == redirect)
        XCTAssertTrue(Mirror(reflecting: result).children.isEmpty && Mirror(reflecting: attempt).children.isEmpty)
        let next = ChatGPTAttempt(host: "host", client: "issued", consent: true)
        let query = try next.authorize(redirect: redirect).query ?? ""
        XCTAssertTrue(query.contains("prompt=consent") && !query.contains("agent_name_hint") && query.contains("client_id=issued"))
        XCTAssertTrue(attempt.nonce != next.nonce && attempt.state != next.state && attempt.verifier != next.verifier)
    }

    func testLoopbackCancelTimeoutDenialAndChangedRegistration() async throws {
        for expected in [AssistantProblem.planCancelled, .planTimeout, .planDenied, .planRegistration] {
            let attempt = ChatGPTAttempt(host: "host", client: "issued", consent: false)
            let listener = ChatGPTLoopback(attempt)
            do {
                _ = try await listener.wait(timeout: expected == .planTimeout ? .milliseconds(10) : .seconds(2)) { url in
                    if expected == .planCancelled { listener.cancel(); return }
                    if expected == .planTimeout { return }
                    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                    let uri = items?.first { $0.name == "redirect_uri" }?.value ?? ""
                    let suffix = expected == .planDenied ? "&error=access_denied" : "&code=example&client_id=changed"
                    guard let local = URL(string: uri + "?state=" + attempt.state + suffix),
                          local.host == "127.0.0.1" else { throw AssistantProblem.planIdentity }
                    Task { _ = try? await URLSession(configuration: .ephemeral).data(from: local) }
                }
                XCTFail("Unexpected callback")
            } catch { XCTAssertEqual(error as? AssistantProblem, expected) }
        }
    }

    func testConsentCatalogAndPlanRequest() async throws {
        var calls = 0
        let plan = ChatGPTPlan(keychain: keychain, api: api) { [self] attempt in
            calls += 1
            XCTAssertTrue(attempt.host.hasPrefix("urn:uuid:"))
            XCTAssertTrue(calls == 1 ? attempt.client == nil : attempt.client == "issued" && attempt.consent)
            let (jwt, jwks) = try signed(nonce: attempt.nonce)
            let scope = calls == 1 ? "openid profile email" : ChatGPTAPI.scopes
            let response = try json(["access_token":"sample", "refresh_token":"renew", "token_type":"Bearer",
                                     "expires_in":3600, "scope":scope, "id_token":jwt])
            stub([.init(body: String(decoding: response, as: UTF8.self)), .init(body: String(decoding: jwks, as: UTF8.self)), models])
            return ChatGPTCallback(code: "example", client: "issued", redirect: "http://127.0.0.1:1444/auth/callback")
        }
        plan.signIn()
        plan.signIn()
        try await finish(plan)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(plan.problem, .planConsent)
        XCTAssertTrue(plan.models.isEmpty && !plan.welcome && plan.current?.connected == true)
        XCTAssertEqual(AssistantStub.requests.count, 2)
        let account = try XCTUnwrap(plan.active)
        plan.signIn(account: account)
        try await finish(plan)
        XCTAssertTrue(plan.welcome && plan.current?.enabled == true)
        XCTAssertEqual(plan.accounts.count, 1)
        XCTAssertEqual(plan.models.map(\.name), ["Sol · ChatGPT", "Another · ChatGPT"])
        XCTAssertTrue(AssistantStub.requests.map { $0.url?.absoluteString } == [ChatGPTAPI.token, ChatGPTAPI.jwks, ChatGPTAPI.catalog])
        let form = String(decoding: AssistantStub.requests.first?.httpBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(form.contains("client_id=issued") && form.contains("code_verifier=") && !form.contains("client_secret"))
        XCTAssertTrue(form.contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A1444%2Fauth%2Fcallback"))
        let model = try XCTUnwrap(plan.models.first)
        stub([success])
        for try await _ in plan.answer(question, model: model) {}
        let request = try XCTUnwrap(AssistantStub.requests.first)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization") == "Bearer sample")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "gpt-6.2-sol")
        XCTAssertTrue(body["store"] as? Bool == false && body["stream"] as? Bool == true)
        XCTAssertEqual(Set(body.keys), ["model", "input", "instructions", "store", "stream"])
    }

    private func saved(expired: Bool = false) -> ChatGPTPlan {
        let session = ChatGPTSession(access: "sample", nonce: "original", refresh: "renew",
                                     expires: expired ? .distantPast : .distantFuture, scopes: ChatGPTAPI.planScopes)
        let record = ChatGPTRecord(id: UUID(), client: "issued", subject: "subject", label: "Account", session: session)
        memory.store.withLock { $0 = ChatGPTStore(host: "host", records: [record], active: record.id) }
        return ChatGPTPlan(keychain: keychain, api: api) { _ in throw AssistantProblem.planDenied }
    }

    func testRotationAndRevocation() async throws {
        let plan = saved(expired: true)
        let refresh = #"{"access_token":"replacement","refresh_token":"rotated","token_type":"Bearer","expires_in":3600}"#
        stub([.init(body: refresh), models])
        plan.restore()
        try await finish(plan)
        XCTAssertTrue(memory.store.withLock { $0?.records.first?.session?.refresh == "rotated" })
        XCTAssertTrue(AssistantStub.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer replacement")
        let fields = String(decoding: AssistantStub.requests.first?.httpBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(fields.contains("grant_type=refresh_token") && !fields.contains("scope="))
        let id = try XCTUnwrap(plan.active)
        stub([.init(body: #"{"issuer":"https://auth.openai.com","revocation_endpoint":"https://auth.openai.com/revoke"}"#), .init()])
        plan.disconnect(id)
        try await finish(plan)
        XCTAssertTrue(!plan.unconfirmed && plan.active == nil && plan.models.isEmpty)
        XCTAssertTrue(memory.store.withLock { $0?.records.first?.session == nil && $0?.records.first?.id == id })
        XCTAssertTrue(String(decoding: AssistantStub.requests.last?.httpBody ?? Data(), as: UTF8.self).contains("token=rotated"))
    }

    func testRejectsOffsiteRevocationAndClearsLocally() async throws {
        let plan = saved()
        let id = try XCTUnwrap(memory.store.withLock { $0?.active })
        stub([.init(body: #"{"issuer":"https://auth.openai.com","revocation_endpoint":"https://wrong.test/revoke"}"#)])
        plan.disconnect(id)
        try await finish(plan)
        XCTAssertEqual(AssistantStub.requests.count, 1)
        XCTAssertTrue(plan.unconfirmed && memory.store.withLock { $0?.records.first?.session == nil })
    }

    func testTerminalRefreshAndOffline() async throws {
        let plan = saved(expired: true)
        stub([.init(error: .notConnectedToInternet)])
        plan.restore()
        try await finish(plan)
        XCTAssertEqual(plan.problem, .offline)
        XCTAssertTrue(memory.store.withLock { $0?.records.first?.session != nil })
        stub([.init(status: 400, body: #"{"error":"invalid_grant"}"#)])
        plan.reload()
        try await finish(plan)
        XCTAssertEqual(plan.problem, .planExpired)
        XCTAssertTrue(memory.store.withLock { $0?.records.first?.session == nil })
    }

    func testWrongReturningIdentityLeavesTheOriginalSessionAlone() async throws {
        _ = saved()
        let plan = ChatGPTPlan(keychain: keychain, api: api) { [self] attempt in
            let (jwt, jwks) = try signed(nonce: attempt.nonce, changes: ["sub":"somebody-else"])
            let response = try json(["access_token":"other", "refresh_token":"other", "token_type":"Bearer",
                                     "expires_in":3600, "scope":ChatGPTAPI.scopes, "id_token":jwt])
            stub([.init(body: String(decoding: response, as: UTF8.self)), .init(body: String(decoding: jwks, as: UTF8.self))])
            return ChatGPTCallback(code: "example", client: "issued", redirect: "http://127.0.0.1:1444/auth/callback")
        }
        stub([models])
        plan.restore()
        try await finish(plan)
        let id = try XCTUnwrap(plan.active)
        let choices = plan.models
        plan.signIn(account: id)
        try await finish(plan)
        XCTAssertEqual(plan.problem, .planIdentity)
        XCTAssertTrue(plan.active == id && plan.models == choices)
        XCTAssertTrue(memory.store.withLock { $0?.records.first?.session?.access == "sample" })
    }

    func testPlanCredentialsAndModelsCannotBeUsedAsKeys() throws {
        let token = AssistantCredential.plan("sample")
        var other = URLRequest(url: URL(string: "https://example.test/")!)
        token.apply(to: &other, for: .openAI)
        XCTAssertNil(other.value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(Mirror(reflecting: token).children.isEmpty)
        let model = AssistantEngine.defaultModel(for: .openAI)
        XCTAssertThrowsError(try AssistantRequest.make(question, model: model, credential: token))
        let choice = AssistantModel(service: .openAI, id: "chatgpt:local:slug", name: "Model")
        XCTAssertThrowsError(try AssistantRequest.make(question, model: choice, credential: .apiKey("sample"), planSlug: "slug"))
    }

    func testRevokedAndRestrictedAccess() async throws {
        let plan = saved()
        stub([models, .init(status: 403, body: #"{"error":{"code":"subscription_sharing_user_not_eligible"}}"#),
              .init(status: 401, body: #"{"error":{"code":"token_revoked"}}"#)])
        plan.restore()
        try await finish(plan)
        let choice = try XCTUnwrap(plan.models.first)
        for failure in [AssistantProblem.planRestricted, .planExpired] {
            do {
                for try await _ in plan.answer(question, model: choice) {}
                XCTFail("Unexpected permission")
            } catch { XCTAssertEqual(error as? AssistantProblem, failure) }
        }
        XCTAssertEqual(AssistantStub.requests.count, 3)
        XCTAssertTrue(plan.models.isEmpty && memory.store.withLock { $0?.records.first?.session == nil })
    }

    func testUsageLimitPausesEvenAfterText() async throws {
        let plan = saved()
        stub([models])
        plan.restore()
        try await finish(plan)
        let model = try XCTUnwrap(plan.models.first)
        stub([.init(body: """
            data: {"type":"response.output_text.delta","delta":"Before"}

            data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}

            \n
            """), success])
        for _ in 0..<2 {
            do {
                for try await _ in plan.answer(question, model: model) {}
                XCTFail("Expected usage limit")
            } catch { XCTAssertEqual(error as? AssistantProblem, .planLimit) }
        }
        XCTAssertTrue(plan.paused)
        XCTAssertEqual(AssistantStub.requests.count, 1)
        plan.resume()
        for try await _ in plan.answer(question, model: model) {}
        XCTAssertEqual(AssistantStub.requests.count, 2)
    }
}
#endif
