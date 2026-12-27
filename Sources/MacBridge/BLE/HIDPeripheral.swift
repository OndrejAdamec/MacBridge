import CoreBluetooth
import Foundation
import MacBridgeCore

/// Ovladač jako Bluetooth klávesnice a myš (HID over GATT). Sám nerozhoduje, komu se smí posílat vstup –
/// to dělá `ControllerService` po ověření přijímače. Všechno běží na předané frontě.
final class HIDPeripheral: NSObject, CBPeripheralManagerDelegate {
    static let advertisedName = "MacBridge HID"

    /// Systémová UUID v plném tvaru – krátký tvar CoreBluetooth u služby HID odmítne.
    private static func sig(_ short: String) -> CBUUID { CBUUID(string: "0000\(short)-0000-1000-8000-00805F9B34FB") }

    private static let reportMap = Data([
        // Klávesnice (report 1): modifikátory, rezerva, 6 kláves; výstup 5 LED
        0x05, 0x01, 0x09, 0x06, 0xA1, 0x01, 0x85, 0x01,
        0x05, 0x07, 0x19, 0xE0, 0x29, 0xE7, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x08, 0x81, 0x02,
        0x75, 0x08, 0x95, 0x01, 0x81, 0x01,
        0x05, 0x07, 0x19, 0x00, 0x29, 0x65, 0x15, 0x00, 0x25, 0x65, 0x75, 0x08, 0x95, 0x06, 0x81, 0x00,
        0x05, 0x08, 0x19, 0x01, 0x29, 0x05, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x05, 0x91, 0x02,
        0x75, 0x03, 0x95, 0x01, 0x91, 0x01,
        0xC0,
        // Myš (report 2): 3 tlačítka, relativní X a Y, kolečko
        0x05, 0x01, 0x09, 0x02, 0xA1, 0x01, 0x85, 0x02, 0x09, 0x01, 0xA1, 0x00,
        0x05, 0x09, 0x19, 0x01, 0x29, 0x03, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x03, 0x81, 0x02,
        0x75, 0x05, 0x95, 0x01, 0x81, 0x01,
        0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x09, 0x38, 0x15, 0x81, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x03, 0x81, 0x06,
        0xC0, 0xC0,
    ])

    private struct Host { let central: CBCentral; var keyboard = false; var mouse = false }

    private let queue: DispatchQueue
    private var manager: CBPeripheralManager!
    private var pending: [CBMutableService] = []
    private var keyboard: CBMutableCharacteristic?
    private var mouse: CBMutableCharacteristic?
    private var hosts: [UUID: Host] = [:]
    private var outbox: [(report: HIDReport, host: UUID, at: TimeInterval)] = []
    private var published = false
    private var advertising = false

    /// Služby jsou zaregistrované.
    var onPublished: (() -> Void)?
    var onError: ((String) -> Void)?

    init(queue: DispatchQueue) { self.queue = queue; super.init() }

    func start() { manager = CBPeripheralManager(delegate: self, queue: queue) }

    func stop() {
        manager?.stopAdvertising()
        manager?.removeAllServices()
        manager?.delegate = nil
        manager = nil
        hosts = [:]; outbox = []; published = false; advertising = false
    }

    /// Zařízení, která přijala klávesnici i myš.
    var readyHosts: [UUID] { hosts.filter { $0.value.keyboard && $0.value.mouse }.map(\.key).sorted { $0.uuidString < $1.uuidString } }
    var backlog: Int { outbox.count }

    func isStalled(now: TimeInterval) -> Bool { outbox.first.map { now - $0.at > 1 } ?? false }

