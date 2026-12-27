import CoreGraphics
import Foundation
import Testing
@testable import MacBridgeCore

private struct SeededRNG: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s ^ (s >> 29) }
}

@Suite("HID reporty (0.1.5)")
struct HIDReportTests {
    @Test func keysAndModifiers() {
        var b = HIDReportBuilder()
        #expect(b.reports(for: .modifiers(keyCode: 56, flags: ModifierBits.shift | 0x2)) == [.keyboard(Data([2, 0, 0, 0, 0, 0, 0, 0]))])
        #expect(b.reports(for: .key(keyCode: 0, down: true)) == [.keyboard(Data([2, 0, 4, 0, 0, 0, 0, 0]))])
        #expect(b.reports(for: .key(keyCode: 0, down: true)).isEmpty)
        #expect(b.reports(for: .key(keyCode: 0, down: false)) == [.keyboard(Data([2, 0, 0, 0, 0, 0, 0, 0]))])
        #expect(b.reports(for: .modifiers(keyCode: 56, flags: 0)) == [.keyboard(Data(count: 8))])
        #expect(b.isIdle)
    }

    @Test func leftAndRightModifierAreIndependent() {
        var b = HIDReportBuilder()
        _ = b.reports(for: .modifiers(keyCode: 55, flags: ModifierBits.command | 0x8))
        #expect(b.reports(for: .modifiers(keyCode: 54, flags: ModifierBits.command | 0x18)) == [.keyboard(Data([0x88, 0, 0, 0, 0, 0, 0, 0]))])
        // Pustí se levý, pravý zůstává.
        #expect(b.reports(for: .modifiers(keyCode: 55, flags: ModifierBits.command | 0x10)) == [.keyboard(Data([0x80, 0, 0, 0, 0, 0, 0, 0]))])
    }

