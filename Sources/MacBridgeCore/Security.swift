import CryptoKit
import Foundation

public enum SecurityError: Error, Equatable {
    case invalidKey
    case commitmentMismatch
    case unexpectedMessage
    case untrustedPeer
    case badSignature
    case replay
    case decryptFailed
    case notReady
}

// MARK: - Identita zařízení

/// Dlouhodobá identita zařízení (Ed25519). Veřejný klíč je otisk, který si druhá strana uloží
/// při spárování; soukromý klíč nikdy neopouští zařízení.
public struct DeviceIdentity: Sendable {
    public let signingKey: Curve25519.Signing.PrivateKey

    public init(signingKey: Curve25519.Signing.PrivateKey = .init()) { self.signingKey = signingKey }

    public init(rawRepresentation: Data) throws {
        do { signingKey = try .init(rawRepresentation: rawRepresentation) } catch { throw SecurityError.invalidKey }
    }

    public var publicKey: Data { signingKey.publicKey.rawRepresentation }
    public var rawRepresentation: Data { signingKey.rawRepresentation }

    /// Krátký čitelný otisk veřejného klíče (pro UI).
    public var fingerprint: String { DeviceIdentity.fingerprint(of: publicKey) }

    public static func fingerprint(of publicKey: Data) -> String {
        let digest = SHA256.hash(data: publicKey)
        return digest.prefix(6).map { String(format: "%02X", $0) }.joined(separator: ":")
    }
}

/// Ukládání identity do souboru s právy 0600 (Application Support/MacBridge/identity.key).
/// Soubor místo Klíčenky: ad-hoc podepsaná aplikace by po každém sestavení vyvolávala dotazy Klíčenky.
public struct IdentityFileStore {
    public let url: URL
    public init(url: URL) { self.url = url }

    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("MacBridge", isDirectory: true).appendingPathComponent("identity.key")
    }

    public func loadOrCreate() throws -> DeviceIdentity {
        if let data = try? Data(contentsOf: url), let identity = try? DeviceIdentity(rawRepresentation: data) {
            return identity
        }
        let identity = DeviceIdentity()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try identity.rawRepresentation.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return identity
    }
}

// MARK: - Párování (commit → response → reveal → porovnání 6místného kódu)

public struct PairCommit: Equatable, Sendable {
    public var commitment: Data
    init(commitment: Data) { self.commitment = commitment }
    init(_ r: inout ByteReader) throws { commitment = try r.blob() }
    func write(_ w: inout ByteWriter) { w.blob(commitment) }
}

public struct PairResponse: Equatable, Sendable {
    public var identityKey: Data
    public var ephemeralKey: Data
    public var nonce: Data
    public var name: String
    init(identityKey: Data, ephemeralKey: Data, nonce: Data, name: String) {
        self.identityKey = identityKey; self.ephemeralKey = ephemeralKey; self.nonce = nonce; self.name = name
    }
    init(_ r: inout ByteReader) throws {
        identityKey = try r.blob(); ephemeralKey = try r.blob(); nonce = try r.blob(); name = try r.string()
    }
    func write(_ w: inout ByteWriter) { w.blob(identityKey); w.blob(ephemeralKey); w.blob(nonce); w.string(name) }
}

public typealias PairReveal = PairResponse

enum Transcript {
    static func pairing(initiator i: PairResponse, responder r: PairResponse) -> Data {
        var w = ByteWriter()
        w.string("MacBridge-pair-v1")
        w.blob(i.identityKey); w.blob(i.ephemeralKey); w.blob(i.nonce)
        w.blob(r.identityKey); w.blob(r.ephemeralKey); w.blob(r.nonce)
        return Data(SHA256.hash(data: w.data))
    }

    static func commitment(for reveal: PairReveal) -> Data {
        var w = ByteWriter()
        w.string("MacBridge-commit-v1")
        w.blob(reveal.identityKey); w.blob(reveal.ephemeralKey); w.blob(reveal.nonce)
        return Data(SHA256.hash(data: w.data))
    }

