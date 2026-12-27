import CoreGraphics
import Foundation

// Režim „Bluetooth klávesnice a myš“: ovladač se přijímači hlásí jako běžné příslušenství (HID over GATT),
// takže přijímač nepotřebuje oprávnění k syntéze událostí. Tady je jen logika nezávislá na Bluetooth.

/// Jak se na přijímači přehrává vstup.
public enum ReceiverInputMode: String, Codable, CaseIterable, Sendable {
    /// Syntetické události (CGEvent) – od macOS 27.3 vyžaduje System & App Protection Override.
    case events
    /// Ovladač jako Bluetooth klávesnice a myš.
    case bluetoothHID

    public var czechName: String {
        switch self {
        case .events: return "Systémové události (na macOS 27.3+ vyžaduje Override)"
        case .bluetoothHID: return "Bluetooth klávesnice a myš (bez Override)"
        }
    }
}

/// Ověřené spojení spárovaného přijímače s jeho identitou v Bluetooth.
public struct HIDBinding: Codable, Equatable, Sendable {
    public var peerKey: Data
    public var centralID: UUID
    public init(peerKey: Data, centralID: UUID) { self.peerKey = peerKey; self.centralID = centralID }
}

/// Vstup zachycený na ovladači, určený pro HID.
public enum HIDInput: Equatable, Sendable {
    case move(dx: Double, dy: Double)
    case button(MouseButtonNumber, down: Bool)
    /// Posun v řádcích; `lines` kladný = kolečko od sebe, `pan` kladný = doprava.
    case scroll(lines: Double, pan: Double)
    case key(keyCode: UInt16, down: Bool)
    case modifiers(keyCode: UInt16, flags: UInt64)
    case releaseAll
}

public enum HIDReport: Equatable, Sendable {
    /// 1 B modifikátory, 1 B rezerva, 6 kláves.
    case keyboard(Data)
    /// Tlačítka, X, Y, kolečko, vodorovný posun.
    case mouse(Data)
}

/// Převod kódů kláves macOS na HID usage (stránka 0x07).
public enum HIDKeymap {
    public static let capsLockKeyCode: UInt16 = 57
    public static let capsLockUsage: UInt8 = 0x39

    public static func usage(_ keyCode: UInt16) -> UInt8? { table[keyCode] }

    /// Bit modifikátoru v HID reportu, příznak skupiny a příznaky konkrétní levé/pravé klávesy v CGEventFlags.
    static func modifier(_ keyCode: UInt16) -> (bit: UInt8, pair: UInt8, group: UInt64, device: UInt64, pairDevices: UInt64)? {
        switch keyCode {
        case 59: return (0x01, 0x11, ModifierBits.control, 0x0001, 0x2001)
        case 62: return (0x10, 0x11, ModifierBits.control, 0x2000, 0x2001)
        case 56: return (0x02, 0x22, ModifierBits.shift, 0x0002, 0x0006)
        case 60: return (0x20, 0x22, ModifierBits.shift, 0x0004, 0x0006)
        case 58: return (0x04, 0x44, ModifierBits.option, 0x0020, 0x0060)
        case 61: return (0x40, 0x44, ModifierBits.option, 0x0040, 0x0060)
        case 55: return (0x08, 0x88, ModifierBits.command, 0x0008, 0x0018)
        case 54: return (0x80, 0x88, ModifierBits.command, 0x0010, 0x0018)
        default: return nil
        }
    }

