import CoreGraphics
import Foundation
import Testing
@testable import MacBridgeCore

// Regresní testy k nálezům nezávislé revize.

@Suite("Návrat na ovladač – úplný úklid (revize #1, #5)")
struct CaptureCleanupTests {
    let local = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    let remote = CGRect(x: 0, y: 0, width: 1920, height: 1080)

    func machine(canEnter: Bool = true) -> CaptureStateMachine {
        var m = CaptureStateMachine(local: local, remote: remote, placement: .default)
        _ = m.setCanEnter(canEnter, reason: "x")
        return m
    }

    @Test func enterProducesDetachAndEnter() {
        var m = machine()
        let (pass, fx) = m.localMouseMoved(to: CGPoint(x: 2559, y: 100), delta: CGVector(dx: 3, dy: 0), buttonsDown: false, flags: 0)
        #expect(!pass)
        #expect(fx == [.detachCursor(park: CGPoint(x: 2559, y: 100)),
                       .send(.enter(x: 0, y: 100)),
                       .modeChanged(remote: true, reason: nil)])
        #expect(m.isRemote)
    }

    /// Hlavní regrese: běžný návrat hranou MUSÍ vrátit připojení kurzoru, warp, .leave i změnu režimu.
    @Test func edgeReturnEmitsFullCleanup() {
        var m = machine()
        _ = m.localMouseMoved(to: CGPoint(x: 2559, y: 100), delta: CGVector(dx: 3, dy: 0), buttonsDown: false, flags: 0)
        let r1 = m.remoteMouseMoved(dx: 20, dy: 5)
        #expect(r1 == [.move(.mouseMove(x: 20, y: 105, dx: 20, dy: 5))])
        let fx = m.remoteMouseMoved(dx: -30, dy: 0)
        #expect(fx == [.send(.leave),
                       .attachCursor(warpTo: CGPoint(x: 2559, y: 105)),
                       .modeChanged(remote: false, reason: nil)])
        #expect(!m.isRemote)
        #expect(!m.router.isRemote)
        // Další návrat (nouze, stop, failback) je bez efektů – úklid proběhne právě jednou.
        let r2 = m.exitToLocal(reason: "nouze", warpTo: nil)
        #expect(r2.isEmpty)
    }

    @Test func emergencyAndFailbackExitAreComplete() {
        var m = machine()
        _ = m.localMouseMoved(to: CGPoint(x: 2559, y: 100), delta: CGVector(dx: 3, dy: 0), buttonsDown: false, flags: 0)
        let r3 = m.exitToLocal(reason: "Nouzový návrat", warpTo: nil)
        #expect(r3
                == [.send(.leave), .attachCursor(warpTo: nil), .modeChanged(remote: false, reason: "Nouzový návrat")])
        // canEnter=false během ovládání = okamžitý úplný návrat.
        _ = m.localMouseMoved(to: CGPoint(x: 2559, y: 100), delta: CGVector(dx: 3, dy: 0), buttonsDown: false, flags: 0)
        let r4 = m.setCanEnter(false, reason: "odpojeno")
        #expect(r4
                == [.send(.leave), .attachCursor(warpTo: nil), .modeChanged(remote: false, reason: "odpojeno")])
        // A bez povolení se nevstoupí.
        let r5 = m.localMouseMoved(to: CGPoint(x: 2559, y: 100), delta: CGVector(dx: 3, dy: 0), buttonsDown: false, flags: 0)
        #expect(r5.passThrough)
    }

    @Test func noCrossingWithModifiersOrButtonsHeld() {
        var m = machine()
        for flags in [ModifierBits.command, ModifierBits.shift, ModifierBits.option, ModifierBits.control, ModifierBits.function] {
            let r = m.localMouseMoved(to: CGPoint(x: 2559, y: 100), delta: CGVector(dx: 3, dy: 0), buttonsDown: false, flags: flags)
            #expect(r.passThrough && r.effects.isEmpty)
        }
        let b = m.localMouseMoved(to: CGPoint(x: 2559, y: 100), delta: CGVector(dx: 3, dy: 0), buttonsDown: true, flags: 0)
        #expect(b.passThrough && b.effects.isEmpty)
        // Caps Lock přechod neblokuje.
        let c = m.localMouseMoved(to: CGPoint(x: 2559, y: 100), delta: CGVector(dx: 3, dy: 0), buttonsDown: false, flags: ModifierBits.capsLock)
        #expect(!c.passThrough)
    }

    @Test func remoteDragAndModifierBlockReturnUntilReleased() {
        var m = machine()
        _ = m.localMouseMoved(to: CGPoint(x: 2559, y: 100), delta: CGVector(dx: 3, dy: 0), buttonsDown: false, flags: 0)
        let r6 = m.remoteButton(0, down: true, clickState: 1)
        #expect(r6 == [.send(.mouseButton(button: 0, down: true, clickState: 1, x: 0, y: 100))])
        // Tažení k hraně ovladače: kurzor zůstane na přijímači.
        let r7 = m.remoteMouseMoved(dx: -50, dy: 0)
        #expect(r7 == [.move(.mouseMove(x: 0, y: 100, dx: -50, dy: 0))])
        #expect(m.isRemote)
        _ = m.remoteButton(0, down: false, clickState: 1)
        // Držený ⌘ na přijímači také blokuje návrat.
        _ = m.remoteInput(.flagsChanged(keyCode: 55, flags: ModifierBits.command))
        let r8 = m.remoteMouseMoved(dx: -50, dy: 0)
        #expect(r8.count == 1)
        #expect(m.isRemote)
        _ = m.remoteInput(.flagsChanged(keyCode: 55, flags: 0))
        let r9 = m.remoteMouseMoved(dx: -50, dy: 0)
        #expect(r9.first == .send(.leave))
        #expect(!m.isRemote)
    }

    /// Integrace: stavový automat ovladače → šifrovaný protokol → přijímač.
    /// Po návratu hranou musí přijímač uvolnit klávesu drženou během ovládání.
    @Test func integratedEdgeReturnReleasesOnReceiver() {
        let h = Harness()
        h.pairAndConnect()
        h.fromReceiver(h.receiver.setAccepting(true))
        var m = machine()
        var cursorAttached = true
        func run(_ fx: [CaptureStateMachine.Effect]) {
            for e in fx {
                switch e {
                case .send(let msg), .move(let msg): h.fromController(h.controller.send(msg))
                case .detachCursor: cursorAttached = false
                case .attachCursor: cursorAttached = true
                case .modeChanged, .hid, .switchRefused: break
                }
            }
        }
        run(m.localMouseMoved(to: CGPoint(x: 2559, y: 300), delta: CGVector(dx: 2, dy: 0), buttonsDown: false, flags: 0).effects)
        #expect(!cursorAttached)
        run(m.remoteInput(.key(keyCode: 0, down: true, flags: 0, autorepeat: false)))
        h.injected = []
        run(m.remoteMouseMoved(dx: -10, dy: 0))
        #expect(cursorAttached)
        #expect(!m.isRemote)
        #expect(h.injected == [.key(keyCode: 0, down: false, flags: 0, autorepeat: false)])
        #expect(h.receiver.heldState.isEmpty)
    }
}

