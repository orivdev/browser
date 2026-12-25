import CryptoKit
import Foundation

/// A passkey kept in a login: a WebAuthn ES256 (P-256) key pair for one relying party, synced
/// with the item like a password. The private key never leaves the vault; it only signs.
public struct VaultPasskey: Codable, Sendable, Equatable {
    public let credentialID: Data
    /// The relying party ID, such as `github.com`.
    public let relyingParty: String
    public let userHandle: Data
    public let userName: String
    public let createdAt: Date
    let privateKey: Data

    /// A passkey another password manager sent, with its private key as PKCS #8. Nil for keys
    /// other than P-256, which Oriv can't sign with.
    init?(credentialID: Data, relyingParty: String, userName: String, userHandle: Data, pkcs8: Data, createdAt: Date) {
        guard !credentialID.isEmpty, !relyingParty.isEmpty, let key = try? P256.Signing.PrivateKey(derRepresentation: pkcs8) else { return nil }
        self.credentialID = credentialID
        self.relyingParty = relyingParty.lowercased()
        self.userHandle = userHandle
        self.userName = userName
        self.createdAt = createdAt
        privateKey = key.rawRepresentation
    }

    /// The private key as PKCS #8, only for the person's export to another password manager.
    var pkcs8: Data? { (try? P256.Signing.PrivateKey(rawRepresentation: privateKey))?.derRepresentation }

    init(relyingParty: String, userName: String, userHandle: Data, createdAt: Date) {
        credentialID = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
        self.relyingParty = relyingParty
        self.userHandle = userHandle
        self.userName = userName
        self.createdAt = createdAt
        privateKey = P256.Signing.PrivateKey().rawRepresentation
    }

    /// The parts of a passkey that aren't secret, for lists and the system's AutoFill.
    public var info: VaultPasskeyInfo {
        VaultPasskeyInfo(credentialID: credentialID, relyingParty: relyingParty, userHandle: userHandle, userName: userName, createdAt: createdAt)
    }

    var encoded: String { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "" }

    init?(encoded: String) {
        guard !encoded.isEmpty, let value = try? JSONDecoder().decode(Self.self, from: Data(encoded.utf8)) else { return nil }
        self = value
    }
}

extension VaultPasskey: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "VaultPasskey(\(relyingParty), key: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["relyingParty": relyingParty], displayStyle: .struct) }
}

/// A passkey without its private key.
public struct VaultPasskeyInfo: Sendable, Equatable, Hashable {
    public let credentialID: Data
    public let relyingParty: String
    public let userHandle: Data
    public let userName: String
    public let createdAt: Date
}

/// What a website gets back when the person creates a passkey.
public struct VaultPasskeyRegistration: Sendable {
    public let itemID: UUID
    public let credentialID: Data
    public let attestationObject: Data
}

/// What a website gets back when the person signs in with a passkey.
public struct VaultPasskeyAssertion: Sendable {
    public let credentialID: Data
    public let userHandle: Data
    public let authenticatorData: Data
    public let signature: Data
}

/// The WebAuthn parts Oriv builds itself: authenticator data, the "none" attestation, and
/// assertion signatures. Passkeys are synced, so the flags say backup-eligible and backed up,
/// and the signature counter stays 0 as for other synced passkeys.
enum WebAuthn {
    static let es256 = -7
    private static let userPresent: UInt8 = 0x01
    private static let userVerified: UInt8 = 0x04
    private static let backupEligible: UInt8 = 0x08
    private static let backedUp: UInt8 = 0x10
    private static let attestedData: UInt8 = 0x40

    static func authenticatorData(relyingParty: String, attested: (credentialID: Data, publicKey: P256.Signing.PublicKey)? = nil) -> Data {
        var data = Data(SHA256.hash(data: Data(relyingParty.utf8)))
        data.append(userPresent | userVerified | backupEligible | backedUp | (attested == nil ? 0 : attestedData))
        data.append(contentsOf: [0, 0, 0, 0])
        if let attested {
            data.append(Data(count: 16)) // AAGUID: zeros, so websites can't tell which app holds the passkey.
            data.append(UInt8(attested.credentialID.count >> 8))
            data.append(UInt8(attested.credentialID.count & 0xff))
            data.append(attested.credentialID)
            data.append(coseKey(attested.publicKey))
        }
        return data
    }

