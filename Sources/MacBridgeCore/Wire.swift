import Foundation

public enum WireError: Error, Equatable {
    case truncated
    case unknownKind(UInt8)
    case invalidValue
}

public struct ByteWriter {
    public private(set) var data = Data()
    public init() {}
    public mutating func u8(_ v: UInt8) { data.append(v) }
    public mutating func bool(_ v: Bool) { data.append(v ? 1 : 0) }
    public mutating func u16(_ v: UInt16) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    public mutating func i16(_ v: Int16) { u16(UInt16(bitPattern: v)) }
    public mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    public mutating func i32(_ v: Int32) { u32(UInt32(bitPattern: v)) }
    public mutating func u64(_ v: UInt64) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    public mutating func f32(_ v: Float) { u32(v.bitPattern) }
    public mutating func f64(_ v: Double) { u64(v.bitPattern) }
    public mutating func raw(_ d: Data) { data.append(d) }
    /// Data s prefixem délky (UInt16).
    public mutating func blob(_ d: Data) { u16(UInt16(clamping: d.count)); data.append(d.prefix(Int(UInt16.max))) }
    public mutating func string(_ s: String) { blob(Data(s.utf8.prefix(200))) }
}

public struct ByteReader {
    private let data: Data
    private var index: Int
    public init(_ data: Data) { self.data = Data(data); self.index = 0 }
    public var remaining: Int { data.count - index }
    public var isAtEnd: Bool { remaining == 0 }

    public mutating func bytes(_ n: Int) throws -> Data {
        guard n >= 0, remaining >= n else { throw WireError.truncated }
        let out = data.subdata(in: index..<(index + n))
        index += n
        return out
    }
    public mutating func u8() throws -> UInt8 { try bytes(1).first! }
    public mutating func bool() throws -> Bool { try u8() != 0 }
    public mutating func u16() throws -> UInt16 { try bytes(2).reduce(0) { $0 << 8 | UInt16($1) } }
    public mutating func i16() throws -> Int16 { Int16(bitPattern: try u16()) }
    public mutating func u32() throws -> UInt32 { try bytes(4).reduce(0) { $0 << 8 | UInt32($1) } }
    public mutating func i32() throws -> Int32 { Int32(bitPattern: try u32()) }
    public mutating func u64() throws -> UInt64 { try bytes(8).reduce(0) { $0 << 8 | UInt64($1) } }
    public mutating func f32() throws -> Float { Float(bitPattern: try u32()) }
    public mutating func f64() throws -> Double { Double(bitPattern: try u64()) }
    public mutating func blob() throws -> Data { try bytes(Int(try u16())) }
    public mutating func string() throws -> String {
        guard let s = String(data: try blob(), encoding: .utf8) else { throw WireError.invalidValue }
        return s
    }
    public mutating func rest() -> Data { let d = data.subdata(in: index..<data.count); index = data.count; return d }
}

/// Tlačítka myši tak, jak je číslují CGEvent (0 = levé, 1 = pravé, 2 = prostřední, 3+ = ostatní).
public typealias MouseButtonNumber = UInt8

/// Zprávy uvnitř šifrovaného kanálu (po úspěšném spárování a handshaku).
/// Obsahují pouze to, co je nutné pro přehrání vstupu – nic se neukládá ani neloguje.
public enum SecureMessage: Equatable, Sendable {
    /// Potvrzení klíče po handshaku (první zpráva iniciátora).
    case hello
    /// Přijímač → ovladač: ohraničení displejů a název.
    case displayInfo(x: Double, y: Double, width: Double, height: Double, name: String)
    /// Přijímač → ovladač: zda přijímač aktuálně přijímá vstup (uživatel povolil a má oprávnění).
    case receiverState(accepting: Bool)
    case heartbeat(seq: UInt32)
    case heartbeatAck(seq: UInt32)
    /// Ovladač převzal přijímač na dané pozici.
    case enter(x: Float, y: Float)
    /// Ovladač se vrátil k sobě – přijímač má uvolnit vše držené.
    case leave
    case mouseMove(x: Float, y: Float, dx: Int16, dy: Int16)
    case mouseButton(button: MouseButtonNumber, down: Bool, clickState: UInt8, x: Float, y: Float)
    case scroll(lineDelta1: Int16, lineDelta2: Int16, pointDelta1: Int16, pointDelta2: Int16, continuous: Bool, phase: UInt8, momentumPhase: UInt8)
    case key(keyCode: UInt16, down: Bool, flags: UInt64, autorepeat: Bool)
    case flagsChanged(keyCode: UInt16, flags: UInt64)
    /// Uvolnit všechny držené klávesy a tlačítka.
    case releaseAll
    /// Přijímač → ovladač: přijímač používá režim Bluetooth klávesnice a myši; smí se ovládat?
    case hidState(accepting: Bool)
    /// Ovladač → přijímač: hlásit polohu kurzoru.
    case watchCursor(Bool)
    /// Přijímač → ovladač: skutečná poloha kurzoru.
    case cursor(x: Float, y: Float)

