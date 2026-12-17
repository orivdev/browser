import Foundation

/// Have I Been Pwned's Pwned Passwords range API, which never sees a password or a full hash.
enum PasswordLeakService {
    static let host = "api.pwnedpasswords.com"

    @Sendable static func range(_ prefix: String) async throws -> String {
        guard prefix.count == 5, prefix.allSatisfy(\.isHexDigit),
              let url = URL(string: "https://\(host)/range/\(prefix)") else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        // Padding makes every response about the same size, so its length says nothing either.
        request.setValue("true", forHTTPHeaderField: "Add-Padding")
        request.setValue("Oriv", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return String(decoding: data, as: UTF8.self)
    }

    /// No cookies, cache or stored credentials.
    private static let session = URLSession(configuration: .ephemeral)
}
