import CoreBluetooth
import Foundation
import MacBridgeCore

/// Ovladač jako Bluetooth klávesnice a myš (HID over GATT). Sám nerozhoduje, komu se smí posílat vstup –
/// to dělá `ControllerService` po ověření přijímače. Všechno běží na předané frontě.
final class HIDPeripheral: NSObject, CBPeripheralManagerDelegate {
    static let advertisedName = "MacBridge HID"

    /// Systémová UUID v plném tvaru – krátký tvar CoreBluetooth u služby HID odmítne.
    private static func sig(_ short: String) -> CBUUID { CBUUID(string: "0000\(short)-0000-1000-8000-00805F9B34FB") }

    private struct Host { let central: CBCentral; var keyboard = false; var mouse = false }

    private let queue: DispatchQueue
    private var manager: CBPeripheralManager!
    private var pending: [CBMutableService] = []
    private var keyboard: CBMutableCharacteristic?
    private var mouse: CBMutableCharacteristic?
    private var hosts: [UUID: Host] = [:]
    private var outbox = HIDOutbox()
    private var published = false
    private var advertising = false

    /// Služby jsou zaregistrované.
    var onPublished: (() -> Void)?
    var onError: ((String) -> Void)?
    /// Fronta je přeplněná nebo zaseknutá a byla zahozena (fail closed) – je třeba vrátit vstup a uvolnit držené.
    var onOverflow: (() -> Void)?

    init(queue: DispatchQueue) { self.queue = queue; super.init() }

    func start() { manager = CBPeripheralManager(delegate: self, queue: queue) }

    func stop() {
        manager?.stopAdvertising()
        manager?.removeAllServices()
        manager?.delegate = nil
        manager = nil
        hosts = [:]; outbox.clear(); published = false; advertising = false
    }

    /// Zařízení, která přijala klávesnici i myš.
    var readyHosts: [UUID] { hosts.filter { $0.value.keyboard && $0.value.mouse }.map(\.key).sorted { $0.uuidString < $1.uuidString } }
    var backlog: Int { outbox.count }

    /// Kontrola zaseknuté fronty (volat periodicky).
    func checkStall(now: TimeInterval) {
        if outbox.isStalled(now: now) { failClosed() }
    }

    private func failClosed() {
        outbox.clear()
        onOverflow?()
    }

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
        guard outbox.enqueue(reports, to: host, now: now) else { failClosed(); return }
        drain()
    }

    func discardPending() { outbox.clear() }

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
            characteristic("2A4B", .read, .readEncryptionRequired, HIDDescriptor.reportMap),
            characteristic("2A4C", .writeWithoutResponse, .writeEncryptionRequired),
            characteristic("2A4E", [.read, .writeWithoutResponse], [.readEncryptionRequired, .writeEncryptionRequired]),
            kb, leds, ms,
        ]
        let info = CBMutableService(type: Self.sig("180A"), primary: true)
        info.characteristics = [
            characteristic("2A29", .read, .readable, Data("MacBridge".utf8)),
            // Poslední dva byty = verze zařízení; zvýšená s novou report mapou (5 tlačítek, vodorovný posun).
            characteristic("2A50", .read, .readable, Data([0x01, 0xFF, 0xFF, 0x01, 0x00, 0x02, 0x00])),
        ]
        let battery = CBMutableService(type: Self.sig("180F"), primary: true)
        battery.characteristics = [characteristic("2A19", .read, .readable, Data([100]))]
        manager.removeAllServices()
        pending = [hid, info, battery]
        manager.add(pending.removeFirst())
    }

    func peripheralManagerDidUpdateState(_ p: CBPeripheralManager) {
        hosts = [:]; outbox.clear(); published = false; advertising = false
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
        if r.characteristic == keyboard { value = Data(count: HIDDescriptor.keyboardReportLength) }
        else if r.characteristic == mouse { value = Data(count: HIDDescriptor.mouseReportLength) }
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
        send([c == keyboard ? HIDDescriptor.emptyKeyboard : HIDDescriptor.emptyMouse], to: central.identifier,
             now: ProcessInfo.processInfo.systemUptime)
    }

    func peripheralManager(_ p: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom c: CBCharacteristic) {
        guard c == keyboard || c == mouse else { return }
        hosts[central.identifier] = nil
        outbox.removeAll(for: central.identifier)
    }

    func peripheralManagerIsReady(toUpdateSubscribers p: CBPeripheralManager) {
        checkStall(now: ProcessInfo.processInfo.systemUptime) // zastaralý vstup se po uvolnění fronty nesmí doručit
        drain()
    }
}
