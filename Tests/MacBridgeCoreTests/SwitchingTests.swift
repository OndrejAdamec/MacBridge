import CoreGraphics
import Foundation
import Testing
@testable import MacBridgeCore

@Suite("Zkratka pro přepnutí (0.1.6)")
struct SwitchShortcutTests {
    private let combo = SwitchShortcut.requiredFlags | 0x100
    private let cursor = CGPoint(x: 800, y: 600)

    private func machine(hid: Bool = false, canEnter: Bool = true) -> CaptureStateMachine {
        var m = CaptureStateMachine(local: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                                    remote: CGRect(x: 100, y: 0, width: 1920, height: 1080), placement: .default)
        _ = m.setUsesHID(hid)
        _ = m.setCanEnter(canEnter, reason: "")
        m.setSwitchShortcut(.m)
        return m
    }

    private func press(_ m: inout CaptureStateMachine, _ key: UInt16 = 46, down: Bool = true, flags: UInt64? = nil,
                       autorepeat: Bool = false, buttons: Bool = false) -> [CaptureStateMachine.Effect]? {
        m.shortcutKey(key, down: down, flags: flags ?? combo, autorepeat: autorepeat, cursor: cursor, buttonsDown: buttons)
    }

    private func modifiers(_ m: inout CaptureStateMachine, _ flags: UInt64, buttons: Bool = false) -> [CaptureStateMachine.Effect] {
        m.localModifiersChanged(flags: flags, cursor: cursor, buttonsDown: buttons)
    }

    private func enter(_ m: inout CaptureStateMachine) {
        _ = press(&m); _ = press(&m, down: false); _ = modifiers(&m, 0)
    }

    @Test func entersOnlyAfterAllKeysAreReleased() {
        var m = machine()
        #expect(press(&m) == [])
        #expect(press(&m, autorepeat: true) == [])
        #expect(press(&m, down: false) == [])
        #expect(modifiers(&m, ModifierBits.control).isEmpty)
        #expect(!m.isRemote)
        #expect(modifiers(&m, 0) == [.detachCursor(park: cursor), .send(.enter(x: 1060, y: 540)), .modeChanged(remote: true, reason: nil)])
        #expect(m.isRemote)
    }

    @Test func modifiersMayBeReleasedFirst() {
        var m = machine()
        _ = press(&m)
        #expect(modifiers(&m, 0).isEmpty)
        #expect(press(&m, flags: 0, autorepeat: true) == []) // držené M se nesmí začít psát
        #expect(press(&m, down: false, flags: 0)?.isEmpty == false)
        #expect(m.isRemote)
    }

    @Test func returnIsImmediateAndReleasesEverything() {
        for hid in [false, true] {
            var m = machine(hid: hid); enter(&m)
            _ = m.key(0, down: true, flags: 0, autorepeat: false)
            _ = m.remoteButton(0, down: true, clickState: 1)
            _ = m.remoteInput(.flagsChanged(keyCode: 59, flags: combo))
            let e = press(&m)
            #expect(e == (hid ? [.hid(.releaseAll)] : []) + [.send(.leave), .attachCursor(warpTo: nil), .modeChanged(remote: false, reason: nil)])
            #expect(!m.isRemote && m.remoteKeys.isEmpty && m.remoteButtons.isEmpty)
            // Klávesa držená na přijímači se po návratu nezačne psát tady a puštění zkratky nic nespustí.
            #expect(!m.key(0, down: true, flags: 0, autorepeat: true).passThrough)
            #expect(press(&m, down: false) == [])
            #expect(modifiers(&m, 0).isEmpty)
            #expect(!m.isRemote)
        }
    }

    @Test func shortcutKeyNeverReachesReceiver() {
        var m = machine(hid: true); enter(&m)
        #expect(press(&m, flags: 0) == nil) // samotné M je běžná klávesa
        #expect(m.key(46, down: true, flags: 0, autorepeat: false).effects == [.hid(.key(keyCode: 46, down: true))])
        #expect(press(&m, down: false, flags: 0) == nil)
        _ = m.key(46, down: false, flags: 0, autorepeat: false)
        #expect(press(&m)?.contains(.hid(.key(keyCode: 46, down: true))) == false)
    }