@Suite("Nahrazení relace a uvolnění (revize #2)")
struct SessionReplacementTests {
    @Test func newSessionReleasesHeldInputFromOldOne() {
        let h = Harness()
        h.pairAndConnect()
        h.fromReceiver(h.receiver.setAccepting(true))
        h.fromController(h.controller.send(.key(keyCode: 7, down: true, flags: ModifierBits.shift, autorepeat: false)))
        h.fromController(h.controller.send(.mouseButton(button: 1, down: true, clickState: 1, x: 3, y: 4)))
        h.injected = []
        // Ovladač naváže novou relaci (např. po restartu) bez předchozího odpojení.
        h.fromController(h.controller.beginSession())
        #expect(h.injected == [.mouseButton(button: 1, down: false, clickState: 1, x: 3, y: 4),
                               .key(keyCode: 7, down: false, flags: 0, autorepeat: false),
                               .flagsChanged(keyCode: 0, flags: 0)])
        #expect(h.receiver.hasSession)
    }
}

@Suite("Důvěra až po oboustranném potvrzení (revize #3)")
struct MutualConfirmationTests {
    func trustCount(_ h: Harness) -> (Int, Int) { (h.controllerTrust.trustedPeers.count, h.receiverTrust.trustedPeers.count) }

    @Test func receiverFirstThenController() {
        let h = Harness()
        h.startPairing()
        #expect(h.pairingCodes.count == 2 && h.pairingCodes[0] == h.pairingCodes[1])
        h.fromReceiver(h.receiver.confirmPairing())
        #expect(trustCount(h) == (0, 0))   // nikdo zatím neuložil
        h.fromController(h.controller.confirmPairing())
        #expect(trustCount(h) == (1, 1))
        #expect(h.controller.hasSession && h.receiver.hasSession)
    }

