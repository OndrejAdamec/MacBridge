import CoreGraphics
import Foundation
import Testing
@testable import MacBridgeCore

/// Příznaky, které macOS přidává k šipkám při stisku i uvolnění (fn + numerická klávesnice).
private let arrowFlags = ModifierBits.function | ModifierBits.numericPad | 0x100

@Suite("Klávesy při přechodu hranou (0.1.4)")
struct KeyOwnershipTests {
    func machine() -> CaptureStateMachine {
        var m = CaptureStateMachine(local: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                                    remote: CGRect(x: 0, y: 0, width: 1920, height: 1080), placement: .default)
        _ = m.setCanEnter(true, reason: "")
        return m
    }

    func enter(_ m: inout CaptureStateMachine) {
        _ = m.localMouseMoved(to: CGPoint(x: 2559, y: 100), delta: CGVector(dx: 3, dy: 0), buttonsDown: false, flags: 0)
    }

    @Test func arrowKeyDoesNotBlockReturn() {
        var m = machine(); enter(&m)
        _ = m.key(123, down: true, flags: arrowFlags, autorepeat: false)
        _ = m.key(123, down: false, flags: arrowFlags, autorepeat: false)
        _ = m.remoteMouseMoved(dx: -500, dy: 0)
        #expect(!m.isRemote)
    }

    @Test func realFnAndShiftStillBlockReturn() {
        for flag in [ModifierBits.function, ModifierBits.shift] {
            var m = machine(); enter(&m)
            _ = m.remoteInput(.flagsChanged(keyCode: 63, flags: flag))
            _ = m.key(123, down: true, flags: arrowFlags | flag, autorepeat: false)
            _ = m.key(123, down: false, flags: arrowFlags | flag, autorepeat: false)
            _ = m.remoteMouseMoved(dx: -500, dy: 0)
            #expect(m.isRemote)
            _ = m.remoteInput(.flagsChanged(keyCode: 63, flags: 0))
            _ = m.remoteMouseMoved(dx: -500, dy: 0)
            #expect(!m.isRemote)
        }
    }

    @Test func arrowKeyLeavesNothingHeldOnReceiver() {
        var s = HeldInputState()
        _ = s.apply(.key(keyCode: 123, down: true, flags: arrowFlags, autorepeat: false))
        _ = s.apply(.key(keyCode: 123, down: false, flags: arrowFlags, autorepeat: false))
        #expect(s.isEmpty)
    }

    @Test func keyHeldBeforeCrossingStaysLocal() {
        var m = machine()
        let local = m.key(0, down: true, flags: 0, autorepeat: false)
        #expect(local.passThrough)
        enter(&m)
        let again = m.key(0, down: true, flags: 0, autorepeat: true)
        #expect(!again.passThrough && again.effects.isEmpty)
        let up = m.key(0, down: false, flags: 0, autorepeat: false)
        #expect(up.passThrough && up.effects.isEmpty)
        // Nový stisk už patří přijímači, včetně opakování.
        let new = m.key(0, down: true, flags: 0, autorepeat: false)
        let newRepeat = m.key(0, down: true, flags: 0, autorepeat: true)
        #expect(new.effects.count == 1 && newRepeat.effects.count == 1)
    }

    @Test func keyHeldOnReturnDoesNotTypeLocally() {
        var m = machine(); enter(&m)
        _ = m.key(0, down: true, flags: 0, autorepeat: false)
        _ = m.remoteMouseMoved(dx: -500, dy: 0)
        #expect(!m.isRemote)
        let again = m.key(0, down: true, flags: 0, autorepeat: true)
        let up = m.key(0, down: false, flags: 0, autorepeat: false)
        #expect(!again.passThrough && !up.passThrough)
        let new = m.key(0, down: true, flags: 0, autorepeat: false)
        let newRepeat = m.key(0, down: true, flags: 0, autorepeat: true)
        #expect(new.passThrough && newRepeat.passThrough)
    }
}

@Suite("Obnova mrtvého spojení (0.1.4)")
struct ReconnectTests {
    func reconnects(_ events: [EngineOutput]) -> Int {
        events.filter { if case .reconnect = $0 { return true } else { return false } }.count
    }

