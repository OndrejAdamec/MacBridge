import Foundation
import Testing
@testable import MacBridgeCore

/// Propojí ControllerEngine a ReceiverEngine v paměti (simulace BLE) přes fragmentaci.
final class Harness {
    var controllerTrust = BridgeSettings()
    var receiverTrust = BridgeSettings()
    let cId = DeviceIdentity(), rId = DeviceIdentity()
    lazy var controller = ControllerEngine(identity: cId, name: "Mac Pro") { [unowned self] in self.controllerTrust.isTrusted($0) }
    lazy var receiver = ReceiverEngine(identity: rId, name: "Golden Gate") { [unowned self] in self.receiverTrust.isTrusted($0) }
    var now: TimeInterval = 1000
    var injected: [SecureMessage] = []
    var controllerEvents: [EngineOutput] = []
    var receiverEvents: [EngineOutput] = []
    var dropToReceiver = false
    private var fragC = Fragmenter(), fragR = Fragmenter()
    private var reasmC = Reassembler(), reasmR = Reassembler()

    func fromController(_ outs: [EngineOutput]) {
        for o in outs {
            controllerEvents.append(o)
            switch o {
            case .send(let m):
                guard !dropToReceiver else { continue }
                for p in fragC.fragments(for: m.encoded(), maxPacket: 64) {
                    if let full = reasmR.accept(p), let msg = try? LinkMessage.decode(full) {
                        fromReceiver(receiver.handle(msg, now: now))
                    }
                }
            case .trust(let peer): controllerTrust.trust(peer)
            default: break
            }
        }
    }

    func fromReceiver(_ outs: [EngineOutput]) {
        for o in outs {
            receiverEvents.append(o)
            switch o {
            case .send(let m):
                for p in fragR.fragments(for: m.encoded(), maxPacket: 64) {
                    if let full = reasmC.accept(p), let msg = try? LinkMessage.decode(full) {
                        fromController(controller.handle(msg, now: now))
                    }
                }
            case .inject(let m): injected.append(m)
            case .trust(let peer): receiverTrust.trust(peer)
            default: break
            }
        }
    }

    var pairingCodes: [String] {
        (controllerEvents + receiverEvents).compactMap { if case .pairingCode(let c, _) = $0 { return c } else { return nil } }
    }

    func startPairing() {
        receiver.openPairingWindow(now: now)
        fromController(controller.beginPairing(now: now))
    }

    func pairAndConnect() {
        receiver.openPairingWindow(now: now)
        fromController(controller.beginPairing(now: now))
        fromReceiver(receiver.confirmPairing())
        fromController(controller.confirmPairing())
    }
}

@Suite("Protokol ovladač ↔ přijímač")
struct EngineTests {
    @Test func fullPairingAndSessionFlow() {
        let h = Harness()
        h.fromReceiver(h.receiver.setDisplay(x: 0, y: 0, width: 1920, height: 1080))
        h.pairAndConnect()
        let codes = (h.controllerEvents + h.receiverEvents).compactMap { o -> String? in
            if case .pairingCode(let c, _) = o { return c } else { return nil }
        }
        #expect(codes.count == 2 && codes[0] == codes[1])
        #expect(h.controllerTrust.isTrusted(h.rId.publicKey))
        #expect(h.receiverTrust.isTrusted(h.cId.publicKey))
        #expect(h.controller.hasSession)
        #expect(h.receiver.hasSession)
        #expect(h.controllerEvents.contains(.remoteDisplay(x: 0, y: 0, width: 1920, height: 1080, name: "Golden Gate")))
        #expect(h.controllerEvents.contains(.receiverAccepting(false)))
    }

    @Test func pairingRefusedWithoutWindow() {
        let h = Harness()
        h.fromController(h.controller.beginPairing(now: h.now))
        #expect(h.controllerEvents.contains(.pairingAborted(reason: "Na přijímači není povoleno párování.")))
        #expect(h.controllerTrust.trustedPeers.isEmpty && h.receiverTrust.trustedPeers.isEmpty)
    }

