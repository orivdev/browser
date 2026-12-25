#if os(macOS)
import CryptoKit
import Foundation
import Security

protocol ChatGPTPrivate: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {}
extension ChatGPTPrivate {
    var description: String { "<private>" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:]) }
}

extension Data {
    var chatGPTBase64: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init?(chatGPTBase64 value: String) {
        let base = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let data = Data(base64Encoded: base + String(repeating: "=", count: (4 - base.utf8.count % 4) % 4)),
              data.chatGPTBase64 == value else { return nil }
        self = data
    }
}

struct ChatGPTIdentity: Decodable, ChatGPTPrivate {
    let sub: String
    let email: String?
    let iss: String
    let exp, iat: Int
    let nbf: Int?
    let nonce, azp, at_hash: String?
    let aud: Audience

    struct Audience: Decodable {
        let values: [String]
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(String.self) { values = [value] }
            else { values = try container.decode([String].self) }
        }
    }

    private struct Header: Decodable {
        let alg, kid: String
        let crit: [String]?
    }

    struct Keys: Decodable {
        let keys: [Key]
        struct Key: Decodable {
            let kty: String
            let kid, alg, use, n, e: String?
            let key_ops: [String]?

            // SecKey expects an RSA public key in PKCS #1 DER. Signature verification
            // and key validation are both performed by Security.framework.
            func publicKey() -> SecKey? {
                guard kty == "RSA", alg == nil || alg == "RS256", use == nil || use == "sig",
                      key_ops?.contains("verify") != false, let n, let e,
                      let modulus = Data(chatGPTBase64: n), (256...1024).contains(modulus.count),
                      let exponent = Data(chatGPTBase64: e), (1...8).contains(exponent.count) else { return nil }
                func der(_ tag: UInt8, _ bytes: Data) -> Data {
                    let length = bytes.count
                    let size: [UInt8] = length < 128 ? [UInt8(length)] : [0x82, UInt8(length >> 8), UInt8(length & 255)]
                    return Data([tag] + size) + bytes
                }
                func integer(_ bytes: Data) -> Data {
                    der(2, (bytes[0] >= 128 ? Data([0]) : Data()) + bytes)
                }
                let rsa = der(0x30, integer(modulus) + integer(exponent))
                let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
                guard let key = SecKeyCreateWithData(rsa as CFData, attributes, nil),
                      SecKeyGetBlockSize(key) >= 256 else { return nil }
                return key
            }
        }
    }

    static func verify(_ jwt: String, keys: Keys, client: String, nonce: String, access: String,
                       refreshing: Bool = false, now: Date = Date()) throws -> Self {
        let parts = jwt.components(separatedBy: ".")
        let decoder = JSONDecoder()
        guard parts.count == 3, let headerData = Data(chatGPTBase64: parts[0]),
              let header = try? decoder.decode(Header.self, from: headerData), header.alg == "RS256",
              header.crit == nil, !header.kid.isEmpty,
              let claims = Data(chatGPTBase64: parts[1]), let signature = Data(chatGPTBase64: parts[2]) else {
            throw AssistantProblem.planIdentity
        }
        let matches = keys.keys.filter { $0.kid == header.kid }
        let signed = Data(parts.prefix(2).joined(separator: ".").utf8)
        let seconds = Int(now.timeIntervalSince1970)
        guard matches.count == 1, let key = matches.first?.publicKey(),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData, signature as CFData, nil),
              let user = try? decoder.decode(Self.self, from: claims),
              user.iss == ChatGPTAPI.issuer, user.aud.values.contains(client),
              user.azp == client || (user.azp == nil && user.aud.values.count == 1),
              // Allow for a clock that is up to a minute slow.
              user.exp > seconds, user.iat <= seconds + 60, user.iat < user.exp, (user.nbf ?? 0) <= seconds + 60,
              user.nonce == nonce || (refreshing && user.nonce == nil), !user.sub.isEmpty,
              user.at_hash == nil || user.at_hash == Data(SHA256.hash(data: Data(access.utf8)).prefix(16)).chatGPTBase64
        else { throw AssistantProblem.planIdentity }
        return user
    }
}
#endif