    @Test func seventhKeyDoesNotBreakReport() {
        var b = HIDReportBuilder()
        for k: UInt16 in [0, 1, 2, 3, 4, 5, 6] {
            for case let .keyboard(d) in b.reports(for: .key(keyCode: k, down: true)) { #expect(d.count == 8) }
        }
    }

    @Test func motionIsSplitAndFractionsKept() {
        var b = HIDReportBuilder()
        #expect(b.reports(for: .move(dx: 300, dy: -1)) == [
            .mouse(Data([0, 127, 0xFF, 0, 0])), .mouse(Data([0, 127, 0, 0, 0])), .mouse(Data([0, 46, 0, 0, 0]))])
        #expect(b.reports(for: .move(dx: 0.6, dy: 0)).isEmpty)
        #expect(b.reports(for: .move(dx: 0.6, dy: 0)) == [.mouse(Data([0, 1, 0, 0, 0]))])
    }

    @Test func dragKeepsButtonAndReleaseClearsEverything() {
        var b = HIDReportBuilder()
        #expect(b.reports(for: .button(0, down: true)) == [.mouse(Data([1, 0, 0, 0, 0]))])
        #expect(b.reports(for: .move(dx: 5, dy: 0)) == [.mouse(Data([1, 5, 0, 0, 0]))])
        #expect(b.reports(for: .button(5, down: true)).isEmpty) // šesté tlačítko report nemá
        _ = b.reports(for: .key(keyCode: 0, down: true))
        #expect(b.reports(for: .releaseAll) == [.keyboard(Data(count: 8)), .mouse(Data(count: 5))])
        #expect(b.isIdle)
    }

    /// Boční tlačítka MX Master 3 (v CGEvent čísla 3 a 4).
    @Test func sideButtonsAreReported() {
        var b = HIDReportBuilder()
        #expect(b.reports(for: .button(3, down: true)) == [.mouse(Data([0x08, 0, 0, 0, 0]))])
        #expect(b.reports(for: .button(4, down: true)) == [.mouse(Data([0x18, 0, 0, 0, 0]))])
        #expect(b.reports(for: .button(3, down: false)) == [.mouse(Data([0x10, 0, 0, 0, 0]))])
        #expect(!b.isIdle)
    }

    @Test func horizontalScrollUsesItsOwnAxis() {
        var b = HIDReportBuilder()
        #expect(b.reports(for: .scroll(lines: 0, pan: 2)) == [.mouse(Data([0, 0, 0, 0, 2]))])
        #expect(b.reports(for: .scroll(lines: 1, pan: -130)) == [.mouse(Data([0, 0, 0, 1, 0x81])), .mouse(Data([0, 0, 0, 0, 0xFD]))])
        #expect(b.reports(for: .scroll(lines: 0, pan: 0.5)).isEmpty)
        #expect(b.reports(for: .scroll(lines: 0, pan: 0.5)) == [.mouse(Data([0, 0, 0, 0, 1]))])
    }

    /// Projde report mapu a ověří, že reporty mají přesně popsanou délku.
    @Test func reportLengthsMatchDescriptor() {
        let map = [UInt8](HIDDescriptor.reportMap)
        var i = 0, size = 0, count = 0, id = 0, depth = 0, bits: [Int: Int] = [:], usages: Set<Int> = []
        while i < map.count {
            let prefix = map[i], length = [0, 1, 2, 4][Int(prefix & 3)]
            let value = (0..<length).reduce(0) { $0 | Int(map[i + 1 + $1]) << (8 * $1) }
            switch prefix & 0xFC {
            case 0x74: size = value
            case 0x94: count = value
            case 0x84: id = value
            case 0x08: usages.insert(value)
            case 0x80: bits[id, default: 0] += size * count
            case 0xA0: depth += 1
            case 0xC0: depth -= 1
            default: break
            }
            i += 1 + length
        }
        #expect(i == map.count && depth == 0)
        #expect(bits == [1: HIDDescriptor.keyboardReportLength * 8, 2: HIDDescriptor.mouseReportLength * 8])
        #expect(usages.contains(0x0238))
    }

    @Test func keymapHasNoDuplicates() {
        let usages = (UInt16(0)..<128).compactMap(HIDKeymap.usage)
        #expect(Set(usages).count == usages.count)
        #expect(usages.allSatisfy { $0 >= 4 && $0 <= 0x65 }) // rozsah z report mapy
    }
}

@Suite("Přejezd v režimu HID (0.1.5)")
struct HIDCaptureTests {
    func remote(_ placement: Placement = .default) -> CaptureStateMachine {
        var m = CaptureStateMachine(local: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                                    remote: CGRect(x: 0, y: 0, width: 1920, height: 1080), placement: placement)
        _ = m.setUsesHID(true)
        _ = m.setCanEnter(true, reason: "")
        _ = m.localMouseMoved(to: CGPoint(x: 2559, y: 100), delta: CGVector(dx: 3, dy: 0), buttonsDown: false, flags: 0)
        return m
    }

    @Test func returnFollowsReportedCursorNotEstimate() {
        var m = remote()
        #expect(m.isRemote)
        m.noteRemoteCursor(CGPoint(x: 700, y: 300))
        #expect(m.remoteMouseMoved(dx: -5000, dy: 0, raw: CGVector(dx: -20, dy: 0)) == [.hid(.move(dx: -20, dy: 0))])
        #expect(m.isRemote)
        m.noteRemoteCursor(CGPoint(x: 0, y: 300))
        _ = m.remoteMouseMoved(dx: -6, dy: 0)
        #expect(m.isRemote) // pouhý dotyk hrany nestačí
        let e = m.remoteMouseMoved(dx: -7, dy: 0)
        #expect(!m.isRemote)
        #expect(e.first == .hid(.releaseAll))
        #expect(e.contains(.attachCursor(warpTo: CGPoint(x: 2559, y: 300))))
    }