    static func confirmKey(shared: SharedSecret, transcript: Data) -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript,
                                       sharedInfo: Data("MacBridge-confirm".utf8), outputByteCount: 32)
    }

    private static func confirmInput(transcript: Data, initiator: Bool) -> Data {
        var w = ByteWriter()
        w.string(initiator ? "MacBridge-confirm-initiator" : "MacBridge-confirm-responder")
        w.raw(transcript)
        return w.data
    }

    static func confirmTag(key: SymmetricKey, transcript: Data, initiator: Bool) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: confirmInput(transcript: transcript, initiator: initiator), using: key))
    }

    /// Porovnání v konstantním čase (CryptoKit) – doba neprozradí, kolik bytů souhlasí.
    static func isValidConfirmTag(_ tag: Data, key: SymmetricKey, transcript: Data, initiator: Bool) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(tag, authenticating: confirmInput(transcript: transcript, initiator: initiator), using: key)
    }

    static func shortAuthString(shared: SharedSecret, transcript: Data) -> String {
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript,
                                                 sharedInfo: Data("MacBridge-SAS".utf8), outputByteCount: 8)
        let value = key.withUnsafeBytes { raw in raw.reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
        return String(format: "%06llu", value % 1_000_000)
    }
}

private func randomBytes(_ n: Int) -> Data {
    var g = SystemRandomNumberGenerator()
    return Data((0..<n).map { _ in UInt8.random(in: .min ... .max, using: &g) })
}

/// Výsledek párování – po potvrzení shody kódu uživatelem se `peerIdentityKey` uloží jako důvěryhodný.
public struct PairingResult: Equatable, Sendable {
    public var code: String
    public var peerIdentityKey: Data
    public var peerName: String
}

/// Strana ovladače (central) – zahajuje párování.
/// Commitment brání útočníkovi uprostřed v „dolování“ shodného kódu.
public final class PairingInitiator {
    private let identity: DeviceIdentity
    private let ephemeral = Curve25519.KeyAgreement.PrivateKey()
    private let reveal: PairReveal
    private var sentCommit = false
    public private(set) var result: PairingResult?

    public init(identity: DeviceIdentity, name: String) {
        self.identity = identity
        reveal = PairReveal(identityKey: identity.publicKey, ephemeralKey: ephemeral.publicKey.rawRepresentation,
                            nonce: randomBytes(16), name: name)
    }

    public func start() -> LinkMessage {
        sentCommit = true
        return .pairCommit(PairCommit(commitment: Transcript.commitment(for: reveal)))
    }

    /// Zpracuje odpověď přijímače a vrátí zprávu s odhalením vlastních klíčů.
    public func handle(response: PairResponse) throws -> LinkMessage {
        guard sentCommit, result == nil else { throw SecurityError.unexpectedMessage }
        guard response.identityKey.count == 32, response.nonce.count == 16,
              let peerEph = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: response.ephemeralKey)
        else { throw SecurityError.invalidKey }
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: peerEph)
        let transcript = Transcript.pairing(initiator: reveal, responder: response)
        confirm = (Transcript.confirmKey(shared: shared, transcript: transcript), transcript)
        result = PairingResult(code: Transcript.shortAuthString(shared: shared, transcript: transcript),
                               peerIdentityKey: response.identityKey, peerName: response.name)
        return .pairReveal(reveal)
    }

    private var confirm: (key: SymmetricKey, transcript: Data)?

    /// Autentizované potvrzení „uživatel ověřil kód“ (HMAC klíčem z párování).
    public func confirmationMessage() -> LinkMessage? {
        guard let confirm else { return nil }
        return .pairConfirm(tag: Transcript.confirmTag(key: confirm.key, transcript: confirm.transcript, initiator: true))
    }

    public func verifyPeerConfirmation(_ tag: Data) -> Bool {
        guard let confirm else { return false }
        return Transcript.isValidConfirmTag(tag, key: confirm.key, transcript: confirm.transcript, initiator: false)
    }
}

/// Strana přijímače (peripheral) – párování přijímá jen během uživatelem otevřeného okna.
public final class PairingResponder {
    private let identity: DeviceIdentity
    private let ephemeral = Curve25519.KeyAgreement.PrivateKey()
    private let response: PairResponse
    private var commitment: Data?
    public private(set) var result: PairingResult?

    public init(identity: DeviceIdentity, name: String) {
        self.identity = identity
        response = PairResponse(identityKey: identity.publicKey, ephemeralKey: ephemeral.publicKey.rawRepresentation,
                                nonce: randomBytes(16), name: name)
    }

    public func handle(commit: PairCommit) throws -> LinkMessage {
        guard commitment == nil, commit.commitment.count == 32 else { throw SecurityError.unexpectedMessage }
        commitment = commit.commitment
        return .pairResponse(response)
    }