    public func encoded() -> Data {
        var w = ByteWriter()
        switch self {
        case .hello: w.u8(0x01)
        case let .displayInfo(x, y, width, height, name):
            w.u8(0x02); w.f64(x); w.f64(y); w.f64(width); w.f64(height); w.string(name)
        case let .receiverState(accepting): w.u8(0x03); w.bool(accepting)
        case let .heartbeat(seq): w.u8(0x04); w.u32(seq)
        case let .heartbeatAck(seq): w.u8(0x05); w.u32(seq)
        case let .enter(x, y): w.u8(0x10); w.f32(x); w.f32(y)
        case .leave: w.u8(0x11)
        case let .mouseMove(x, y, dx, dy): w.u8(0x12); w.f32(x); w.f32(y); w.i16(dx); w.i16(dy)
        case let .mouseButton(button, down, clickState, x, y):
            w.u8(0x13); w.u8(button); w.bool(down); w.u8(clickState); w.f32(x); w.f32(y)
        case let .scroll(l1, l2, p1, p2, continuous, phase, momentum):
            w.u8(0x14); w.i16(l1); w.i16(l2); w.i16(p1); w.i16(p2); w.bool(continuous); w.u8(phase); w.u8(momentum)
        case let .key(keyCode, down, flags, autorepeat):
            w.u8(0x15); w.u16(keyCode); w.bool(down); w.u64(flags); w.bool(autorepeat)
        case let .flagsChanged(keyCode, flags): w.u8(0x16); w.u16(keyCode); w.u64(flags)
        case .releaseAll: w.u8(0x17)
        case let .hidState(accepting): w.u8(0x18); w.bool(accepting)
        case let .watchCursor(on): w.u8(0x19); w.bool(on)
        case let .cursor(x, y): w.u8(0x1A); w.f32(x); w.f32(y)
        }
        return w.data
    }

    public static func decode(_ data: Data) throws -> SecureMessage {
        var r = ByteReader(data)
        let kind = try r.u8()
        switch kind {
        case 0x01: return .hello
        case 0x02: return .displayInfo(x: try r.f64(), y: try r.f64(), width: try r.f64(), height: try r.f64(), name: try r.string())
        case 0x03: return .receiverState(accepting: try r.bool())
        case 0x04: return .heartbeat(seq: try r.u32())
        case 0x05: return .heartbeatAck(seq: try r.u32())
        case 0x10: return .enter(x: try r.f32(), y: try r.f32())
        case 0x11: return .leave
        case 0x12: return .mouseMove(x: try r.f32(), y: try r.f32(), dx: try r.i16(), dy: try r.i16())
        case 0x13: return .mouseButton(button: try r.u8(), down: try r.bool(), clickState: try r.u8(), x: try r.f32(), y: try r.f32())
        case 0x14: return .scroll(lineDelta1: try r.i16(), lineDelta2: try r.i16(), pointDelta1: try r.i16(), pointDelta2: try r.i16(),
                                  continuous: try r.bool(), phase: try r.u8(), momentumPhase: try r.u8())
        case 0x15: return .key(keyCode: try r.u16(), down: try r.bool(), flags: try r.u64(), autorepeat: try r.bool())
        case 0x16: return .flagsChanged(keyCode: try r.u16(), flags: try r.u64())
        case 0x17: return .releaseAll
        case 0x18: return .hidState(accepting: try r.bool())
        case 0x19: return .watchCursor(try r.bool())
        case 0x1A: return .cursor(x: try r.f32(), y: try r.f32())
        default: throw WireError.unknownKind(kind)
        }
    }

    /// Je zpráva vstupní událost (tj. smí se přehrát jen když přijímač přijímá vstup)?
    public var isInputEvent: Bool {
        switch self {
        case .mouseMove, .mouseButton, .scroll, .key, .flagsChanged, .enter: return true
        default: return false
        }
    }
}

/// Vnější zprávy přenášené přes BLE (po složení fragmentů).
public enum LinkMessage: Equatable, Sendable {
    case pairCommit(PairCommit)
    case pairResponse(PairResponse)
    case pairReveal(PairReveal)
    /// Uživatel potvrdil shodu kódu; `tag` = HMAC prokazující znalost klíče z párování.
    case pairConfirm(tag: Data)
    case pairReject(reason: String)
    case sessionInit(SessionInit)
    case sessionAccept(SessionAccept)
    case sessionReject(reason: String)
    /// Šifrovaný rámec: čítač (nonce) + ciphertext + tag.
    case secure(counter: UInt64, sealed: Data)

    public func encoded() -> Data {
        var w = ByteWriter()
        switch self {
        case .pairCommit(let m): w.u8(0x01); m.write(&w)
        case .pairResponse(let m): w.u8(0x02); m.write(&w)
        case .pairReveal(let m): w.u8(0x03); m.write(&w)
        case .pairConfirm(let tag): w.u8(0x04); w.blob(tag)
        case .pairReject(let reason): w.u8(0x05); w.string(reason)
        case .sessionInit(let m): w.u8(0x10); m.write(&w)
        case .sessionAccept(let m): w.u8(0x11); m.write(&w)
        case .sessionReject(let reason): w.u8(0x12); w.string(reason)
        case let .secure(counter, sealed): w.u8(0x20); w.u64(counter); w.raw(sealed)
        }
        return w.data
    }

    public static func decode(_ data: Data) throws -> LinkMessage {
        var r = ByteReader(data)
        let kind = try r.u8()
        switch kind {
        case 0x01: return .pairCommit(try PairCommit(&r))
        case 0x02: return .pairResponse(try PairResponse(&r))
        case 0x03: return .pairReveal(try PairReveal(&r))
        case 0x04: return .pairConfirm(tag: try r.blob())
        case 0x05: return .pairReject(reason: try r.string())
        case 0x10: return .sessionInit(try SessionInit(&r))
        case 0x11: return .sessionAccept(try SessionAccept(&r))
        case 0x12: return .sessionReject(reason: try r.string())
        case 0x20: return .secure(counter: try r.u64(), sealed: r.rest())
        default: throw WireError.unknownKind(kind)
        }
    }
}