    @Test func noReturnWithoutReportOrWhileDragging() {
        var m = remote()
        _ = m.remoteMouseMoved(dx: -500, dy: 0)
        #expect(m.isRemote)
        m.noteRemoteCursor(CGPoint(x: 0, y: 300))
        #expect(m.remoteButton(0, down: true, clickState: 1) == [.hid(.button(0, down: true))])
        _ = m.remoteMouseMoved(dx: -500, dy: 0)
        #expect(m.isRemote)
        _ = m.remoteButton(0, down: false, clickState: 1)
        _ = m.remoteMouseMoved(dx: -500, dy: 0)
        #expect(!m.isRemote)
    }

    @Test func inputGoesToHIDOnly() {
        var m = remote()
        #expect(m.key(0, down: true, flags: 0, autorepeat: false).effects == [.hid(.key(keyCode: 0, down: true))])
        #expect(m.key(0, down: true, flags: 0, autorepeat: true).effects.isEmpty)
        #expect(m.remoteInput(.flagsChanged(keyCode: 56, flags: ModifierBits.shift)) == [.hid(.modifiers(keyCode: 56, flags: ModifierBits.shift))])
    }

    @Test func bothScrollAxesReachHID() {
        var m = remote()
        // V CGEvent je druhá osa kladná doleva, v HID doprava.
        #expect(m.remoteInput(.scroll(lineDelta1: 1, lineDelta2: 2, pointDelta1: 10, pointDelta2: 20, continuous: false, phase: 0, momentumPhase: 0))
            == [.hid(.scroll(lines: 1, pan: -2))])
        #expect(m.remoteInput(.scroll(lineDelta1: 0, lineDelta2: 0, pointDelta1: 10, pointDelta2: -20, continuous: true, phase: 0, momentumPhase: 0))
            == [.hid(.scroll(lines: 1, pan: 2))])
    }

    @Test func modeChangeReturnsInputFirst() {
        var m = remote()
        #expect(!m.setUsesHID(false).isEmpty)
        #expect(!m.isRemote)
    }
}

@Suite("Ověření Bluetooth přijímače (0.1.5)")
struct HIDProofTests {
    let bounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)

    func run(seed: UInt64, start: CGPoint, react: (CGVector) -> CGVector) -> HIDBindingProof.Action {
        var rng = SeededRNG(s: seed), t = 0.0, c = start
        var p = HIDBindingProof(bounds: bounds, now: t)
        p.noteCursor(c)
        for _ in 0..<200 {
            t += 0.05
            switch p.tick(now: t, using: &rng) {
            case .none: break
            case let .move(dx, dy):
                let d = react(CGVector(dx: dx, dy: dy))
                c.x = min(max(c.x + d.dx, 0), 1919); c.y = min(max(c.y + d.dy, 0), 1079)
                p.noteCursor(c)
            case let end: return end
            }
        }
        return .none
    }

    @Test func realReceiverPassesAnywhereOnScreen() {
        for (i, s) in [CGPoint(x: 0, y: 0), CGPoint(x: 1919, y: 1079), CGPoint(x: 900, y: 500), CGPoint(x: 5, y: 1070)].enumerated() {
            for seed in UInt64(1)...20 {
                #expect(run(seed: seed + UInt64(i) * 100, start: s) { CGVector(dx: $0.dx * 0.5, dy: $0.dy * 0.5) } == .success)
            }
        }
    }

    @Test func foreignDeviceFails() {
        for seed in UInt64(1)...50 {
            #expect(run(seed: seed, start: CGPoint(x: 900, y: 500)) { _ in .zero } == .failure)
            #expect(run(seed: seed, start: CGPoint(x: 900, y: 500)) { _ in CGVector(dx: 20, dy: 0) } != .success)
        }
    }

    @Test func missingReportsTimeOut() {
        var rng = SeededRNG(s: 1)
        var p = HIDBindingProof(bounds: bounds, now: 0)
        #expect(p.tick(now: 1, using: &rng) == .none)
        #expect(p.tick(now: 3, using: &rng) == .failure)
    }
}