    public func handle(reveal: PairReveal) throws {
        guard let commitment, result == nil else { throw SecurityError.unexpectedMessage }
        guard Transcript.commitment(for: reveal) == commitment else { throw SecurityError.commitmentMismatch }
        guard reveal.identityKey.count == 32, reveal.nonce.count == 16,
              let peerEph = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: reveal.ephemeralKey)
        else { throw SecurityError.invalidKey }
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: peerEph)
        let transcript = Transcript.pairing(initiator: reveal, responder: response)
        confirm = (Transcript.confirmKey(shared: shared, transcript: transcript), transcript)
        result = PairingResult(code: Transcript.shortAuthString(shared: shared, transcript: transcript),
                               peerIdentityKey: reveal.identityKey, peerName: reveal.name)
    }

    private var confirm: (key: SymmetricKey, transcript: Data)?

    public func confirmationMessage() -> LinkMessage? {
        guard let confirm else { return nil }
        return .pairConfirm(tag: Transcript.confirmTag(key: confirm.key, transcript: confirm.transcript, initiator: false))
    }

    public func verifyPeerConfirmation(_ tag: Data) -> Bool {
        guard let confirm else { return false }
        return Transcript.isValidConfirmTag(tag, key: confirm.key, transcript: confirm.transcript, initiator: true)
    }
}

// MARK: - Relace mezi důvěryhodnými zařízeními

public struct SessionInit: Equatable, Sendable {
    public var identityKey: Data
    public var ephemeralKey: Data
    public var nonce: Data
    public var signature: Data
    init(identityKey: Data, ephemeralKey: Data, nonce: Data, signature: Data) {
        self.identityKey = identityKey; self.ephemeralKey = ephemeralKey; self.nonce = nonce; self.signature = signature
    }
    init(_ r: inout ByteReader) throws {
        identityKey = try r.blob(); ephemeralKey = try r.blob(); nonce = try r.blob(); signature = try r.blob()
    }
    func write(_ w: inout ByteWriter) { w.blob(identityKey); w.blob(ephemeralKey); w.blob(nonce); w.blob(signature) }

    func signedPayload() -> Data {
        var w = ByteWriter(); w.string("MacBridge-session-init-v1"); w.blob(identityKey); w.blob(ephemeralKey); w.blob(nonce)
        return w.data
    }
}

public typealias SessionAccept = SessionInit

enum SessionTranscript {
    static func hash(_ i: SessionInit, _ r: SessionAccept) -> Data {
        var w = ByteWriter(); w.string("MacBridge-session-v1")
        w.blob(i.identityKey); w.blob(i.ephemeralKey); w.blob(i.nonce)
        w.blob(r.identityKey); w.blob(r.ephemeralKey); w.blob(r.nonce)
        return Data(SHA256.hash(data: w.data))
    }

    static func acceptSignedPayload(_ i: SessionInit, _ r: SessionAccept) -> Data {
        var w = ByteWriter(); w.string("MacBridge-session-accept-v1"); w.raw(hash(i, r))
        return w.data
    }

    static func keys(shared: SharedSecret, transcript: Data) -> (i2r: SymmetricKey, r2i: SymmetricKey) {
        let i2r = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript, sharedInfo: Data("i2r".utf8), outputByteCount: 32)
        let r2i = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript, sharedInfo: Data("r2i".utf8), outputByteCount: 32)
        return (i2r, r2i)
    }
}

private func verify(signature: Data, payload: Data, identityKey: Data) -> Bool {
    guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: identityKey) else { return false }
    return key.isValidSignature(signature, for: payload)
}

/// Ovladač zahajuje relaci; obě strany ověří podpis i to, že protějšek je ve whitelistu.
/// Efemérní X25519 klíče zajišťují dopřednou bezpečnost.
public final class SessionInitiator {
    private let identity: DeviceIdentity
    private let isTrusted: (Data) -> Bool
    private let ephemeral = Curve25519.KeyAgreement.PrivateKey()
    private var sent: SessionInit?

    public init(identity: DeviceIdentity, isTrusted: @escaping (Data) -> Bool) {
        self.identity = identity
        self.isTrusted = isTrusted
    }

    public func start() throws -> LinkMessage {
        var m = SessionInit(identityKey: identity.publicKey, ephemeralKey: ephemeral.publicKey.rawRepresentation,
                            nonce: randomBytes(16), signature: Data())
        m.signature = try identity.signingKey.signature(for: m.signedPayload())
        sent = m
        return .sessionInit(m)
    }