    @Test func controllerFirstThenReceiver() {
        let h = Harness()
        h.startPairing()
        h.fromController(h.controller.confirmPairing())
        #expect(trustCount(h) == (0, 0))
        h.fromReceiver(h.receiver.confirmPairing())
        #expect(trustCount(h) == (1, 1))
        #expect(h.controller.hasSession && h.receiver.hasSession)
    }

    @Test func rejectionAfterLocalConfirmStoresNothing() {
        let h = Harness()
        h.startPairing()
        h.fromController(h.controller.confirmPairing())
        h.fromReceiver(h.receiver.rejectPairing())
        #expect(trustCount(h) == (0, 0))
        #expect(!h.controller.isPairing && !h.receiver.isPairingInProgress)
        #expect(h.controllerEvents.contains { if case .pairingAborted = $0 { return true } else { return false } })
        // Pozdní potvrzení po zrušení nic neudělá.
        h.fromReceiver(h.receiver.confirmPairing())
        #expect(trustCount(h) == (0, 0))
    }

    @Test func timeoutAfterCodeShownClearsBothSides() {
        let h = Harness()
        h.startPairing()
        h.fromReceiver(h.receiver.confirmPairing())
        h.now += SafetyTimings.pairingWindow + 1
        h.fromController(h.controller.tick(now: h.now, isRemote: false))
        h.fromReceiver(h.receiver.tick(now: h.now))
        #expect(!h.controller.isPairing && !h.receiver.isPairingInProgress && !h.receiver.isPairingWindowOpen)
        h.fromController(h.controller.confirmPairing())
        #expect(trustCount(h) == (0, 0))
    }

    @Test func disconnectClearsPending() {
        let h = Harness()
        h.startPairing()
        h.fromController(h.controller.confirmPairing())
        #expect(h.controller.disconnected().contains(.pairingAborted(reason: "Spojení přerušeno během párování.")))
        #expect(h.receiver.disconnected().contains(.pairingAborted(reason: "Spojení přerušeno během párování.")))
        #expect(!h.controller.isPairing && !h.receiver.isPairingInProgress)
        h.fromReceiver(h.receiver.confirmPairing())
        #expect(trustCount(h) == (0, 0))
    }

    @Test func forgedConfirmationIsRejected() {
        let h = Harness()
        h.startPairing()
        let out = h.receiver.handle(.pairConfirm(tag: Data(repeating: 0xAB, count: 32)), now: h.now)
        #expect(out.contains(.pairingAborted(reason: "Neplatné potvrzení párování.")))
        #expect(!h.receiver.isPairingInProgress)
        #expect(trustCount(h) == (0, 0))
    }
}

@Suite("Omezená fronta BLE (revize #4)")
struct OutboxTests {
    @Test func capacityIsAllOrNothing() {
        var o = BoundedOutbox(capacity: 4, maxAge: 1)
        let r10 = o.enqueue([Data([1]), Data([2]), Data([3])], now: 0)
        #expect(r10)
        let r11 = o.enqueue([Data([4]), Data([5])], now: 0)
        #expect(!r11)   // nevejde se celá zpráva → nic
        #expect(o.count == 3)
        #expect(o.first == Data([1]))
        o.removeFirst()
        let r12 = o.enqueue([Data([4]), Data([5])], now: 0)
        #expect(r12)
        #expect(o.count == 4)
        o.clear()
        #expect(o.isEmpty)
    }

    @Test func stallDetection() {
        var o = BoundedOutbox(capacity: 10, maxAge: 1)
        #expect(!o.isStalled(now: 100))
        _ = o.enqueue([Data([1])], now: 100)
        #expect(!o.isStalled(now: 100.9))
        #expect(o.isStalled(now: 101.1))
        o.removeFirst()
        #expect(!o.isStalled(now: 500))
    }
}