@Suite("Protokol a nastavení režimu HID (0.1.5)")
struct HIDProtocolTests {
    func pair(accepting: Bool) -> (ControllerEngine, ReceiverEngine, [EngineOutput]) {
        let cid = DeviceIdentity(), rid = DeviceIdentity()
        let c = ControllerEngine(identity: cid, name: "C") { _ in true }
        let r = ReceiverEngine(identity: rid, name: "R", inputMode: .bluetoothHID) { _ in true }
        _ = r.setAccepting(accepting)
        return (c, r, exchange(c, r, c.beginSession()))
    }

    /// Doručuje zprávy tam a zpět; vrací výstupy ovladače i přijímače bez `.send`.
    @discardableResult func exchange(_ c: ControllerEngine, _ r: ReceiverEngine, _ first: [EngineOutput]) -> [EngineOutput] {
        var toR = first, seen: [EngineOutput] = []
        while !toR.isEmpty {
            var toC: [EngineOutput] = []
            for o in toR { if case .send(let m) = o { toC += r.handle(m, now: 1) } else { seen.append(o) } }
            toR = []
            for o in toC { if case .send(let m) = o { toR += c.handle(m, now: 1) } else { seen.append(o) } }
        }
        return seen
    }

    @Test func receiverAnnouncesHIDAndStaysClosedForOldControllers() {
        let (_, _, seen) = pair(accepting: true)
        let hid = seen.firstIndex(of: .receiverHID(accepting: true))
        let old = seen.firstIndex(of: .receiverAccepting(false))
        #expect(hid != nil && old != nil && hid! < old!)
        #expect(!seen.contains(.receiverAccepting(true)))
    }

    @Test func receiverNeverInjectsInHIDMode() {
        let (c, r, _) = pair(accepting: true)
        let out = exchange(c, r, c.send(.key(keyCode: 0, down: true, flags: 0, autorepeat: false))
            + c.send(.mouseMove(x: 1, y: 1, dx: 1, dy: 1)) + c.send(.enter(x: 5, y: 6)) + c.send(.leave))
        #expect(!out.contains { if case .inject = $0 { return true } else { return false } })
        #expect(out == [.placeCursor(x: 5, y: 6), .watchCursor(false)])
    }

    @Test func cursorIsReportedOnlyWithConsent() {
        let (c, r, _) = pair(accepting: false)
        #expect(r.reportCursor(x: 1, y: 2).isEmpty)
        #expect(exchange(c, r, c.send(.watchCursor(true)) + c.send(.enter(x: 5, y: 6))).isEmpty)
        _ = r.setAccepting(true)
        #expect(r.reportCursor(x: 1, y: 2).count == 1)
    }

    @Test func receiverNeedsNoPermission() {
        #expect(PermissionRequirements.required(for: .receiver, inputMode: .bluetoothHID).isEmpty)
        #expect(PermissionRequirements.required(for: .receiver) == [.postEvents])
        #expect(PermissionRequirements.required(for: .controller, inputMode: .bluetoothHID) == [.accessibility, .inputMonitoring])
    }

    /// Nastavení uložené verzí 0.1.4 se musí načíst včetně spárovaných zařízení.
    @Test func oldSettingsStillLoad() throws {
        let old = #"{"role":"receiver","placement":{"side":"left","offset":12},"lastRemoteSize":{"width":100,"height":50},"trustedPeers":[{"publicKey":"AQI=","name":"Mac","pairedAt":0}]}"#
        var s = try JSONDecoder().decode(BridgeSettings.self, from: Data(old.utf8))
        #expect(s.trustedPeers.count == 1 && s.role == .receiver && s.inputMode == .events && !s.usesHID)
        let key = s.trustedPeers[0].publicKey
        s.inputMode = .bluetoothHID; s.setUsesHID(true, peer: key); s.setBinding(HIDBinding(peerKey: key, centralID: UUID()))
        let again = try JSONDecoder().decode(BridgeSettings.self, from: JSONEncoder().encode(s))
        #expect(again == s && again.usesHID)
        s.forget(key)
        #expect(!s.usesHID && s.hidBindings.isEmpty)
    }
}