    @Test func untrustedControllerCannotStartSession() {
        let h = Harness()
        h.controllerTrust.trust(TrustedPeer(publicKey: h.rId.publicKey, name: "R")) // jen jednostranně
        h.fromController(h.controller.beginSession())
        #expect(!h.receiver.hasSession)
        #expect(h.receiverEvents.contains(.disconnect(reason: "Nedůvěryhodné zařízení")))
    }

    @Test func inputOnlyInjectedWhenAccepting() {
        let h = Harness()
        h.pairAndConnect()
        h.fromController(h.controller.send(.key(keyCode: 0, down: true, flags: 0, autorepeat: false)))
        #expect(h.injected.isEmpty)
        h.fromReceiver(h.receiver.setAccepting(true))
        #expect(h.controllerEvents.contains(.receiverAccepting(true)))
        h.fromController(h.controller.send(.key(keyCode: 0, down: true, flags: 0, autorepeat: false)))
        h.fromController(h.controller.send(.key(keyCode: 0, down: false, flags: 0, autorepeat: false)))
        #expect(h.injected == [.key(keyCode: 0, down: true, flags: 0, autorepeat: false),
                               .key(keyCode: 0, down: false, flags: 0, autorepeat: false)])
    }

    @Test func receiverReleasesHeldKeysOnSilenceAndDisconnect() {
        let h = Harness()
        h.pairAndConnect()
        h.fromReceiver(h.receiver.setAccepting(true))
        h.fromController(h.controller.send(.flagsChanged(keyCode: 0x37, flags: ModifierBits.command)))
        h.fromController(h.controller.send(.key(keyCode: 8, down: true, flags: ModifierBits.command, autorepeat: false)))
        h.fromController(h.controller.send(.mouseButton(button: 0, down: true, clickState: 1, x: 10, y: 20)))
        h.injected = []
        h.now += 0.5
        h.fromReceiver(h.receiver.tick(now: h.now))
        #expect(h.injected.isEmpty)
        h.now += 1.0
        h.fromReceiver(h.receiver.tick(now: h.now))
        #expect(h.injected == [
            .mouseButton(button: 0, down: false, clickState: 1, x: 10, y: 20),
            .key(keyCode: 8, down: false, flags: 0, autorepeat: false),
            .flagsChanged(keyCode: 0, flags: 0),
        ])
        #expect(h.receiver.heldState.isEmpty)
        // Odpojení bez drženého vstupu nic nepřehrává.
        h.injected = []
        h.fromReceiver(h.receiver.disconnected())
        #expect(h.injected.isEmpty)
    }

    @Test func leaveAndDisableAcceptingReleaseImmediately() {
        let h = Harness()
        h.pairAndConnect()
        h.fromReceiver(h.receiver.setAccepting(true))
        h.fromController(h.controller.send(.key(keyCode: 3, down: true, flags: 0, autorepeat: false)))
        h.injected = []
        h.fromController(h.controller.send(.leave))
        #expect(h.injected == [.key(keyCode: 3, down: false, flags: 0, autorepeat: false)])
        h.fromController(h.controller.send(.key(keyCode: 4, down: true, flags: 0, autorepeat: false)))
        h.injected = []
        h.fromReceiver(h.receiver.setAccepting(false))
        #expect(h.injected == [.key(keyCode: 4, down: false, flags: 0, autorepeat: false)])
    }

    @Test func controllerFailsBackWhenReceiverSilent() {
        let h = Harness()
        h.pairAndConnect()
        h.controllerEvents = []
        // Heartbeaty dochází a jsou potvrzovány → žádný failback.
        for _ in 0..<10 { h.now += 0.3; h.fromController(h.controller.tick(now: h.now, isRemote: true)) }
        #expect(!h.controllerEvents.contains { if case .failback = $0 { return true } else { return false } })
        // Přijímač přestane odpovídat.
        h.dropToReceiver = true
        h.now += 1.0
        h.fromController(h.controller.tick(now: h.now, isRemote: true))
        #expect(!h.controllerEvents.contains(.failback(reason: "Přijímač neodpovídá.")))
        h.now += 0.6
        h.fromController(h.controller.tick(now: h.now, isRemote: true))
        #expect(h.controllerEvents.contains(.failback(reason: "Přijímač neodpovídá.")))
        #expect(h.controller.disconnected().contains(.failback(reason: "Bluetooth spojení přerušeno.")))
    }

    @Test func pairingWindowExpires() {
        let h = Harness()
        h.receiver.openPairingWindow(now: h.now)
        h.now += SafetyTimings.pairingWindow + 1
        h.fromReceiver(h.receiver.tick(now: h.now))
        #expect(!h.receiver.isPairingWindowOpen)
        h.fromController(h.controller.beginPairing(now: h.now))
        #expect(h.controllerTrust.trustedPeers.isEmpty)
    }
}

