#if os(macOS)
import CryptoKit
import Foundation

struct ChatGPTAttempt: ChatGPTPrivate {
    let state = random(), nonce = random(), verifier = random()
    let host: String
    let client: String?
    let consent: Bool

    private static func random() -> String {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }).chatGPTBase64
    }

    func authorize(redirect: String) throws -> URL {
        var fields = ["client_id": client ?? "dynamic_agent_client", "ext_agent_host_id": host,
                      "redirect_uri": redirect, "response_type": "code", "resource": ChatGPTAPI.resource,
                      "scope": ChatGPTAPI.scopes, "state": state, "nonce": nonce, "code_challenge_method": "S256",
                      "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).chatGPTBase64]
        if client == nil { fields["agent_name_hint"] = "Oriv" }
        if consent { fields["prompt"] = "consent" }
        // Do not retain an ID token for login hints. Keep tokens out of browser URLs.
        guard let url = URL(string: ChatGPTAPI.authorize + "?" + ChatGPTAPI.form(fields)) else {
            throw AssistantProblem.planRegistration
        }
        return url
    }
}

struct ChatGPTAPI: Sendable {
    static let issuer = "https://auth.openai.com"
    static let authorize = "https://auth.openai.com/api/accounts/authorize"
    static let token = "https://auth.openai.com/api/accounts/oauth/token"
    static let discovery = "https://auth.openai.com/.well-known/openid-configuration"
    static let jwks = "https://auth.openai.com/.well-known/jwks.json"
    static let resource = "https://api.openai.com/v1"
    static let catalog = "https://api.openai.com/v1/models"
    static let scopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    static let planScopes: Set<String> = ["offline_access", "resource.invoke", "chatgpt.tokens.use.direct"]
    var protocolClass: URLProtocol.Type?

    static func form(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return fields.sorted { $0.key < $1.key }.map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&")
    }

    private struct Tokens: Decodable, ChatGPTPrivate {
        let access_token, token_type: String
        let refresh_token, id_token, scope: String?
        let expires_in: Int
    }

    struct Model: Decodable {
        let slug, display_name, visibility: String
    }

    private struct Catalog: Decodable { let models: [Model] }
    private struct Discovery: Decodable { let issuer, revocation_endpoint: String }

    private func request(_ address: String, fields: [String: String]? = nil, access: String? = nil) async throws -> Data {
        guard let url = URL(string: address), url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil, url.query == nil, url.fragment == nil,
              access == nil ? url.host == "auth.openai.com" : address == Self.catalog else {
            throw AssistantProblem.planRegistration
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        request.setValue("Oriv", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let access { request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization") }
        if let fields {
            request.httpMethod = "POST"
            request.httpBody = Data(Self.form(fields).utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        return try await AssistantTransport.planData(request, protocolClass: protocolClass)
    }

    private func decoded<T: Decodable>(_ type: T.Type, _ address: String, fields: [String: String]? = nil,
                                       access: String? = nil) async throws -> T {
        let data = try await request(address, fields: fields, access: access)
        guard let value = try? JSONDecoder().decode(type, from: data) else { throw AssistantProblem.failed(status: 200) }
        return value
    }

    func exchange(_ callback: ChatGPTCallback, attempt: ChatGPTAttempt) async throws -> (ChatGPTIdentity, ChatGPTSession) {
        let fields = ["grant_type": "authorization_code", "code": callback.code, "client_id": callback.client,
                      "code_verifier": attempt.verifier, "redirect_uri": callback.redirect, "resource": Self.resource]
        let tokens = try await decoded(Tokens.self, Self.token, fields: fields)
        let session = try session(tokens, nonce: attempt.nonce)
        guard let jwt = tokens.id_token else { throw AssistantProblem.planIdentity }
        let keys = try await decoded(ChatGPTIdentity.Keys.self, Self.jwks)
        let user = try ChatGPTIdentity.verify(jwt, keys: keys, client: callback.client, nonce: attempt.nonce, access: session.access)
        return (user, session)
    }

    private func session(_ tokens: Tokens, nonce: String, previous: ChatGPTSession? = nil) throws -> ChatGPTSession {
        let scopes = tokens.scope.map { Set($0.split(separator: " ").map(String.init)) } ?? previous?.scopes ?? []
        guard tokens.token_type.lowercased() == "bearer", (1...3600).contains(tokens.expires_in),
              !tokens.access_token.isEmpty, tokens.access_token.utf8.allSatisfy({ (33...126).contains($0) }),
              tokens.refresh_token?.isEmpty != true, previous == nil || tokens.refresh_token != nil else {
            throw AssistantProblem.planIdentity
        }
        return ChatGPTSession(access: tokens.access_token, nonce: nonce, refresh: tokens.refresh_token,
                              expires: Date().addingTimeInterval(Double(tokens.expires_in)), scopes: scopes)
    }

    func refresh(_ record: ChatGPTRecord) async throws -> ChatGPTSession {
        guard let old = record.session, let refresh = old.refresh else { throw AssistantProblem.planExpired }
        let fields = ["grant_type": "refresh_token", "client_id": record.client, "refresh_token": refresh,
                      "resource": Self.resource]
        let tokens = try await decoded(Tokens.self, Self.token, fields: fields)
        let replacement = try session(tokens, nonce: old.nonce, previous: old)
        if let jwt = tokens.id_token {
            let keys = try await decoded(ChatGPTIdentity.Keys.self, Self.jwks)
            let user = try ChatGPTIdentity.verify(jwt, keys: keys, client: record.client, nonce: old.nonce,
                                                  access: replacement.access, refreshing: true)
            guard user.sub == record.subject else { throw AssistantProblem.planIdentity }
        }
        return replacement
    }

    func models(access: String) async throws -> [Model] {
        let catalog = try await decoded(Catalog.self, Self.catalog, access: access)
        var seen = Set<String>()
        return catalog.models.filter {
            $0.visibility == "list" && !$0.slug.isEmpty && !$0.display_name.isEmpty && seen.insert($0.slug).inserted
        }
    }

    func revoke(_ record: ChatGPTRecord) async -> Bool {
        guard let refresh = record.session?.refresh else { return true }
        for attempt in 0...1 {
            do {
                let config = try await decoded(Discovery.self, Self.discovery)
                guard config.issuer == Self.issuer, config.revocation_endpoint.hasPrefix(Self.issuer + "/") else { return false }
                let fields = ["token": refresh, "token_type_hint": "refresh_token", "client_id": record.client]
                return try await request(config.revocation_endpoint, fields: fields).isEmpty
            } catch {
                guard attempt == 0, !Task.isCancelled else { return false }
                switch error as? AssistantProblem {
                case .offline, .busy, .failed(status: nil): break
                case .failed(let status) where (status ?? 0) >= 500: break
                default: return false
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        return false
    }
}
#endif