    @Test func emergencyFailbackAndOtherKeysCancelPendingSwitch() {
        for step in 0..<4 {
            var m = machine()
            _ = press(&m); _ = press(&m, down: false)
            switch step {
            case 0: _ = m.exitToLocal(reason: nil, warpTo: nil) // nouzový únik jde vždy tudy
            case 1: _ = m.setCanEnter(false, reason: ""); _ = m.setCanEnter(true, reason: "")
            case 2: #expect(press(&m, 0) == nil)
            default: m.setSwitchShortcut(nil)
            }
            #expect(modifiers(&m, 0).isEmpty)
            #expect(!m.isRemote)
        }
    }

    @Test func refusedWhenReceiverIsNotReadyOrButtonIsHeld() {
        var m = machine(canEnter: false)
        #expect(press(&m) == [.switchRefused])
        _ = press(&m, down: false)
        #expect(modifiers(&m, 0).isEmpty && !m.isRemote)
        m = machine()
        _ = press(&m); _ = press(&m, down: false)
        #expect(modifiers(&m, 0, buttons: true) == [.switchRefused])
        #expect(!m.isRemote)
    }

    @Test func disabledOrDifferentCombinationIsIgnored() {
        var m = machine()
        #expect(press(&m, flags: combo | ModifierBits.shift) == nil)
        #expect(press(&m, flags: ModifierBits.command) == nil)
        #expect(press(&m, 45) == nil)
        m.setSwitchShortcut(nil)
        #expect(press(&m) == nil)
    }

    @Test func lostKeyUpDoesNotBlockNextUse() {
        var m = machine(); enter(&m)
        _ = press(&m) // návrat, uvolnění se ztratí
        #expect(press(&m) == [])
        _ = press(&m, down: false)
        #expect(!modifiers(&m, 0).isEmpty)
        #expect(m.isRemote)
    }

    @Test func edgeReturnStillWorksAfterShortcut() {
        var m = machine(); enter(&m)
        _ = m.remoteMouseMoved(dx: -2000, dy: 0)
        #expect(!m.isRemote)
    }

    @Test func noShortcutCollidesWithEmergencyEscape() {
        for s in SwitchShortcut.allCases {
            #expect(!EmergencyEscape.matches(keyCode: s.keyCode, flags: SwitchShortcut.requiredFlags, isDown: true))
        }
        #expect(Set(SwitchShortcut.allCases.map(\.keyCode)).count == SwitchShortcut.allCases.count)
    }

    @Test func settingsAreOptionalAndPersist() throws {
        var s = BridgeSettings()
        #expect(s.switchShortcut == nil && s.showsSwitchHUD)
        s.switchShortcut = .space; s.showsSwitchHUD = false
        let data = try JSONEncoder().encode(s)
        #expect(try JSONDecoder().decode(BridgeSettings.self, from: data) == s)
        // Neznámá zkratka z jiné verze nesmí zahodit celé nastavení.
        let unknown = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"space\"", with: "\"f19\"")
        let loaded = try JSONDecoder().decode(BridgeSettings.self, from: Data(unknown.utf8))
        #expect(loaded.switchShortcut == nil && !loaded.showsSwitchHUD)
    }
}

@Suite("Ikona stavu (0.1.6)")
struct ControlIndicatorTests {
    @Test func stateIsUnambiguous() {
        func state(_ on: Bool, _ ready: Bool, _ remote: Bool) -> ControlIndicator {
            ControlIndicator(enabled: on, peerReady: ready, remoteActive: remote, side: .left)
        }
        #expect(state(false, true, false) == .idle)
        #expect(state(true, false, false) == .waiting)
        #expect(state(true, true, false) == .ready)
        #expect(state(true, true, true) == .remote(.left))
        let all: [ControlIndicator] = [.idle, .waiting, .ready] + ScreenSide.allCases.map(ControlIndicator.remote)
        #expect(Set(all.map(\.symbolName)).count == all.count)
    }
}
