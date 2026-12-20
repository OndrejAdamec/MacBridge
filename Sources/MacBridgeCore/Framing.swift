import Foundation

/// Rozdělení zpráv do BLE zápisů / notifikací omezených velikostí MTU.
/// Hlavička fragmentu: [messageId: UInt8][index: UInt8][count: UInt8] + data.
public struct Fragmenter {
    public static let headerSize = 3
    private var nextId: UInt8 = 0

    public init() {}

    public mutating func fragments(for message: Data, maxPacket: Int) -> [Data] {
        let chunkSize = max(1, maxPacket - Fragmenter.headerSize)
        let count = max(1, (message.count + chunkSize - 1) / chunkSize)
        precondition(count <= 255, "Zpráva je pro fragmentaci příliš velká")
        let id = nextId
        nextId &+= 1
        var out: [Data] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let start = message.startIndex + i * chunkSize
            let end = min(start + chunkSize, message.endIndex)
            var packet = Data([id, UInt8(i), UInt8(count)])
            if start < end { packet.append(message[start..<end]) }
            out.append(packet)
        }
        return out
    }
}

/// Skládání fragmentů. Pracuje nad spolehlivým uspořádaným kanálem (BLE ATT), takže
/// při nesouladu (nové ID, chybějící index) rozpracovanou zprávu zahodí.
public struct Reassembler {
    private var currentId: UInt8?
    private var expectedCount = 0
    private var parts: [Data] = []
    /// Ochrana před zahlcením pamětí.
    public var maxMessageSize = 16 * 1024

    public init() {}

    public mutating func reset() { currentId = nil; parts = []; expectedCount = 0 }

    /// Vrací kompletní zprávu, jakmile dorazí poslední fragment.
    public mutating func accept(_ packet: Data) -> Data? {
        guard packet.count >= Fragmenter.headerSize else { reset(); return nil }
        let bytes = [UInt8](packet.prefix(Fragmenter.headerSize))
        let (id, index, count) = (bytes[0], Int(bytes[1]), Int(bytes[2]))
        let payload = packet.dropFirst(Fragmenter.headerSize)
        guard count >= 1, index < count else { reset(); return nil }

        if index == 0 {
            currentId = id
            expectedCount = count
            parts = []
        } else if currentId != id || expectedCount != count || parts.count != index {
            reset()
            return nil
        }
        parts.append(Data(payload))
        if parts.reduce(0, { $0 + $1.count }) > maxMessageSize { reset(); return nil }
        if parts.count == expectedCount {
            let full = parts.reduce(into: Data()) { $0.append($1) }
            reset()
            return full
        }
        return nil
    }
}