    private static let table: [UInt16: UInt8] = [
        // písmena (podle fyzické polohy)
        0: 0x04, 11: 0x05, 8: 0x06, 2: 0x07, 14: 0x08, 3: 0x09, 5: 0x0A, 4: 0x0B, 34: 0x0C, 38: 0x0D,
        40: 0x0E, 37: 0x0F, 46: 0x10, 45: 0x11, 31: 0x12, 35: 0x13, 12: 0x14, 15: 0x15, 1: 0x16, 17: 0x17,
        32: 0x18, 9: 0x19, 13: 0x1A, 7: 0x1B, 16: 0x1C, 6: 0x1D,
        // číslice 1–0
        18: 0x1E, 19: 0x1F, 20: 0x20, 21: 0x21, 23: 0x22, 22: 0x23, 26: 0x24, 28: 0x25, 25: 0x26, 29: 0x27,
        // Enter, Esc, Backspace, Tab, mezera
        36: 0x28, 53: 0x29, 51: 0x2A, 48: 0x2B, 49: 0x2C,
        // - = [ ] \ ; ' ` , . /
        27: 0x2D, 24: 0x2E, 33: 0x2F, 30: 0x30, 42: 0x31, 41: 0x33, 39: 0x34, 50: 0x35, 43: 0x36, 47: 0x37, 44: 0x38,
        // klávesa ISO vedle levého Shiftu
        10: 0x64,
        // F1–F12
        122: 0x3A, 120: 0x3B, 99: 0x3C, 118: 0x3D, 96: 0x3E, 97: 0x3F, 98: 0x40, 100: 0x41, 101: 0x42, 109: 0x43, 103: 0x44, 111: 0x45,
        // Help/Insert, Home, PageUp, Delete, End, PageDown, šipky
        114: 0x49, 115: 0x4A, 116: 0x4B, 117: 0x4C, 119: 0x4D, 121: 0x4E, 124: 0x4F, 123: 0x50, 125: 0x51, 126: 0x52,
        // F13–F15
        105: 0x46, 107: 0x47, 113: 0x48,
        // numerická klávesnice
        71: 0x53, 75: 0x54, 67: 0x55, 78: 0x56, 69: 0x57, 76: 0x58, 83: 0x59, 84: 0x5A, 85: 0x5B, 86: 0x5C,
        87: 0x5D, 88: 0x5E, 89: 0x5F, 91: 0x60, 92: 0x61, 82: 0x62, 65: 0x63,
    ]
}

/// Drží stav virtuální klávesnice a myši a skládá z něj HID reporty.
public struct HIDReportBuilder: Sendable {
    private var modifiers: UInt8 = 0
    private var keys: [UInt8] = []
    private var buttons: UInt8 = 0
    private var x = 0.0, y = 0.0, wheel = 0.0, pan = 0.0

    public init() {}

    public var isIdle: Bool { modifiers == 0 && keys.isEmpty && buttons == 0 }

    public mutating func reports(for input: HIDInput) -> [HIDReport] {
        switch input {
        case let .move(dx, dy):
            x += dx; y += dy
            return flushMotion()
        case let .scroll(lines, dx):
            wheel += lines; pan += dx
            return flushMotion()
        case let .button(number, down):
            guard number < HIDDescriptor.mouseButtons else { return [] }
            let bit = UInt8(1) << number
            buttons = down ? buttons | bit : buttons & ~bit
            return [.mouse(Data([buttons, 0, 0, 0, 0]))]
        case let .key(keyCode, down):
            guard let usage = HIDKeymap.usage(keyCode) else { return [] }
            return set(usage, down: down)
        case let .modifiers(keyCode, flags):
            guard let m = HIDKeymap.modifier(keyCode) else { return [] }
            let old = modifiers
            if flags & m.group == 0 {
                modifiers &= ~m.pair
            } else if flags & m.pairDevices != 0, flags & m.device == 0 {
                modifiers &= ~m.bit
            } else {
                modifiers |= m.bit
            }
            return modifiers == old ? [] : [keyboard]
        case .releaseAll:
            self = HIDReportBuilder()
            return [HIDDescriptor.emptyKeyboard, HIDDescriptor.emptyMouse]
        }
    }

    public mutating func set(_ usage: UInt8, down: Bool) -> [HIDReport] {
        if down {
            guard !keys.contains(usage) else { return [] }
            keys.append(usage)
        } else {
            guard let i = keys.firstIndex(of: usage) else { return [] }
            keys.remove(at: i)
        }
        return [keyboard]
    }

    private var keyboard: HIDReport {
        var d = Data([modifiers, 0] + keys.prefix(6))
        d.append(Data(count: 8 - d.count))
        return .keyboard(d)
    }

    /// Celé jednotky se odešlou (po ±127), zlomky počkají na další pohyb.
    private mutating func flushMotion() -> [HIDReport] {
        func take(_ v: inout Double) -> Int { let n = Int(min(max(v, -4000), 4000)); v = abs(v) > 4000 ? 0 : v - Double(n); return n }
        var dx = take(&x), dy = take(&y), w = take(&wheel), h = take(&pan)
        var out: [HIDReport] = []
        while dx != 0 || dy != 0 || w != 0 || h != 0 {
            let part = [dx, dy, w, h].map { min(max($0, -127), 127) }
            dx -= part[0]; dy -= part[1]; w -= part[2]; h -= part[3]
            out.append(.mouse(Data([buttons] + part.map { UInt8(bitPattern: Int8($0)) })))
        }
        return out
    }
}

