import CoreGraphics
import Foundation
import MacBridgeCore

/// Přehrávání vstupu na přijímači pomocí CGEvent. Nic neloguje ani neukládá.
final class InputInjector {
    private let source = CGEventSource(stateID: .privateState)
    private var buttonsDown: Set<UInt8> = []
    private var position = CGPoint.zero
    private var flags: UInt64 = 0

    init() {
        // Bez potlačení lokálního vstupu – uživatel přijímače může vždy převzít vlastní myš.
        source?.localEventsSuppressionInterval = 0
    }

    func inject(_ message: SecureMessage) {
        switch message {
        case let .enter(x, y):
            position = CGPoint(x: CGFloat(x), y: CGFloat(y))
            CGWarpMouseCursorPosition(position)
            postMouse(.mouseMoved, button: .left, dx: 0, dy: 0)
        case let .mouseMove(x, y, dx, dy):
            position = CGPoint(x: CGFloat(x), y: CGFloat(y))
            let (type, button): (CGEventType, CGMouseButton)
            if buttonsDown.contains(0) { (type, button) = (.leftMouseDragged, .left) }
            else if buttonsDown.contains(1) { (type, button) = (.rightMouseDragged, .right) }
            else if let other = buttonsDown.first { (type, button) = (.otherMouseDragged, CGMouseButton(rawValue: UInt32(other)) ?? .center) }
            else { (type, button) = (.mouseMoved, .left) }
            postMouse(type, button: button, dx: Int64(dx), dy: Int64(dy))
        case let .mouseButton(buttonNumber, down, clickState, x, y):
            position = CGPoint(x: CGFloat(x), y: CGFloat(y))
            if down { buttonsDown.insert(buttonNumber) } else { buttonsDown.remove(buttonNumber) }
            let type: CGEventType
            let button: CGMouseButton
            switch buttonNumber {
            case 0: type = down ? .leftMouseDown : .leftMouseUp; button = .left
            case 1: type = down ? .rightMouseDown : .rightMouseUp; button = .right
            default: type = down ? .otherMouseDown : .otherMouseUp; button = CGMouseButton(rawValue: UInt32(buttonNumber)) ?? .center
            }
            guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: position, mouseButton: button) else { return }
            e.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
            e.setIntegerValueField(.mouseEventButtonNumber, value: Int64(buttonNumber))
            e.flags = CGEventFlags(rawValue: flags)
            e.post(tap: .cghidEventTap)
        case let .scroll(l1, l2, p1, p2, continuous, phase, momentum):
            let e: CGEvent?
            if continuous {
                e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: Int32(p1), wheel2: Int32(p2), wheel3: 0)
                e?.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                e?.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase))
                e?.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum))
            } else {
                e = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: Int32(l1), wheel2: Int32(l2), wheel3: 0)
            }
            e?.location = position
            e?.flags = CGEventFlags(rawValue: flags)
            e?.post(tap: .cghidEventTap)
        case let .key(keyCode, down, newFlags, autorepeat):
            flags = ModifierBits.heldAfterKey(flags: newFlags, previous: flags)
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: down) else { return }
            e.flags = CGEventFlags(rawValue: newFlags)
            if autorepeat { e.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
            e.post(tap: .cghidEventTap)
        case let .flagsChanged(keyCode, newFlags):
            flags = newFlags
            // keyCode 0 = „neurčeno“ (uvolnění všech modifikátorů) → použij kód levého Shiftu.
            let code = keyCode == 0 ? CGKeyCode(56) : CGKeyCode(keyCode)
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true) else { return }
            e.type = .flagsChanged
            e.flags = CGEventFlags(rawValue: newFlags)
            e.post(tap: .cghidEventTap)
        default:
            break
        }
    }

    private func postMouse(_ type: CGEventType, button: CGMouseButton, dx: Int64, dy: Int64) {
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: position, mouseButton: button) else { return }
        e.setIntegerValueField(.mouseEventDeltaX, value: dx)
        e.setIntegerValueField(.mouseEventDeltaY, value: dy)
        e.flags = CGEventFlags(rawValue: flags)
        e.post(tap: .cghidEventTap)
    }
}
