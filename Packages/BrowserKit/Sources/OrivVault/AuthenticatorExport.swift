import Foundation

/// One QR code from Google Authenticator's "Transfer accounts → Export accounts": an
/// `otpauth-migration://offline?data=…` link whose data is a base64 protobuf message. A large
/// export is split over several QR codes that name their batch, place and total. Google doesn't
/// publish the format, so anything unexpected is refused or counted rather than guessed.
public struct AuthenticatorExport: Sendable, Equatable {
    public let setups: [OneTimeCodeSetup]
    /// Accounts Oriv can't make codes for: counter-based ones, MD5, or too short a secret.
    public let unsupported: Int
    public let batch: Int
    /// This QR code's place in the export, from 0.
    public let index: Int
    /// How many QR codes the export has.
    public let count: Int

    /// Google puts ten accounts in one QR code; this leaves room without letting a crafted link run on.
    static let maximumAccounts = 200
    static let maximumLength = 64 * 1024

    public static func recognizes(_ text: String) -> Bool { text.lowercased().hasPrefix("otpauth-migration://") }

    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.recognizes(trimmed), trimmed.utf8.count <= Self.maximumLength,
              let components = URLComponents(string: trimmed), components.host?.lowercased() == "offline",
              // `queryItems` leaves a literal + alone, and percent-decodes the rest.
              let raw = components.queryItems?.first(where: { $0.name == "data" })?.value,
              // A + that something turned into a space, and URL-safe base64, still read the same.
              let payload = Self.decode(raw), let fields = ProtobufMessage(payload) else { return nil }
        var setups: [OneTimeCodeSetup] = []
        var unsupported = 0
        for account in fields.messages(1).prefix(Self.maximumAccounts) {
            guard let message = ProtobufMessage(account) else { return nil }
            if let setup = Self.setup(message) { setups.append(setup) } else { unsupported += 1 }
        }
        guard !setups.isEmpty || unsupported > 0 else { return nil }
        let count = min(max(1, fields.number(3) ?? 1), 100)
        self.setups = setups
        self.unsupported = unsupported
        batch = fields.number(5) ?? 0
        self.count = count
        index = min(max(0, fields.number(4) ?? 0), count - 1)
    }

    private static func decode(_ text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: " ", with: "+").replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/").replacingOccurrences(of: "=", with: "")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }

    private static func setup(_ message: ProtobufMessage) -> OneTimeCodeSetup? {
        // Type 1 counts up instead of using the clock.
        guard message.number(6) != 1, let secret = message.messages(1).last else { return nil }
        let algorithm: OneTimeCodeSetup.Algorithm
        switch message.number(4) ?? 0 {
        case 0, 1: algorithm = .sha1
        case 2: algorithm = .sha256
        case 3: algorithm = .sha512
        default: return nil
        }
        let digits: Int
        switch message.number(5) ?? 0 {
        case 0, 1: digits = 6
        case 2: digits = 8
        default: return nil
        }
        let name = message.text(2) ?? ""
        let parts = name.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let issuer = message.text(3).flatMap { $0.isEmpty ? nil : $0 } ?? (parts.count == 2 ? parts[0] : "")
        return OneTimeCodeSetup(secret: secret, algorithm: algorithm, digits: digits,
                                issuer: issuer, account: parts.last ?? "")
    }
}

/// The few protobuf pieces the export uses: varints and length-delimited fields.
struct ProtobufMessage {
    private var numbers: [Int: Int] = [:]
    private var chunks: [Int: [Data]] = [:]

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        var position = 0
        func varint() -> UInt64? {
            var value: UInt64 = 0, shift: UInt64 = 0
            while position < bytes.count, shift < 64 {
                let byte = bytes[position]
                position += 1
                value |= UInt64(byte & 0x7f) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }
        while position < bytes.count {
            guard let key = varint(), let field = Int(exactly: key >> 3), field > 0 else { return nil }
            switch key & 7 {
            case 0:
                guard let value = varint() else { return nil }
                numbers[field] = Int(truncatingIfNeeded: value)
            case 1, 5:
                position += key & 7 == 1 ? 8 : 4
                guard position <= bytes.count else { return nil }
            case 2:
                guard let raw = varint(), let length = Int(exactly: raw), length <= bytes.count - position else { return nil }
                chunks[field, default: []].append(Data(bytes[position..<position + length]))
                position += length
            default:
                return nil
            }
        }
    }