/// Důkaz, že Bluetooth zařízení, které přijalo klávesnici a myš, je opravdu spárovaný přijímač.
/// Ovladač mu pošle náhodnou řadu pohybů a přijímač přes ověřený šifrovaný kanál hlásí, kam se kurzor hnul.
/// Teprve potom smí zařízení dostat skutečné stisky kláves.
public struct HIDBindingProof: Sendable {
    public enum Action: Equatable, Sendable { case none, move(dx: Double, dy: Double), success, failure }

    public static let steps = 6
    static let counts = 48.0
    static let settle: TimeInterval = 0.3
    static let firstReportTimeout: TimeInterval = 2

    private let bounds: CGRect
    private let startedAt: TimeInterval
    private var cursor: CGPoint?
    private var origin = CGPoint.zero
    private var direction = CGVector.zero
    private var sentAt: TimeInterval?
    private var passed = 0

    public init(bounds: CGRect, now: TimeInterval) { self.bounds = bounds; startedAt = now }

    public mutating func noteCursor(_ p: CGPoint) { cursor = p }

    public mutating func tick<R: RandomNumberGenerator>(now: TimeInterval, using rng: inout R) -> Action {
        guard let cursor else { return now - startedAt > Self.firstReportTimeout ? .failure : .none }
        if let sentAt {
            guard now - sentAt >= Self.settle else { return .none }
            let dx = cursor.x - origin.x, dy = cursor.y - origin.y
            let along = dx * direction.dx + dy * direction.dy
            let across = abs(dx * direction.dy) + abs(dy * direction.dx)
            guard along >= 4, across <= 3 else { return .failure }
            passed += 1
            if passed == Self.steps { return .success }
        }
        origin = cursor
        // Náhodná osa i směr; blízko okraje směrem dovnitř, jinak by se kurzor neměl kam pohnout.
        let margin = 200.0
        let horizontal = Bool.random(using: &rng)
        let (p, lo, hi) = horizontal ? (cursor.x, bounds.minX, bounds.maxX) : (cursor.y, bounds.minY, bounds.maxY)
        let sign: Double = p - lo < margin ? 1 : (hi - p < margin ? -1 : (Bool.random(using: &rng) ? 1 : -1))
        direction = horizontal ? CGVector(dx: sign, dy: 0) : CGVector(dx: 0, dy: sign)
        sentAt = now
        return .move(dx: direction.dx * Self.counts, dy: direction.dy * Self.counts)
    }
}

/// Rozpoznání návratu přes okraj podle skutečné polohy kurzoru, kterou hlásí přijímač.
struct ReportedEdge {
    static let requiredPush = 12.0
    var cursor: CGPoint?
    private var push = 0.0

    init() {}

    /// Vrací bod na ovladači, pokud uživatel tlačí přes sdílenou hranu.
    mutating func returnPoint(dx: Double, dy: Double, local: CGRect, remote: CGRect, placement: Placement, allowed: Bool) -> CGPoint? {
        guard let c = cursor, allowed else { push = 0; return nil }
        let rv = placement.remoteVirtualRect(local: local, remoteSize: remote.size)
        let v = CGPoint(x: rv.minX + (c.x - remote.minX), y: rv.minY + (c.y - remote.minY))
        let atEdge: Bool, outward: Double, point: CGPoint
        switch placement.side {
        case .right: (atEdge, outward, point) = (c.x <= remote.minX + 1, -dx, CGPoint(x: local.maxX - 1, y: v.y))
        case .left: (atEdge, outward, point) = (c.x >= remote.maxX - 2, dx, CGPoint(x: local.minX, y: v.y))
        case .below: (atEdge, outward, point) = (c.y <= remote.minY + 1, -dy, CGPoint(x: v.x, y: local.maxY - 1))
        case .above: (atEdge, outward, point) = (c.y >= remote.maxY - 2, dy, CGPoint(x: v.x, y: local.minY))
        }
        guard atEdge, outward >= 0, local.contains(point) else { push = 0; return nil }
        push += outward
        return push >= Self.requiredPush ? point : nil
    }
}