@Suite("Bezpečnostní pomůcky")
struct SafetyTests {
    @Test func heldStateFiltersUnknownReleases() {
        var s = HeldInputState()
        let r1 = s.apply(.key(keyCode: 5, down: false, flags: 0, autorepeat: false))
        let r2 = s.apply(.key(keyCode: 5, down: true, flags: 0, autorepeat: false))
        let r3 = s.apply(.key(keyCode: 5, down: true, flags: 0, autorepeat: true))
        let r4 = s.apply(.key(keyCode: 5, down: false, flags: 0, autorepeat: false))
        let r5 = s.apply(.mouseButton(button: 1, down: false, clickState: 1, x: 0, y: 0))
        #expect([r1, r2, r3, r4, r5] == [false, true, true, true, false])
        #expect(s.isEmpty)
    }

    @Test func capsLockIsNotReleased() {
        var s = HeldInputState()
        _ = s.apply(.flagsChanged(keyCode: 57, flags: ModifierBits.capsLock))
        #expect(s.isEmpty)
        #expect(s.releaseMessages(x: 0, y: 0).isEmpty)
        _ = s.apply(.flagsChanged(keyCode: 56, flags: ModifierBits.capsLock | ModifierBits.shift))
        #expect(s.releaseMessages(x: 0, y: 0) == [.flagsChanged(keyCode: 0, flags: ModifierBits.capsLock)])
        s.reset()
        #expect(s.flags == ModifierBits.capsLock)
    }

    @Test func emergencyEscape() {
        let all = ModifierBits.control | ModifierBits.option | ModifierBits.command
        #expect(EmergencyEscape.matches(keyCode: 53, flags: all, isDown: true))
        #expect(EmergencyEscape.matches(keyCode: 53, flags: all | ModifierBits.shift, isDown: true))
        #expect(!EmergencyEscape.matches(keyCode: 53, flags: all, isDown: false))
        #expect(!EmergencyEscape.matches(keyCode: 53, flags: ModifierBits.command | ModifierBits.option, isDown: true))
        #expect(!EmergencyEscape.matches(keyCode: 12, flags: all, isDown: true))
    }

    @Test func watchdog() {
        var w = LinkWatchdog(timeout: 1)
        #expect(!w.isExpired(at: 100))
        w.noteActivity(at: 100)
        #expect(!w.isExpired(at: 101))
        #expect(w.isExpired(at: 101.01))
        w.reset()
        #expect(!w.isExpired(at: 500))
    }

    @Test func settingsPersistence() throws {
        let suite = "MacBridgeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        #expect(store.load() == BridgeSettings())
        var s = BridgeSettings()
        s.role = .receiver
        s.placement = Placement(side: .above, offset: -123.5)
        s.trust(TrustedPeer(publicKey: Data(repeating: 7, count: 32), name: "Mac Pro", pairedAt: Date(timeIntervalSince1970: 1)))
        s.trust(TrustedPeer(publicKey: Data(repeating: 7, count: 32), name: "Mac Pro 2", pairedAt: Date(timeIntervalSince1970: 2)))
        store.save(s)
        let loaded = store.load()
        #expect(loaded == s)
        #expect(loaded.trustedPeers.count == 1)
        var f = loaded
        f.forget(Data(repeating: 7, count: 32))
        #expect(!f.isTrusted(Data(repeating: 7, count: 32)))
    }
}