    public func handle(accept: SessionAccept) throws -> SecureChannel {
        guard let sent else { throw SecurityError.unexpectedMessage }
        guard isTrusted(accept.identityKey) else { throw SecurityError.untrustedPeer }
        guard verify(signature: accept.signature, payload: SessionTranscript.acceptSignedPayload(sent, accept),
                     identityKey: accept.identityKey) else { throw SecurityError.badSignature }
        guard let peerEph = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: accept.ephemeralKey) else {
            throw SecurityError.invalidKey
        }
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: peerEph)
        let keys = SessionTranscript.keys(shared: shared, transcript: SessionTranscript.hash(sent, accept))
        self.sent = nil
        return SecureChannel(sendKey: keys.i2r, receiveKey: keys.r2i, peerIdentityKey: accept.identityKey)
    }
}

public enum SessionResponder {
    public static func handle(initMessage m: SessionInit, identity: DeviceIdentity,
                              isTrusted: (Data) -> Bool) throws -> (reply: LinkMessage, channel: SecureChannel) {
        guard isTrusted(m.identityKey) else { throw SecurityError.untrustedPeer }
        guard m.nonce.count == 16,
              verify(signature: m.signature, payload: m.signedPayload(), identityKey: m.identityKey)
        else { throw SecurityError.badSignature }
        guard let peerEph = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: m.ephemeralKey) else {
            throw SecurityError.invalidKey
        }
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        var accept = SessionAccept(identityKey: identity.publicKey, ephemeralKey: ephemeral.publicKey.rawRepresentation,
                                   nonce: randomBytes(16), signature: Data())
        accept.signature = try identity.signingKey.signature(for: SessionTranscript.acceptSignedPayload(m, accept))
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: peerEph)
        let keys = SessionTranscript.keys(shared: shared, transcript: SessionTranscript.hash(m, accept))
        // Přijímač nesmí přijmout vstup, dokud iniciátor neprokáže znalost klíče zprávou `.hello`.
        let channel = SecureChannel(sendKey: keys.r2i, receiveKey: keys.i2r, peerIdentityKey: m.identityKey)
        return (.sessionAccept(accept), channel)
    }
}

/// Šifrovaný kanál ChaCha20-Poly1305 se striktně rostoucím čítačem (ochrana proti přehrání).
public final class SecureChannel {
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sendCounter: UInt64 = 0
    private var lastReceived: UInt64?
    public let peerIdentityKey: Data
    /// Protějšek prokázal znalost klíče (přijata platná zpráva).
    public private(set) var peerConfirmed = false

    init(sendKey: SymmetricKey, receiveKey: SymmetricKey, peerIdentityKey: Data) {
        self.sendKey = sendKey
        self.receiveKey = receiveKey
        self.peerIdentityKey = peerIdentityKey
    }

    private static func nonce(_ counter: UInt64) -> ChaChaPoly.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: counter.bigEndian) { bytes.append(contentsOf: $0) }
        return try! ChaChaPoly.Nonce(data: bytes)
    }

    public func seal(_ message: SecureMessage) throws -> LinkMessage {
        sendCounter += 1
        let counter = sendCounter
        var aad = ByteWriter(); aad.u64(counter)
        let box = try ChaChaPoly.seal(message.encoded(), using: sendKey, nonce: SecureChannel.nonce(counter), authenticating: aad.data)
        return .secure(counter: counter, sealed: box.ciphertext + box.tag)
    }

    public func open(counter: UInt64, sealed: Data) throws -> SecureMessage {
        if let lastReceived, counter <= lastReceived { throw SecurityError.replay }
        guard sealed.count >= 16 else { throw SecurityError.decryptFailed }
        let ct = sealed.prefix(sealed.count - 16)
        let tag = sealed.suffix(16)
        var aad = ByteWriter(); aad.u64(counter)
        let plaintext: Data
        do {
            let box = try ChaChaPoly.SealedBox(nonce: SecureChannel.nonce(counter), ciphertext: ct, tag: tag)
            plaintext = try ChaChaPoly.open(box, using: receiveKey, authenticating: aad.data)
        } catch {
            throw SecurityError.decryptFailed
        }
        lastReceived = counter
        peerConfirmed = true
        return try SecureMessage.decode(plaintext)
    }
}
