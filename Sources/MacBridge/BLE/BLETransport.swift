import CoreBluetooth
import Foundation
import MacBridgeCore

private func uptime() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

enum BLEIDs {
    static let service = CBUUID(string: "6A1B5E10-2C4D-4E7A-9C51-0D3B7F0A4C01")
    /// Ovladač → přijímač (zápis bez odpovědi).
    static let rx = CBUUID(string: "6A1B5E11-2C4D-4E7A-9C51-0D3B7F0A4C01")
    /// Přijímač → ovladač (notifikace).
    static let tx = CBUUID(string: "6A1B5E12-2C4D-4E7A-9C51-0D3B7F0A4C01")
}

/// Základní stav Bluetooth pro UI.
enum BluetoothAvailability: Equatable {
    case unknown, poweredOff, unauthorized, unsupported, ready

    init(_ state: CBManagerState) {
        switch state {
        case .poweredOn: self = .ready
        case .poweredOff: self = .poweredOff
        case .unauthorized: self = .unauthorized
        case .unsupported: self = .unsupported
        default: self = .unknown
        }
    }

    var czech: String {
        switch self {
        case .unknown: return "Bluetooth: zjišťuji…"
        case .poweredOff: return "Bluetooth je vypnutý"
        case .unauthorized: return "Bluetooth: chybí oprávnění"
        case .unsupported: return "Bluetooth LE není podporováno"
        case .ready: return "Bluetooth připraven"
        }
    }
}

// MARK: - Přijímač (GATT peripheral)

/// Přijímač inzeruje službu MacBridge a přijímá zápisy od jednoho ovladače.
final class ReceiverPeripheral: NSObject, CBPeripheralManagerDelegate {
    private let queue: DispatchQueue
    private var manager: CBPeripheralManager!
    private var txChar: CBMutableCharacteristic?
    private var activeCentral: CBCentral?
    private var ignored: [UUID: Date] = [:]
    private var outbox = BoundedOutbox(capacity: 128, maxAge: 1.0)
    private let advertisedName: String

    var onAvailability: ((BluetoothAvailability) -> Void)?
    var onConnected: (() -> Void)?
    var onDisconnected: (() -> Void)?
    var onPacket: ((Data) -> Void)?
    /// Fronta přeplněná nebo zaseknutá – spojení bylo uzavřeno (fail closed).
    var onOverflow: (() -> Void)?

    init(queue: DispatchQueue, name: String) {
        self.queue = queue
        self.advertisedName = String(name.prefix(20))
        super.init()
    }

    func start() {
        manager = CBPeripheralManager(delegate: self, queue: queue)
    }

    func stop() {
        manager?.stopAdvertising()
        manager?.removeAllServices()
        manager?.delegate = nil
        manager = nil
        activeCentral = nil
        outbox.clear()
    }

    var maxPacket: Int { max(20, activeCentral?.maximumUpdateValueLength ?? 20) }

    /// Ignorovat aktuálního ovladače (nedůvěryhodný) – peripheral nemůže spojení přímo ukončit.
    func dropActiveCentral(ignoreFor seconds: TimeInterval) {
        if let c = activeCentral { ignored[c.identifier] = Date().addingTimeInterval(seconds) }
        activeCentral = nil
        outbox.clear()
        onDisconnected?()
    }

    func send(_ packets: [Data]) {
        guard activeCentral != nil else { return }
        guard outbox.enqueue(packets, now: uptime()) else { failClosed(); return }
        drain()
    }

    /// Kontrola zaseknuté fronty (volat periodicky).
    func checkStall() {
        if outbox.isStalled(now: uptime()) { failClosed() }
    }

    private func failClosed() {
        guard activeCentral != nil else { outbox.clear(); return }
        dropActiveCentral(ignoreFor: 2)
        onOverflow?()
    }

    private func drain() {
        guard let manager, let txChar, let central = activeCentral else { outbox.clear(); return }
        while let next = outbox.first {
            if manager.updateValue(next, for: txChar, onSubscribedCentrals: [central]) {
                outbox.removeFirst()
            } else {
                return // pokračuje v peripheralManagerIsReady(toUpdateSubscribers:)
            }
        }
    }

    private func isIgnored(_ central: CBCentral) -> Bool {
        if let until = ignored[central.identifier] {
            if until > Date() { return true }
            ignored[central.identifier] = nil
        }
        return false
    }