    func number(_ field: Int) -> Int? { numbers[field] }
    func messages(_ field: Int) -> [Data] { chunks[field] ?? [] }
    func text(_ field: Int) -> String? { chunks[field]?.last.flatMap { String(data: $0, encoding: .utf8) } }
}

/// Verification code setups gathered from one or more QR codes, pictures or links. Keeps track of
/// which parts of a Google Authenticator export are still missing.
public struct OneTimeCodeCollection: Sendable, Equatable {
    public enum Outcome: Equatable, Sendable {
        /// New codes came in. An export's part counts even when it only held repeats.
        case added
        /// This QR code was read before.
        case repeated
        /// A setup Oriv can't make codes for, such as a counter-based one.
        case unsupported
        /// Not about verification codes.
        case unrecognized
    }

    public private(set) var setups: [OneTimeCodeSetup] = []
    public private(set) var unsupported = 0
    // Remember repeated scans without keeping the refused setup secrets.
    private var skippedLinks: Set<Int> = []
    private var parts: [Int: Set<Int>] = [:]
    private var totals: [Int: Int] = [:]

    public init() {}

    /// A refused standalone link adds to the skipped count but gives us nothing to review.
    public var isEmpty: Bool { setups.isEmpty && parts.isEmpty }
    /// QR codes read from an export, and how many it has.
    public var partsRead: Int { parts.values.reduce(0) { $0 + $1.count } }
    public var partsTotal: Int { totals.values.reduce(0, +) }
    public var isComplete: Bool { !isEmpty && partsRead == partsTotal }

    /// Whether a link or QR code's text is about verification codes at all.
    public static func recognizes(_ text: String) -> Bool {
        text.lowercased().hasPrefix("otpauth://") || AuthenticatorExport.recognizes(text)
    }

    @discardableResult
    public mutating func add(_ text: String) -> Outcome {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.recognizes(trimmed) else { return .unrecognized }
        if AuthenticatorExport.recognizes(trimmed) {
            guard let export = AuthenticatorExport(trimmed) else { return .unsupported }
            guard parts[export.batch, default: []].insert(export.index).inserted else { return .repeated }
            totals[export.batch] = max(totals[export.batch] ?? 0, export.count)
            export.setups.forEach { insert($0) }
            unsupported += export.unsupported
            return .added
        }
        guard let setup = OneTimeCodeSetup(trimmed) else {
            if trimmed.lowercased().hasPrefix("otpauth://hotp/") {
                guard skippedLinks.insert(trimmed.hashValue).inserted else { return .repeated }
                unsupported += 1
            }
            return .unsupported
        }
        return insert(setup) ? .added : .repeated
    }

    @discardableResult
    private mutating func insert(_ setup: OneTimeCodeSetup) -> Bool {
        guard !setups.contains(where: { $0.makesSameCodes(as: setup) }) else { return false }
        setups.append(setup)
        return true
    }
}

extension AuthenticatorExport: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "AuthenticatorExport(\(setups.count) codes, part \(index + 1) of \(count))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["count": setups.count], displayStyle: .struct) }
}

extension OneTimeCodeSetup {
    /// The same secret and settings, whatever the names around it say.
    public func makesSameCodes(as other: OneTimeCodeSetup) -> Bool {
        secret == other.secret && algorithm == other.algorithm && digits == other.digits && period == other.period
    }
    static func areSame(_ one: String, _ other: String) -> Bool {
        guard let first = Self(one), let second = Self(other) else { return one == other }
        return first.makesSameCodes(as: second)
    }
}
