import Foundation
import Testing
@testable import MacBridgeCore

@Suite("Přenosový formát a fragmentace")
struct WireTests {
    static let samples: [SecureMessage] = [
        .hello,
        .displayInfo(x: -1920, y: 0, width: 3840, height: 1080, name: "Golden Gate"),
        .receiverState(accepting: true),
        .heartbeat(seq: 42), .heartbeatAck(seq: .max),
        .enter(x: 1, y: 2), .leave,
        .mouseMove(x: 100.5, y: -3, dx: -7, dy: 300),
        .mouseButton(button: 3, down: true, clickState: 2, x: 5, y: 6),
        .scroll(lineDelta1: -1, lineDelta2: 2, pointDelta1: -10, pointDelta2: 20, continuous: true, phase: 1, momentumPhase: 0),
        .key(keyCode: 0x24, down: true, flags: ModifierBits.command | ModifierBits.shift, autorepeat: true),
        .flagsChanged(keyCode: 0x37, flags: ModifierBits.command),
        .releaseAll,
    ]

    @Test(arguments: samples) func secureRoundTrip(_ m: SecureMessage) throws {
        #expect(try SecureMessage.decode(m.encoded()) == m)
    }

    @Test func truncatedFails() {
        let data = SecureMessage.mouseMove(x: 1, y: 2, dx: 3, dy: 4).encoded().dropLast()
        #expect(throws: WireError.truncated) { try SecureMessage.decode(Data(data)) }
        #expect(throws: WireError.unknownKind(0xEE)) { try SecureMessage.decode(Data([0xEE])) }
    }

    @Test func fragmentationRoundTrip() {
        var f = Fragmenter()
        var r = Reassembler()
        let message = Data((0..<1000).map { UInt8($0 % 251) })
        let parts = f.fragments(for: message, maxPacket: 100)
        #expect(parts.count == 11)
        #expect(parts.allSatisfy { $0.count <= 100 })
        var result: Data?
        for p in parts { result = r.accept(p) ?? result }
        #expect(result == message)
        // Krátká zpráva = 1 fragment.
        let small = f.fragments(for: Data([1, 2, 3]), maxPacket: 180)
        #expect(small.count == 1)
        #expect(r.accept(small[0]) == Data([1, 2, 3]))
    }

    @Test func reassemblerDropsBrokenSequences() {
        var f = Fragmenter()
        var r = Reassembler()
        let a = f.fragments(for: Data(repeating: 1, count: 50), maxPacket: 20)
        let b = f.fragments(for: Data(repeating: 2, count: 10), maxPacket: 20)
        #expect(r.accept(a[0]) == nil)
        #expect(r.accept(a[2]) == nil) // chybí index 1 → zahodit
        #expect(r.accept(a[1]) == nil)
        #expect(r.accept(b[0]) == Data(repeating: 2, count: 10))
        #expect(r.accept(Data([1])) == nil)
    }
}

@Suite("Bezpečnost: párování a šifrovaný kanál")
struct SecurityTests {
    @Test func pairingProducesSameCodeOnBothSides() throws {
        let c = DeviceIdentity(), rcv = DeviceIdentity()
        let initiator = PairingInitiator(identity: c, name: "Mac Pro")
        let responder = PairingResponder(identity: rcv, name: "Golden Gate")
        guard case .pairCommit(let commit) = initiator.start() else { Issue.record("commit"); return }
        guard case .pairResponse(let resp) = try responder.handle(commit: commit) else { Issue.record("resp"); return }
        guard case .pairReveal(let reveal) = try initiator.handle(response: resp) else { Issue.record("reveal"); return }
        try responder.handle(reveal: reveal)
        let a = try #require(initiator.result), b = try #require(responder.result)
        #expect(a.code == b.code)
        #expect(a.code.count == 6)
        #expect(a.peerIdentityKey == rcv.publicKey)
        #expect(b.peerIdentityKey == c.publicKey)
        #expect(a.peerName == "Golden Gate")
        #expect(b.peerName == "Mac Pro")
    }

