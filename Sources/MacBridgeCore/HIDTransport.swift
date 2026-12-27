import Foundation

/// Popis virtuální klávesnice a myši pro HID over GATT. Délky musí odpovídat report mapě (hlídá test).
public enum HIDDescriptor {
    public static let keyboardReportLength = 8
    /// Tlačítka, X, Y, kolečko, vodorovný posun.
    public static let mouseReportLength = 5
    public static let mouseButtons: UInt8 = 5

    public static let emptyKeyboard = HIDReport.keyboard(Data(count: keyboardReportLength))
    public static let emptyMouse = HIDReport.mouse(Data(count: mouseReportLength))

    public static let reportMap = Data([
        // Klávesnice (report 1): modifikátory, rezerva, 6 kláves; výstup 5 LED
        0x05, 0x01, 0x09, 0x06, 0xA1, 0x01, 0x85, 0x01,
        0x05, 0x07, 0x19, 0xE0, 0x29, 0xE7, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x08, 0x81, 0x02,
        0x75, 0x08, 0x95, 0x01, 0x81, 0x01,
        0x05, 0x07, 0x19, 0x00, 0x29, 0x65, 0x15, 0x00, 0x25, 0x65, 0x75, 0x08, 0x95, 0x06, 0x81, 0x00,
        0x05, 0x08, 0x19, 0x01, 0x29, 0x05, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x05, 0x91, 0x02,
        0x75, 0x03, 0x95, 0x01, 0x91, 0x01,
        0xC0,
        // Myš (report 2): 5 tlačítek + 3 bity výplně
        0x05, 0x01, 0x09, 0x02, 0xA1, 0x01, 0x85, 0x02, 0x09, 0x01, 0xA1, 0x00,
        0x05, 0x09, 0x19, 0x01, 0x29, mouseButtons, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, mouseButtons, 0x81, 0x02,
        0x75, 8 - mouseButtons, 0x95, 0x01, 0x81, 0x01,
        // relativní X, Y a kolečko
        0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x09, 0x38, 0x15, 0x81, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x03, 0x81, 0x06,
        // vodorovný posun: Consumer / AC Pan (0x0238)
        0x05, 0x0C, 0x0A, 0x38, 0x02, 0x15, 0x81, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x01, 0x81, 0x06,
        0xC0, 0xC0,
    ])
}

extension HIDReport {
    /// Sečte dva po sobě jdoucí pohyby myši do jednoho reportu, nebo vrátí nil.
    ///
    /// Report bez pohybu ohlašuje změnu tlačítka, proto se s ničím neslučuje: jinak by se kliknutí nebo
    /// puštění taženého okna posunulo až o následující pohyb.
    func merged(with next: HIDReport) -> HIDReport? {
        guard case .mouse(let a) = self, case .mouse(let b) = next, a.count == b.count, a.first == b.first else { return nil }
        let va = a.dropFirst().map { Int(Int8(bitPattern: $0)) }
        let vb = b.dropFirst().map { Int(Int8(bitPattern: $0)) }
        guard va.contains(where: { $0 != 0 }), vb.contains(where: { $0 != 0 }) else { return nil }
        let sum = zip(va, vb).map { $0 + $1 }
        guard sum.allSatisfy({ (-127...127).contains($0) }) else { return nil }
        return .mouse(Data(a.prefix(1) + sum.map { UInt8(bitPattern: Int8($0)) }))
    }
}

/// Omezená fronta HID reportů. Navazující pohyby se slučují; tlačítka a klávesy si drží pořadí.
/// Při přeplnění nebo zaseknutí ji volající musí zahodit a vrátit vstup lokálně (fail closed),
/// stejně jako u `BoundedOutbox`.
public struct HIDOutbox: Sendable {
    public struct Item: Equatable, Sendable {
        public var report: HIDReport
        public let host: UUID
        /// Kdy vznikla nejstarší část reportu; slučování ho neomlazuje.
        public let enqueued: TimeInterval
    }

    public let capacity: Int
    public let maxAge: TimeInterval
    private var items: [Item] = []

    public init(capacity: Int = 128, maxAge: TimeInterval = 1.0) {
        self.capacity = capacity
        self.maxAge = maxAge
    }

    public var count: Int { items.count }
    public var isEmpty: Bool { items.isEmpty }
    public var first: Item? { items.first }

    /// Vloží všechny reporty, nebo žádný. `false` = přeplnění (fronta zůstane beze změny).
    public mutating func enqueue(_ reports: [HIDReport], to host: UUID, now: TimeInterval) -> Bool {
        var next = items
        for report in reports {
            if let last = next.last, last.host == host, let sum = last.report.merged(with: report) {
                next[next.count - 1].report = sum
            } else {
                next.append(Item(report: report, host: host, enqueued: now))
            }
        }
        guard next.count <= capacity else { return false }
        items = next
        return true
    }

    public mutating func removeFirst() { if !items.isEmpty { items.removeFirst() } }
    public mutating func removeAll(for host: UUID) { items.removeAll { $0.host == host } }
    public mutating func clear() { items = [] }

    public func isStalled(now: TimeInterval) -> Bool {
        guard let oldest = items.first else { return false }
        return now - oldest.enqueued > maxAge
    }
}

/// Zápis do služby přijímače se přijímá jen od ovladače, který je právě aktivní.
public enum WriteGate {
    public static func accepts(sender: UUID, active: UUID?) -> Bool { active.map { $0 == sender } ?? false }
}