    /// The public key as a COSE_Key: EC2, ES256, P-256, x and y.
    static func coseKey(_ key: P256.Signing.PublicKey) -> Data {
        let raw = key.rawRepresentation
        return CBOR.map([
            (CBOR.int(1), CBOR.int(2)), (CBOR.int(3), CBOR.int(es256)), (CBOR.int(-1), CBOR.int(1)),
            (CBOR.int(-2), CBOR.bytes(raw.prefix(32))), (CBOR.int(-3), CBOR.bytes(raw.suffix(32))),
        ])
    }

    static func attestationObject(authenticatorData: Data) -> Data {
        CBOR.map([
            (CBOR.text("fmt"), CBOR.text("none")),
            (CBOR.text("attStmt"), CBOR.map([])),
            (CBOR.text("authData"), CBOR.bytes(authenticatorData)),
        ])
    }

    static func sign(_ passkey: VaultPasskey, clientDataHash: Data) throws -> (authenticatorData: Data, signature: Data) {
        let key = try P256.Signing.PrivateKey(rawRepresentation: passkey.privateKey)
        let data = authenticatorData(relyingParty: passkey.relyingParty)
        let signature = try key.signature(for: data + clientDataHash)
        return (data, signature.derRepresentation)
    }
}

/// Just enough CBOR (RFC 8949) for WebAuthn: canonical encodings of integers, byte and text
/// strings, and maps, each item already encoded.
enum CBOR {
    static func int(_ value: Int) -> Data {
        value >= 0 ? head(0, UInt64(value)) : head(1, UInt64(-1 - value))
    }

    static func bytes(_ value: some DataProtocol) -> Data { head(2, UInt64(value.count)) + Data(value) }
    static func text(_ value: String) -> Data { head(3, UInt64(value.utf8.count)) + Data(value.utf8) }

    static func map(_ pairs: [(Data, Data)]) -> Data {
        pairs.reduce(head(5, UInt64(pairs.count))) { $0 + $1.0 + $1.1 }
    }

    private static func head(_ major: UInt8, _ value: UInt64) -> Data {
        let type = major << 5
        switch value {
        case ..<24: return Data([type | UInt8(value)])
        case ..<0x100: return Data([type | 24, UInt8(value)])
        case ..<0x10000: return Data([type | 25, UInt8(value >> 8), UInt8(value & 0xff)])
        case ..<0x1_0000_0000: return Data([type | 26] + (0..<4).reversed().map { UInt8((value >> ($0 * 8)) & 0xff) })
        default: return Data([type | 27] + (0..<8).reversed().map { UInt8((value >> ($0 * 8)) & 0xff) })
        }
    }
}

/// Passkeys in the vault. Creating and signing in both need the person's fresh Touch ID or
/// Face ID check; agents are refused. The private key is used here and never handed out.
extension Vault {
    /// Logins with a passkey for this relying party, most recently changed first.
    public func passkeyEntries(for relyingParty: String) -> [VaultEntry] {
        allItems
            .filter { !$0.isDeleted && $0.passkey?.relyingParty == relyingParty }
            .sorted { $0.modifiedAt > $1.modifiedAt }
            .map(VaultEntry.init)
    }

    /// Whether any of these credentials (a website's "already registered" list) is here.
    public func holdsPasskey(_ credentialIDs: [Data]) -> Bool {
        let ids = Set(credentialIDs)
        return allItems.contains { !$0.isDeleted && ($0.passkey.map { ids.contains($0.credentialID) } ?? false) }
    }