    @Test func onlyExactConfirmationOfOtherSideIsAccepted() throws {
        let i = PairingInitiator(identity: DeviceIdentity(), name: "A")
        let r = PairingResponder(identity: DeviceIdentity(), name: "B")
        #expect(!i.verifyPeerConfirmation(Data(count: 32)) && !r.verifyPeerConfirmation(Data(count: 32))) // před párováním
        guard case .pairCommit(let commit) = i.start(),
              case .pairResponse(let resp) = try r.handle(commit: commit),
              case .pairReveal(let reveal) = try i.handle(response: resp) else { Issue.record("flow"); return }
        try r.handle(reveal: reveal)
        guard case .pairConfirm(let fromI)? = i.confirmationMessage(),
              case .pairConfirm(let fromR)? = r.confirmationMessage() else { Issue.record("confirm"); return }
        #expect(i.verifyPeerConfirmation(fromR) && r.verifyPeerConfirmation(fromI))
        // Vlastní potvrzení odražené zpět, zkrácené, prodloužené, prázdné ani změněné neprojde.
        #expect(!i.verifyPeerConfirmation(fromI) && !r.verifyPeerConfirmation(fromR))
        var changed = fromR
        changed[changed.index(before: changed.endIndex)] ^= 1
        for bad in [changed, Data(fromR.prefix(31)), fromR + Data([0]), Data()] { #expect(!i.verifyPeerConfirmation(bad)) }
    }

    @Test func revealMustMatchCommitment() throws {
        let initiator = PairingInitiator(identity: DeviceIdentity(), name: "A")
        let attacker = PairingInitiator(identity: DeviceIdentity(), name: "M")
        let responder = PairingResponder(identity: DeviceIdentity(), name: "B")
        guard case .pairCommit(let commit) = initiator.start() else { return }
        guard case .pairResponse(let resp) = try responder.handle(commit: commit) else { return }
        _ = attacker.start()
        guard case .pairReveal(let forged) = try attacker.handle(response: resp) else { return }
        #expect(throws: SecurityError.commitmentMismatch) { try responder.handle(reveal: forged) }
    }

    @Test func manInTheMiddleSeesDifferentCodes() throws {
        // Útočník M přeposílá, ale nahrazuje klíče svými → kódy se liší.
        let cId = DeviceIdentity(), rId = DeviceIdentity()
        let c = PairingInitiator(identity: cId, name: "C")
        let r = PairingResponder(identity: rId, name: "R")
        let mToR = PairingInitiator(identity: DeviceIdentity(), name: "C")
        let mToC = PairingResponder(identity: DeviceIdentity(), name: "R")
        guard case .pairCommit(let cCommit) = c.start(),
              case .pairCommit(let mCommit) = mToR.start(),
              case .pairResponse(let rResp) = try r.handle(commit: mCommit),
              case .pairResponse(let mResp) = try mToC.handle(commit: cCommit),
              case .pairReveal(let cReveal) = try c.handle(response: mResp),
              case .pairReveal(let mReveal) = try mToR.handle(response: rResp) else { Issue.record("flow"); return }
        try mToC.handle(reveal: cReveal)
        try r.handle(reveal: mReveal)
        // Kódy na skutečných zařízeních (C vs R) se shodují jen s pravděpodobností 1:1 000 000.
        let codeC = try #require(c.result?.code), codeR = try #require(r.result?.code)
        // (Šance náhodné shody 1e-6 je vlastnost 6místného kódu; test ji akceptuje.)
        #expect(codeC != codeR)
        // Obě strany by jinak důvěřovaly útočníkovi, ne sobě navzájem.
        #expect(c.result?.peerIdentityKey != rId.publicKey)
        #expect(r.result?.peerIdentityKey != cId.publicKey)
    }

    private func establish(trustBoth: Bool = true) throws -> (SecureChannel, SecureChannel) {
        let c = DeviceIdentity(), r = DeviceIdentity()
        let si = SessionInitiator(identity: c, isTrusted: { $0 == r.publicKey })
        guard case .sessionInit(let initMsg) = try si.start() else { throw SecurityError.unexpectedMessage }
        let (reply, rch) = try SessionResponder.handle(initMessage: initMsg, identity: r,
                                                       isTrusted: { trustBoth && $0 == c.publicKey })
        guard case .sessionAccept(let accept) = reply else { throw SecurityError.unexpectedMessage }
        let cch = try si.handle(accept: accept)
        return (cch, rch)
    }

    @Test func sessionEncryptsBothWays() throws {
        let (c, r) = try establish()
        guard case let .secure(n1, s1) = try c.seal(.key(keyCode: 1, down: true, flags: 0, autorepeat: false)) else { return }
        #expect(try r.open(counter: n1, sealed: s1) == .key(keyCode: 1, down: true, flags: 0, autorepeat: false))
        guard case let .secure(n2, s2) = try r.seal(.heartbeatAck(seq: 9)) else { return }
        #expect(try c.open(counter: n2, sealed: s2) == .heartbeatAck(seq: 9))
        #expect(r.peerConfirmed)
    }

    @Test func untrustedInitiatorRejected() {
        #expect(throws: SecurityError.untrustedPeer) { _ = try establish(trustBoth: false) }
    }

    @Test func untrustedResponderRejected() throws {
        let c = DeviceIdentity(), r = DeviceIdentity()
        let si = SessionInitiator(identity: c, isTrusted: { _ in false })
        guard case .sessionInit(let m) = try si.start() else { return }
        let (reply, _) = try SessionResponder.handle(initMessage: m, identity: r, isTrusted: { _ in true })
        guard case .sessionAccept(let a) = reply else { return }
        #expect(throws: SecurityError.untrustedPeer) { _ = try si.handle(accept: a) }
    }

    @Test func forgedInitSignatureRejected() throws {
        let c = DeviceIdentity(), r = DeviceIdentity()
        let si = SessionInitiator(identity: c, isTrusted: { _ in true })
        guard case .sessionInit(var m) = try si.start() else { return }
        m.ephemeralKey = Curve25519Helper.randomAgreementKey()
        #expect(throws: SecurityError.badSignature) {
            _ = try SessionResponder.handle(initMessage: m, identity: r, isTrusted: { _ in true })
        }
    }

    @Test func replayAndTamperRejected() throws {
        let (c, r) = try establish()
        guard case let .secure(n, s) = try c.seal(.leave) else { return }
        _ = try r.open(counter: n, sealed: s)
        #expect(throws: SecurityError.replay) { _ = try r.open(counter: n, sealed: s) }
        guard case let .secure(n2, s2) = try c.seal(.leave) else { return }
        var tampered = s2
        tampered[tampered.startIndex] ^= 0x01
        #expect(throws: SecurityError.decryptFailed) { _ = try r.open(counter: n2, sealed: tampered) }
        // Jiný čítač než ten, se kterým bylo zapečetěno → selže autentizace.
        #expect(throws: SecurityError.decryptFailed) { _ = try r.open(counter: n2 + 5, sealed: s2) }
    }

    @Test func identityFilePersistsWithStrictPermissions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = IdentityFileStore(url: dir.appendingPathComponent("identity.key"))
        let a = try store.loadOrCreate()
        let b = try store.loadOrCreate()
        #expect(a.publicKey == b.publicKey)
        let attrs = try FileManager.default.attributesOfItem(atPath: store.url.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(a.fingerprint.count == 17)
    }
}

import CryptoKit
enum Curve25519Helper {
    static func randomAgreementKey() -> Data { Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation }
}