    // MARK: CBPeripheralManagerDelegate

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        onAvailability?(BluetoothAvailability(peripheral.state))
        guard peripheral.state == .poweredOn else {
            if activeCentral != nil { activeCentral = nil; onDisconnected?() }
            return
        }
        let rx = CBMutableCharacteristic(type: BLEIDs.rx, properties: [.writeWithoutResponse, .write], value: nil, permissions: [.writeable])
        let tx = CBMutableCharacteristic(type: BLEIDs.tx, properties: [.notify], value: nil, permissions: [.readable])
        txChar = tx
        let service = CBMutableService(type: BLEIDs.service, primary: true)
        service.characteristics = [rx, tx]
        peripheral.removeAllServices()
        peripheral.add(service)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard error == nil else { return }
        peripheral.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [BLEIDs.service],
            CBAdvertisementDataLocalNameKey: advertisedName,
        ])
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        guard characteristic.uuid == BLEIDs.tx, !isIgnored(central) else { return }
        if activeCentral == nil || activeCentral?.identifier == central.identifier {
            let isNew = activeCentral == nil
            activeCentral = central
            if isNew { onConnected?() }
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard central.identifier == activeCentral?.identifier else { return }
        activeCentral = nil
        outbox.clear()
        onDisconnected?()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        // Neaktivní nebo ignorovaný ovladač dostane odmítnutí; jeho data se nezpracují.
        var allAccepted = true
        for request in requests {
            guard request.characteristic.uuid == BLEIDs.rx,
                  WriteGate.accepts(sender: request.central.identifier, active: activeCentral?.identifier),
                  let value = request.value else { allAccepted = false; continue }
            onPacket?(value)
        }
        if let first = requests.first { peripheral.respond(to: first, withResult: allAccepted ? .success : .writeNotPermitted) }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        drain()
    }
}

// MARK: - Ovladač (GATT central)

struct DiscoveredReceiver: Identifiable, Equatable {
    let id: UUID
    var name: String
    var rssi: Int
}