    @Test func silentSessionReconnectsEvenInLocalMode() {
        let h = Harness(); h.pairAndConnect()
        for _ in 0..<100 { h.now += 0.1; h.fromController(h.controller.tick(now: h.now, isRemote: false)) }
        #expect(reconnects(h.controllerEvents) == 0 && h.controller.hasSession)
        h.dropToReceiver = true
        for _ in 0..<100 { h.now += 0.1; h.fromController(h.controller.tick(now: h.now, isRemote: false)) }
        #expect(reconnects(h.controllerEvents) == 1)
        #expect(!h.controller.hasSession)
        h.dropToReceiver = false
        h.fromController(h.controller.beginSession())
        #expect(h.controller.hasSession)
    }

    @Test func rareTicksDoNotCauseFalseReconnect() {
        let h = Harness(); h.pairAndConnect()
        for _ in 0..<5 { h.now += 20; h.fromController(h.controller.tick(now: h.now, isRemote: false)) }
        #expect(reconnects(h.controllerEvents) == 0)
    }

    @Test func unansweredHandshakeReconnects() {
        let h = Harness(); h.dropToReceiver = true
        h.fromController(h.controller.beginSession())
        for _ in 0..<40 { h.now += 0.1; h.fromController(h.controller.tick(now: h.now, isRemote: false)) }
        #expect(reconnects(h.controllerEvents) == 0)
        for _ in 0..<40 { h.now += 0.1; h.fromController(h.controller.tick(now: h.now, isRemote: false)) }
        #expect(reconnects(h.controllerEvents) == 1)
    }

    @Test func receiverFreesSlotOfUnauthenticatedDevice() {
        let h = Harness()
        h.receiver.connected(now: h.now)
        h.now += 9; h.fromReceiver(h.receiver.tick(now: h.now))
        #expect(reconnects(h.receiverEvents) == 0)
        h.now += 2; h.fromReceiver(h.receiver.tick(now: h.now))
        #expect(reconnects(h.receiverEvents) == 1)
    }

    @Test func receiverKeepsPairingAndLiveSession() {
        let h = Harness()
        h.receiver.connected(now: h.now)
        h.startPairing()
        for _ in 0..<60 { h.now += 1; h.fromReceiver(h.receiver.tick(now: h.now)) }
        #expect(reconnects(h.receiverEvents) == 0)
        h.fromReceiver(h.receiver.confirmPairing())
        h.fromController(h.controller.confirmPairing())
        for _ in 0..<60 { h.now += 1; h.fromController(h.controller.tick(now: h.now, isRemote: false)); h.fromReceiver(h.receiver.tick(now: h.now)) }
        #expect(reconnects(h.receiverEvents) == 0 && h.receiver.hasSession)
        for _ in 0..<35 { h.now += 1; h.fromReceiver(h.receiver.tick(now: h.now)) }
        #expect(reconnects(h.receiverEvents) == 1)
    }

    /// Stejný ovladač se vrátí po tichu, aniž přijímač zaznamenal odpojení: tick mezi zahájením
    /// relace a zprávou hello ho nesmí odmítnout podle staré lhůty.
    @Test func reauthenticationAfterSilenceRestartsDeadline() {
        let h = Harness()
        h.receiver.connected(now: h.now)
        h.pairAndConnect()
        for _ in 0..<15 { h.now += 1; h.fromReceiver(h.receiver.tick(now: h.now)) }
        for o in h.controller.beginSession() {
            if case .send(let m) = o { _ = h.receiver.handle(m, now: h.now) }
        }
        #expect(!h.receiver.hasSession)
        #expect(reconnects(h.receiver.tick(now: h.now)) == 0)
        // Nedokončené ověření ale místo dál blokovat nesmí.
        h.now += 11
        #expect(reconnects(h.receiver.tick(now: h.now)) == 1)
    }

    @Test func pairingConnectRetriesTwiceThenStops() {
        var r = PairingConnectRetry(now: 100)
        let results = (0..<3).map { _ in r.shouldRetryAfterFailure(now: 105) }
        #expect(results == [true, true, false])
    }

    @Test func pairingConnectStopsAfterTimeLimit() {
        var r = PairingConnectRetry(now: 100)
        #expect(!r.isExpired(now: 130))
        #expect(r.isExpired(now: 141))
        let retry = r.shouldRetryAfterFailure(now: 141)
        #expect(!retry)
    }
}