    func setAdvertising(_ on: Bool) {
        guard let manager, published, manager.state == .poweredOn, advertising != on else { return }
        advertising = on
        if on {
            manager.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [CBUUID(string: "1812")],
                                      CBAdvertisementDataLocalNameKey: Self.advertisedName])
        } else {
            manager.stopAdvertising()
        }
    }

    func send(_ reports: [HIDReport], to host: UUID, now: TimeInterval) {
        guard hosts[host] != nil else { return }
        outbox += reports.map { ($0, host, now) }
        drain()
    }

    func discardPending() { outbox = [] }

    private func drain() {
        guard let manager, let keyboard, let mouse else { return }
        while let next = outbox.first {
            if let central = hosts[next.host]?.central {
                let ok: Bool
                switch next.report {
                case .keyboard(let d): ok = manager.updateValue(d, for: keyboard, onSubscribedCentrals: [central])
                case .mouse(let d): ok = manager.updateValue(d, for: mouse, onSubscribedCentrals: [central])
                }
                guard ok else { return } // pokračuje v peripheralManagerIsReady
            }
            outbox.removeFirst()
        }
    }

    // MARK: GATT

    private func characteristic(_ id: String, _ p: CBCharacteristicProperties, _ perm: CBAttributePermissions,
                                _ value: Data? = nil, reference: [UInt8]? = nil) -> CBMutableCharacteristic {
        let c = CBMutableCharacteristic(type: Self.sig(id), properties: p, value: value, permissions: perm)
        if let reference { c.descriptors = [CBMutableDescriptor(type: Self.sig("2908"), value: Data(reference))] }
        return c
    }

    private func publish() {
        let kb = characteristic("2A4D", [.read, .notifyEncryptionRequired], .readEncryptionRequired, reference: [1, 1])
        let ms = characteristic("2A4D", [.read, .notifyEncryptionRequired], .readEncryptionRequired, reference: [2, 1])
        let leds = characteristic("2A4D", [.read, .write, .writeWithoutResponse], [.readEncryptionRequired, .writeEncryptionRequired],
                                  reference: [1, 2])
        keyboard = kb; mouse = ms
        let hid = CBMutableService(type: Self.sig("1812"), primary: true)
        hid.characteristics = [
            characteristic("2A4A", .read, .readEncryptionRequired, Data([0x11, 0x01, 0x00, 0x02])),
            characteristic("2A4B", .read, .readEncryptionRequired, Self.reportMap),
            characteristic("2A4C", .writeWithoutResponse, .writeEncryptionRequired),
            characteristic("2A4E", [.read, .writeWithoutResponse], [.readEncryptionRequired, .writeEncryptionRequired]),
            kb, leds, ms,
        ]
        let info = CBMutableService(type: Self.sig("180A"), primary: true)
        info.characteristics = [
            characteristic("2A29", .read, .readable, Data("MacBridge".utf8)),
            characteristic("2A50", .read, .readable, Data([0x01, 0xFF, 0xFF, 0x01, 0x00, 0x01, 0x00])),
        ]
        let battery = CBMutableService(type: Self.sig("180F"), primary: true)
        battery.characteristics = [characteristic("2A19", .read, .readable, Data([100]))]
        manager.removeAllServices()
        pending = [hid, info, battery]
        manager.add(pending.removeFirst())
    }

    func peripheralManagerDidUpdateState(_ p: CBPeripheralManager) {
        hosts = [:]; outbox = []; published = false; advertising = false
        if p.state == .poweredOn { publish() }
    }

    func peripheralManager(_ p: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error { onError?("Bluetooth klávesnici nelze zveřejnit: \(error.localizedDescription)"); return }
        if !pending.isEmpty { p.add(pending.removeFirst()); return }
        published = true
        onPublished?()
    }

    func peripheralManager(_ p: CBPeripheralManager, didReceiveRead r: CBATTRequest) {
        let value: Data
        if r.characteristic == keyboard { value = Data(count: 8) }
        else if r.characteristic == mouse { value = Data(count: 4) }
        else { value = Data([r.characteristic.uuid == Self.sig("2A4E") ? 1 : 0]) }
        guard r.offset <= value.count else { p.respond(to: r, withResult: .invalidOffset); return }
        r.value = value.subdata(in: r.offset..<value.count)
        p.respond(to: r, withResult: .success)
    }

    func peripheralManager(_ p: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        if let first = requests.first { p.respond(to: first, withResult: .success) } // stav LED nepotřebujeme
    }

    func peripheralManager(_ p: CBPeripheralManager, central: CBCentral, didSubscribeTo c: CBCharacteristic) {
        guard c == keyboard || c == mouse else { return }
        let old = hosts[central.identifier]
        hosts[central.identifier] = Host(central: central, keyboard: old?.keyboard == true || c == keyboard,
                                         mouse: old?.mouse == true || c == mouse)
        // Některé systémy začnou reporty číst až po prvním (prázdném) reportu.
        send([c == keyboard ? .keyboard(Data(count: 8)) : .mouse(Data(count: 4))], to: central.identifier,
             now: ProcessInfo.processInfo.systemUptime)
    }

    func peripheralManager(_ p: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom c: CBCharacteristic) {
        guard c == keyboard || c == mouse else { return }
        hosts[central.identifier] = nil
        outbox.removeAll { $0.host == central.identifier }
    }

    func peripheralManagerIsReady(toUpdateSubscribers p: CBPeripheralManager) { drain() }
}
