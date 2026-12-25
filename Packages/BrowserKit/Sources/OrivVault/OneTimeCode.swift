import CryptoKit
import Foundation

/// The secret behind a login's verification codes (TOTP, RFC 6238), read from an
/// `otpauth://totp/…` link or a setup key typed by hand. Its description never shows the secret.
public struct OneTimeCodeSetup: Equatable, Sendable {
    public enum Algorithm: String, Sendable, CaseIterable { case sha1 = "SHA1", sha256 = "SHA256", sha512 = "SHA512" }

    public let secret: Data
    public let algorithm: Algorithm
    public let digits: Int
    public let period: Int
    public let issuer: String
    public let account: String

    public init?(secret: Data, algorithm: Algorithm = .sha1, digits: Int = 6, period: Int = 30,
                 issuer: String = "", account: String = "") {
        guard secret.count >= 10, (6...8).contains(digits), (10...120).contains(period) else { return nil }
        self.secret = secret
        self.algorithm = algorithm
        self.digits = digits
        self.period = period
        self.issuer = issuer
        self.account = account
    }

    /// Reads an `otpauth://totp/` link, or a base32 setup key with any spaces or dashes.
    /// Counter-based (HOTP) links aren't supported.
    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("otpauth://") {
            guard let components = URLComponents(string: trimmed), components.host?.lowercased() == "totp" else { return nil }
            let query = Dictionary((components.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            guard let secret = query["secret"].flatMap(Base32.decode) else { return nil }
            let label = components.path.hasPrefix("/") ? String(components.path.dropFirst()) : components.path
            let parts = label.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            let issuer = query["issuer"].flatMap { $0.isEmpty ? nil : $0 } ?? (parts.count == 2 ? parts[0] : "")
            let account = parts.last ?? ""
            let algorithm = query["algorithm"].flatMap { Algorithm(rawValue: $0.uppercased()) } ?? .sha1
            if let raw = query["algorithm"], !raw.isEmpty, Algorithm(rawValue: raw.uppercased()) == nil { return nil }
            let digits = query["digits"] ?? ""
            let period = query["period"] ?? ""
            guard let digits = Int(digits.isEmpty ? "6" : digits), let period = Int(period.isEmpty ? "30" : period) else { return nil }
            self.init(secret: secret, algorithm: algorithm, digits: digits, period: period, issuer: issuer, account: account)
        } else {
            guard let secret = Base32.decode(trimmed) else { return nil }
            self.init(secret: secret)
        }
    }

    /// The canonical `otpauth://` form that Oriv stores and exports.
    public var link: String {
        var components = URLComponents()
        components.scheme = "otpauth"
        components.host = "totp"
        let label = issuer.isEmpty ? account : account.isEmpty ? issuer : "\(issuer):\(account)"
        components.path = "/" + label
        var items = [URLQueryItem(name: "secret", value: Base32.encode(secret))]
        if !issuer.isEmpty { items.append(URLQueryItem(name: "issuer", value: issuer)) }
        if algorithm != .sha1 { items.append(URLQueryItem(name: "algorithm", value: algorithm.rawValue)) }
        if digits != 6 { items.append(URLQueryItem(name: "digits", value: "\(digits)")) }
        if period != 30 { items.append(URLQueryItem(name: "period", value: "\(period)")) }
        components.queryItems = items
        return components.string ?? ""
    }

    public func code(at date: Date) -> String {
        let seconds = date.timeIntervalSince1970
        guard seconds.isFinite, let step = UInt64(exactly: floor(max(0, seconds) / Double(period))) else { return "" }
        let counter = step.bigEndian
        let message = withUnsafeBytes(of: counter) { Data($0) }
        let key = SymmetricKey(data: secret)
        let hash: [UInt8] = switch algorithm {
        case .sha1: Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        case .sha256: Array(HMAC<SHA256>.authenticationCode(for: message, using: key))
        case .sha512: Array(HMAC<SHA512>.authenticationCode(for: message, using: key))
        }
        let offset = Int(hash[hash.count - 1] & 0x0f)
        let value = (UInt32(hash[offset] & 0x7f) << 24) | (UInt32(hash[offset + 1]) << 16)
            | (UInt32(hash[offset + 2]) << 8) | UInt32(hash[offset + 3])
        var modulus: UInt32 = 1
        for _ in 0..<digits { modulus *= 10 }
        let number = String(value % modulus)
        return String(repeating: "0", count: digits - number.count) + number
    }

    /// When the code shown at `date` stops working.
    public func expiry(after date: Date) -> Date {
        let step = Double(period)
        return Date(timeIntervalSince1970: (floor(date.timeIntervalSince1970 / step) + 1) * step)
    }
}

extension OneTimeCodeSetup: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "OneTimeCodeSetup(\(algorithm.rawValue), \(digits) digits, \(period)s, secret: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["digits": digits, "period": period], displayStyle: .struct) }
}

/// A verification code to show or fill, and when it runs out.
public struct VaultOneTimeCode: Equatable, Sendable {
    public let code: String
    public let expiresAt: Date
    public let period: Int

    /// A code with less time left than this is likely to run out before the website checks it.
    public static let fillMargin: TimeInterval = 3

    /// How long to wait before filling so the website gets a code that lasts, or nil to fill now.
    public func fillDelay(at date: Date) -> TimeInterval? {
        let left = expiresAt.timeIntervalSince(date)
        return left < Self.fillMargin ? max(0, left) + 0.05 : nil
    }
}

extension VaultOneTimeCode: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "VaultOneTimeCode(expiresAt: \(expiresAt), code: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["expiresAt": expiresAt], displayStyle: .struct) }
}

/// RFC 4648 base32, as setup keys use. Decoding ignores case, spaces, dashes and padding.
enum Base32 {
    static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    static func decode(_ text: String) -> Data? {
        let cleaned = text.uppercased().filter { !" -=\t\n".contains($0) }
        guard !cleaned.isEmpty else { return nil }
        var bits = 0, value = 0
        var bytes: [UInt8] = []
        for character in cleaned {
            guard let index = alphabet.firstIndex(of: character) else { return nil }
            value = (value << 5) | index
            bits += 5
            if bits >= 8 {
                bytes.append(UInt8((value >> (bits - 8)) & 0xff))
                bits -= 8
            }
        }
        return Data(bytes)
    }

    static func encode(_ data: Data) -> String {
        var output = ""
        var bits = 0, value = 0
        for byte in data {
            value = (value << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                output.append(alphabet[(value >> (bits - 5)) & 31])
                bits -= 5
            }
        }
        if bits > 0 { output.append(alphabet[(value << (5 - bits)) & 31]) }
        return output
    }
}