final class ControllerCentral: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let queue: DispatchQueue
    private var manager: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private(set) var discovered: [UUID: DiscoveredReceiver] = [:]
    private var connected: CBPeripheral?
    private var rxChar: CBCharacteristic?
    private var outbox = BoundedOutbox(capacity: 256, maxAge: 1.0)
    private var ready = false
    private var connectStarted: TimeInterval = 0

    var onAvailability: ((BluetoothAvailability) -> Void)?
    var onDiscovered: (([DiscoveredReceiver]) -> Void)?
    /// Charakteristiky nalezeny a notifikace zapnuty – lze posílat.
    var onReady: ((UUID) -> Void)?
    var onDisconnected: ((UUID?) -> Void)?
    /// Spojení se nepodařilo navázat včas. Volá se před `onDisconnected`.
    var onConnectTimeout: ((UUID) -> Void)?
    var onPacket: ((Data) -> Void)?
    /// Fronta přeplněná nebo zaseknutá – spojení se ruší (fail closed).
    var onOverflow: (() -> Void)?

    init(queue: DispatchQueue) {
        self.queue = queue
        super.init()
    }

    func start() { manager = CBCentralManager(delegate: self, queue: queue) }

    func stop() {
        if let c = connected { manager?.cancelPeripheralConnection(c) }
        manager?.stopScan()
        manager?.delegate = nil
        manager = nil
        connected = nil
        ready = false
        outbox.clear()
    }

    var isConnected: Bool { connected != nil }
    var connectedID: UUID? { connected?.identifier }
    var backlog: Int { outbox.count }

    var maxPacket: Int {
        guard let c = connected else { return 20 }
        return max(20, c.maximumWriteValueLength(for: .withoutResponse))
    }

    func scan() {
        guard manager?.state == .poweredOn, manager?.isScanning == false else { return }
        manager.scanForPeripherals(withServices: [BLEIDs.service], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    /// Zapomenout zařízení a hledat znovu od začátku. Po restartu přijímače nebo změně jeho BLE adresy
    /// už staré ID nemusí existovat; živý přijímač se při novém hledání ohlásí znovu.
    func rescan(forgetting id: UUID?) {
        if let id {
            peripherals[id] = nil
            discovered[id] = nil
            publishDiscovered()
        }
        if manager?.isScanning == true { manager.stopScan() }
        scan()
    }

    private func publishDiscovered() {
        onDiscovered?(Array(discovered.values).sorted { $0.name < $1.name })
    }

    func connect(_ id: UUID) {
        guard let manager, manager.state == .poweredOn, let p = peripherals[id] else { return }
        if let c = connected, c.identifier != id { manager.cancelPeripheralConnection(c) }
        connected = p
        ready = false
        connectStarted = uptime()
        outbox.clear()
        p.delegate = self
        manager.connect(p, options: nil)
    }

    func disconnect() {
        guard let c = connected else { return }
        // U nenavázaného spojení nemusí přijít didDisconnect, proto uklidit hned.
        if c.state == .connected { manager?.cancelPeripheralConnection(c) } else { dropConnection() }
    }

    /// Zruší spojení a uklidí okamžitě, bez čekání na odpověď systému.
    func dropConnection() {
        guard let c = connected else { return }
        connected = nil
        rxChar = nil
        ready = false
        outbox.clear()
        manager?.cancelPeripheralConnection(c)
        onDisconnected?(c.identifier)
    }

    /// Hlídá, aby navazování spojení neviselo donekonečna (volat periodicky).
    func checkConnectTimeout() {
        guard let c = connected, !ready, uptime() - connectStarted > SafetyTimings.connectTimeout else { return }
        onConnectTimeout?(c.identifier)
        dropConnection()
    }

    func send(_ packets: [Data]) {
        guard ready, connected != nil else { return } // bez spojení se nic nehromadí (žádné zastaralé vstupy)
        guard outbox.enqueue(packets, now: uptime()) else { failClosed(); return }
        drain()
    }

    func checkStall() {
        if outbox.isStalled(now: uptime()) { failClosed() }
    }

    /// Přetížení: zahodit frontu a zrušit spojení – přijímač při odpojení uvolní držený vstup,
    /// ovladač se vrátí lokálně a relace se naváže znovu s čistým stavem.
    private func failClosed() {
        outbox.clear()
        ready = false
        onOverflow?()
        dropConnection()
    }

    private func drain() {
        guard ready, let p = connected, let rx = rxChar else { return }
        while let next = outbox.first, p.canSendWriteWithoutResponse {
            p.writeValue(next, for: rx, type: .withoutResponse)
            outbox.removeFirst()
        }
    }

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        onAvailability?(BluetoothAvailability(central.state))
        if central.state == .poweredOn {
            scan()
        } else {
            // Po vypnutí Bluetooth jsou všechna nalezená zařízení neplatná.
            peripherals = [:]
            discovered = [:]
            publishDiscovered()
            guard let id = connected?.identifier else { return }
            connected = nil
            rxChar = nil
            ready = false
            outbox.clear()
            onDisconnected?(id)
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "Mac (MacBridge)"
        peripherals[peripheral.identifier] = peripheral
        discovered[peripheral.identifier] = DiscoveredReceiver(id: peripheral.identifier, name: name, rssi: RSSI.intValue)
        publishDiscovered()
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([BLEIDs.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard connected?.identifier == peripheral.identifier else { return }
        connected = nil
        ready = false
        outbox.clear()
        onDisconnected?(peripheral.identifier)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard connected?.identifier == peripheral.identifier else { return }
        connected = nil
        rxChar = nil
        ready = false
        outbox.clear()
        onDisconnected?(peripheral.identifier)
    }

    // MARK: CBPeripheralDelegate

    /// Přijímač ukončil nebo znovu spustil službu, ale BLE spojení mezi Macy mohlo zůstat.
    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard connected?.identifier == peripheral.identifier,
              invalidatedServices.contains(where: { $0.uuid == BLEIDs.service }) else { return }
        dropConnection()
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard connected?.identifier == peripheral.identifier else { return } // opožděná odpověď zrušeného spojení
        guard let service = peripheral.services?.first(where: { $0.uuid == BLEIDs.service }) else {
            manager.cancelPeripheralConnection(peripheral); return
        }
        peripheral.discoverCharacteristics([BLEIDs.rx, BLEIDs.tx], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard connected?.identifier == peripheral.identifier else { return }
        guard let chars = service.characteristics,
              let rx = chars.first(where: { $0.uuid == BLEIDs.rx }),
              let tx = chars.first(where: { $0.uuid == BLEIDs.tx }) else {
            manager.cancelPeripheralConnection(peripheral); return
        }
        rxChar = rx
        peripheral.setNotifyValue(true, for: tx)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard connected?.identifier == peripheral.identifier else { return }
        guard characteristic.uuid == BLEIDs.tx, characteristic.isNotifying, error == nil else {
            manager.cancelPeripheralConnection(peripheral); return
        }
        ready = true
        manager.stopScan() // hledání za běhu ubírá spojení rádiový čas; po odpojení se obnoví
        onReady?(peripheral.identifier)
        drain()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard connected?.identifier == peripheral.identifier,
              characteristic.uuid == BLEIDs.tx, let value = characteristic.value else { return }
        onPacket?(value)
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        drain()
    }
}