    /// Creates a passkey as a new login for the website.
    public func createPasskey(relyingParty: String, userName: String, userHandle: Data,
                              requester: VaultRequester) throws -> VaultPasskeyRegistration {
        try requireUnlocked()
        switch requester {
        case .agent: throw VaultAccessError.agentsCannotReadSecrets
        case .person(let proof): try requireFresh(proof)
        }
        let party = relyingParty.lowercased()
        guard !party.isEmpty, URL(string: "https://\(party)")?.host == party else { throw VaultAccessError.siteMismatch }
        let date = now()
        let passkey = VaultPasskey(relyingParty: party, userName: userName, userHandle: userHandle, createdAt: date)
        var item = VaultItem(kind: .login, title: party.hasPrefix("www.") ? String(party.dropFirst(4)) : party,
                             sites: ["https://\(party)"], username: userName, createdAt: date)
        item.setPasskey(passkey, at: date)
        try persist(item)
        let key = try P256.Signing.PrivateKey(rawRepresentation: passkey.privateKey)
        let data = WebAuthn.authenticatorData(relyingParty: party, attested: (passkey.credentialID, key.publicKey))
        return VaultPasskeyRegistration(itemID: item.id, credentialID: passkey.credentialID,
                                        attestationObject: WebAuthn.attestationObject(authenticatorData: data))
    }

    /// Signs a website's sign-in challenge with a login's passkey. The relying party must be
    /// the one the passkey was made for.
    public func passkeyAssertion(_ id: UUID, relyingParty: String, clientDataHash: Data,
                                 requester: VaultRequester) throws -> VaultPasskeyAssertion {
        let item = try existing(id)
        switch requester {
        case .agent: throw VaultAccessError.agentAccessNotGranted
        case .person(let proof): try requireFresh(proof)
        }
        guard !item.isDeleted, let passkey = item.passkey else { throw VaultAccessError.notALogin }
        guard passkey.relyingParty == relyingParty.lowercased() else { throw VaultAccessError.siteMismatch }
        let signed = try WebAuthn.sign(passkey, clientDataHash: clientDataHash)
        return VaultPasskeyAssertion(credentialID: passkey.credentialID, userHandle: passkey.userHandle,
                                     authenticatorData: signed.authenticatorData, signature: signed.signature)
    }

    /// Takes in the items another vault holds, such as passkeys the AutoFill extension saved in
    /// its inbox, then removes them there. A new passkey replaces one for the same account, or
    /// joins a saved login with the same website and user name that has none. Returns how many came in.
    @discardableResult
    public func absorb(_ inbox: Vault) throws -> Int {
        try requireUnlocked()
        var count = 0
        for incoming in Array(inbox.allItems) {
            if let current = item(incoming.id) {
                try persist(VaultItem.merge(current, incoming))
            } else if let passkey = incoming.passkey, var match = home(for: passkey) {
                match.setPasskey(passkey, at: now())
                try persist(match)
            } else {
                try persist(incoming)
            }
            try inbox.removeLocally(incoming.id)
            count += 1
        }
        return count
    }

    /// Saves a passkey from an import: into the login it belongs to, or as a new login.
    func adopt(_ passkey: VaultPasskey) throws {
        let date = now()
        // Only a fresh registration from the inbox can replace an existing passkey.
        if var match = home(for: passkey), match.passkey == nil {
            match.setPasskey(passkey, at: date)
            try persist(match)
            return
        }
        let party = passkey.relyingParty
        var item = VaultItem(kind: .login, title: party.hasPrefix("www.") ? String(party.dropFirst(4)) : party,
                             sites: ["https://\(party)"], username: passkey.userName, createdAt: date)
        item.setPasskey(passkey, at: date)
        try persist(item)
    }

    private func home(for passkey: VaultPasskey) -> VaultItem? {
        let live = allItems.filter { $0.kind == .login && !$0.isDeleted }
        if let same = live.first(where: { $0.passkey?.relyingParty == passkey.relyingParty && $0.passkey?.userHandle == passkey.userHandle }) {
            return same
        }
        let site = "https://\(passkey.relyingParty)"
        return live.first { $0.passkey == nil && $0.sites.contains(site) && !$0.username.isEmpty && $0.username == passkey.userName }
    }
}
