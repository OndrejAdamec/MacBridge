import CoreGraphics
import Foundation
import MacBridgeCore

/// Události ze služeb do UI (doručují se na hlavní vlákno).
enum LinkEvent {
    case bluetooth(BluetoothAvailability)
    case discovered([DiscoveredReceiver])
    case connection(text: String, connected: Bool)
    case session(ready: Bool, peerKey: Data?)
    case pairingCode(code: String, peerName: String)
    case peerConfirmedPairing
    case pairingFinished
    case pairingAborted(String)
    case pairingWindow(open: Bool)
    case trust(TrustedPeer)
    case remoteDisplay(CGRect, name: String)
    case receiverAccepting(Bool)
    case remoteActive(Bool)
    case captureFailed
    case emergencyStop
    case message(String)
}

private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

/// Thread-safe kopie seznamu důvěryhodných klíčů pro kryptografické ověření.
final class TrustCache {
    private let lock = NSLock()
    private var keys: Set<Data> = []
    func set(_ peers: [TrustedPeer]) { lock.withLock { keys = Set(peers.map(\.publicKey)) } }
    func insert(_ key: Data) { _ = lock.withLock { keys.insert(key) } }
    func contains(_ key: Data) -> Bool { lock.withLock { keys.contains(key) } }
    var isEmpty: Bool { lock.withLock { keys.isEmpty } }
}

// MARK: - Ovladač

final class ControllerService {
    private let queue = DispatchQueue(label: "MacBridge.controller", qos: .userInteractive)
    private let central: ControllerCentral
    private let engine: ControllerEngine
    private let trust = TrustCache()
    private let emit: (LinkEvent) -> Void
    private var capture: InputCapture?
    private var fragmenter = Fragmenter()
    private var reassembler = Reassembler()
    private var timers: [DispatchSourceTimer] = []

    private let moveLock = NSLock()
    private var pendingMove: SecureMessage?

    private var pairingTarget: UUID?
    /// Opakování připojení, dokud samotné párování nezačalo.
    private var pairingRetry: PairingConnectRetry?
    private var ignored: [UUID: Date] = [:]
    private var sharing = false
    private var receiverAccepting = false
    private var remoteRect: CGRect?
    private var localBounds: CGRect
    private var placement: Placement
    private var lastConnectAttempt: TimeInterval = 0

    init(identity: DeviceIdentity, name: String, settings: BridgeSettings, localBounds: CGRect,
         emit: @escaping (LinkEvent) -> Void) {
        let trust = self.trust
        trust.set(settings.trustedPeers)
        engine = ControllerEngine(identity: identity, name: name) { trust.contains($0) }
        central = ControllerCentral(queue: queue)
        placement = settings.placement
        self.localBounds = localBounds
        let emitMain: (LinkEvent) -> Void = { e in DispatchQueue.main.async { emit(e) } }
        self.emit = emitMain

        central.onAvailability = { emitMain(.bluetooth($0)) }
        central.onDiscovered = { [weak self] list in
            emitMain(.discovered(list))
            self?.maybeConnect()
        }
        central.onReady = { [weak self] id in self?.linkReady(id) }
        central.onDisconnected = { [weak self] id in self?.linkLost(id) }
        central.onConnectTimeout = { [weak self] id in self?.connectTimedOut(id) }
        central.onPacket = { [weak self] packet in self?.receive(packet) }
        central.onOverflow = { [weak self] in self?.linkOverflow() }
    }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.central.start()
            self.timers.append(self.makeTimer(interval: 0.05) { [weak self] in self?.tick() })
            self.timers.append(self.makeTimer(interval: 0.008) { [weak self] in self?.flushMove(force: false) })
        }
    }

    func stop() {
        queue.sync {
            // forceLocal uvnitř stop() posílá .leave asynchronně na tutéž frontu – bez deadlocku.
            self.capture?.stop()
            self.timers.forEach { $0.cancel() }
            self.timers = []
            self.capture = nil
            self.central.stop()
        }
    }

    // MARK: Ovládání z UI

    func pair(with id: UUID) {
        queue.async {
            // Přechod na jiný přijímač: stará relace nesmí přežít na novém spojení.
            if self.central.connectedID != id, self.central.isConnected {
                self.perform(self.engine.disconnected())
                self.updateCaptureGeometry()
                self.emit(.session(ready: false, peerKey: nil))
            }
            self.pairingTarget = id
            self.pairingRetry = PairingConnectRetry(now: now())
            self.ignored[id] = nil
            if self.central.connectedID == id, !self.engine.hasSession {
                self.perform(self.engine.beginPairing(now: now()))
            } else {
                self.central.connect(id)
                self.emit(.connection(text: "Připojuji k přijímači kvůli párování…", connected: false))
            }
        }
    }

    func confirmPairing() { queue.async { self.perform(self.engine.confirmPairing()) } }

    func cancelPairing() {
        queue.async {
            self.perform(self.engine.cancelPairing())
            self.pairingTarget = nil
            // Chvíli počkat, ať odejde zpráva o zrušení, pak uvolnit spojení bez relace.
            self.queue.asyncAfter(deadline: .now() + 0.3) {
                guard !self.engine.hasSession, self.pairingTarget == nil else { return }
                self.central.disconnect()
            }
        }
    }

    func updateTrusted(_ peers: [TrustedPeer]) {
        trust.set(peers)
        queue.async {
            if let key = self.engine.sessionPeerKey, !self.trust.contains(key) {
                self.central.disconnect()
            }
            self.maybeConnect()
        }
    }

    func setSharing(_ enabled: Bool) {
        queue.async { self.applySharing(enabled) }
    }

    func updatePlacement(_ p: Placement) {
        queue.async {
            self.placement = p
            self.updateCaptureGeometry()
        }
    }

    func updateLocalBounds(_ r: CGRect) {
        queue.async {
            self.localBounds = r
            self.updateCaptureGeometry()
        }
    }

    /// Okamžitý návrat na lokální vstup (tlačítko v menu).
    func returnToLocal() { queue.async { self.capture?.forceLocal(reason: "Návrat na tento Mac z menu.") } }

    // MARK: Interní (fronta `queue`)

    private func applySharing(_ enabled: Bool) {
        sharing = enabled
        if enabled {
            if capture == nil {
                let c = InputCapture(local: localBounds, remote: remoteRect ?? .zero, placement: placement, callbacks: .init(
                    send: { [weak self] m in
                        self?.queue.async {
                            guard let self else { return }
                            if m == .leave {
                                // Po odchodu z přijímače se rozpracovaný pohyb nesmí doručit (zastaralý vstup).
                                self.moveLock.withLock { self.pendingMove = nil }
                            } else {
                                self.flushMove(force: true)
                            }
                            self.sendSecure(m)
                        }
                    },
                    move: { [weak self] m in
                        guard let self else { return }
                        self.moveLock.withLock { self.pendingMove = m }
                    },
                    modeChanged: { [weak self] remote, reason in
                        self?.emit(.remoteActive(remote))
                        if let reason { self?.emit(.message(reason)) }
                    },
                    emergency: { [weak self] in
                        self?.queue.async { self?.applySharing(false) }
                        self?.emit(.emergencyStop)
                    }))
                guard c.start() else {
                    sharing = false
                    emit(.captureFailed)
                    return
                }
                capture = c
            }
            updateCaptureGeometry()
        } else {
            capture?.stop()
            capture = nil
            moveLock.withLock { pendingMove = nil }
        }
    }

    private func updateCaptureGeometry() {
        guard let capture else { return }
        capture.update(local: localBounds, remote: remoteRect ?? .zero, placement: placement)
        capture.setCanEnter(sharing && engine.hasSession && receiverAccepting && remoteRect != nil)
    }

    private func maybeConnect() {
        guard !central.isConnected else { return }
        let t = now()
        guard t - lastConnectAttempt > 1.0 else { return }
        if let target = pairingTarget {
            lastConnectAttempt = t
            central.connect(target)
            return
        }
        // Automaticky se připojujeme jen pokud existuje spárovaný přijímač.
        guard !trust.isEmpty, !central.discovered.isEmpty else { return }
        ignored = ignored.filter { $0.value > Date() }
        let candidates = central.discovered.keys.filter { ignored[$0] == nil }.sorted { $0.uuidString < $1.uuidString }
        guard let pick = candidates.first else { return }
        lastConnectAttempt = t
        central.connect(pick)
        emit(.connection(text: "Připojuji…", connected: false))
    }

    private func linkReady(_ id: UUID) {
        reassembler.reset()
        if pairingTarget == id {
            emit(.connection(text: "Připojeno – probíhá párování", connected: true))
            perform(engine.beginPairing(now: now()))
        } else {
            emit(.connection(text: "Připojeno – ověřuji přijímač", connected: true))
            perform(engine.beginSession())
        }
    }

    /// Fronta BLE přeplněná/zaseknutá: nejdřív lokální vstup, pak zahodit čekající pohyb.
    /// Samotné spojení ruší ControllerCentral (následuje linkLost).
    private func linkOverflow() {
        capture?.forceLocal(reason: "Bluetooth nestíhá (přetížená fronta) – návrat na tento Mac.")
        moveLock.withLock { pendingMove = nil }
        emit(.message("Spojení bylo kvůli přetížení ukončeno a naváže se znovu."))
    }

    private func connectTimedOut(_ id: UUID) {
        emit(.message("Přijímač se nepodařilo připojit včas – hledám ho znovu."))
    }

    private func linkLost(_ id: UUID?) {
        reassembler.reset()
        moveLock.withLock { pendingMove = nil }
        receiverAccepting = false
        perform(engine.disconnected())
        // Spojení skončilo dřív, než párování začalo (rozběhnuté párování už ukončil engine):
        // zkusit to ještě jednou či dvakrát, pak skončit i v UI.
        if let id, pairingTarget == id {
            if pairingRetry?.shouldRetryAfterFailure(now: now()) == true {
                emit(.message("Připojení se nepovedlo – zkouším to znovu."))
            } else {
                giveUpPairingConnect()
            }
        }
        updateCaptureGeometry()
        emit(.session(ready: false, peerKey: nil))
        emit(.connection(text: "Odpojeno – hledám přijímač…", connected: false))
        central.rescan(forgetting: id)
    }

    private func giveUpPairingConnect() {
        pairingTarget = nil
        pairingRetry = nil
        emit(.pairingAborted("Přijímač se nepodařilo připojit."))
    }

    /// Po neúspěchu se čeká, až se přijímač znovu ohlásí. Když se neozve, párování skončí.
    private func checkPairingConnectLimit() {
        guard pairingTarget != nil, !central.isConnected, pairingRetry?.isExpired(now: now()) == true else { return }
        giveUpPairingConnect()
    }

    private func receive(_ packet: Data) {
        guard let full = reassembler.accept(packet), let msg = try? LinkMessage.decode(full) else { return }
        perform(engine.handle(msg, now: now()))
    }

    private func tick() {
        central.checkStall()
        central.checkConnectTimeout()
        checkPairingConnectLimit()
        perform(engine.tick(now: now(), isRemote: capture?.isRemote ?? false))
        capture?.checkHealth()
        maybeConnect()
    }

    private func flushMove(force: Bool) {
        guard force || central.backlog < 4 else { return }
        let move = moveLock.withLock { () -> SecureMessage? in
            defer { pendingMove = nil }
            return pendingMove
        }
        if let move { sendSecure(move) }
    }

    private func sendSecure(_ m: SecureMessage) { perform(engine.send(m)) }

    private func perform(_ outputs: [EngineOutput]) {
        for o in outputs {
            switch o {
            case .send(let msg):
                central.send(fragmenter.fragments(for: msg.encoded(), maxPacket: central.maxPacket))
            case .inject:
                break
            case let .pairingCode(code, name):
                emit(.pairingCode(code: code, peerName: name))
            case .trust(let peer):
                trust.insert(peer.publicKey)
                emit(.trust(peer))
                // Důvěra je uložená, párování skončilo – případný výpadek relace už ho nesmí hlásit jako nedokončené.
                pairingTarget = nil
                emit(.pairingFinished)
            case .peerConfirmedPairing:
                emit(.peerConfirmedPairing)
            case .pairingAborted(let reason):
                pairingTarget = nil
                emit(.pairingAborted(reason))
                // Uvolnit spojení bez relace (chvíli počkat, ať odejde případné odmítnutí).
                queue.asyncAfter(deadline: .now() + 0.3) {
                    guard !self.engine.hasSession, !self.engine.isPairing, self.pairingTarget == nil else { return }
                    self.central.disconnect()
                }
            case .sessionEstablished(let key):
                emit(.session(ready: true, peerKey: key))
                emit(.connection(text: "Spojeno a ověřeno", connected: true))
                updateCaptureGeometry()
            case let .remoteDisplay(x, y, w, h, name):
                remoteRect = CGRect(x: x, y: y, width: w, height: h)
                emit(.remoteDisplay(remoteRect!, name: name))
                updateCaptureGeometry()
            case .receiverAccepting(let a):
                receiverAccepting = a
                emit(.receiverAccepting(a))
                updateCaptureGeometry()
            case .failback(let reason):
                if capture?.isRemote == true { capture?.forceLocal(reason: reason) }
            case .disconnect(let reason):
                if let id = central.connectedID { ignored[id] = Date().addingTimeInterval(60) }
                central.disconnect()
                emit(.message(reason))
            case .reconnect(let reason):
                emit(.message(reason))
                central.dropConnection()
            case .info(let text):
                emit(.message(text))
            }
        }
    }

    private func makeTimer(interval: TimeInterval, _ block: @escaping () -> Void) -> DispatchSourceTimer {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(1))
        t.setEventHandler(handler: block)
        t.resume()
        return t
    }
}

// MARK: - Přijímač

final class ReceiverService {
    private let queue = DispatchQueue(label: "MacBridge.receiver", qos: .userInteractive)
    private let peripheral: ReceiverPeripheral
    private let engine: ReceiverEngine
    private let injector = InputInjector()
    private let trust = TrustCache()
    private let emit: (LinkEvent) -> Void
    private var fragmenter = Fragmenter()
    private var reassembler = Reassembler()
    private var timer: DispatchSourceTimer?
    private var wasPairingOpen = false

    init(identity: DeviceIdentity, name: String, settings: BridgeSettings, emit: @escaping (LinkEvent) -> Void) {
        let trust = self.trust
        trust.set(settings.trustedPeers)
        engine = ReceiverEngine(identity: identity, name: name) { trust.contains($0) }
        peripheral = ReceiverPeripheral(queue: queue, name: name)
        let emitMain: (LinkEvent) -> Void = { e in DispatchQueue.main.async { emit(e) } }
        self.emit = emitMain

        peripheral.onAvailability = { emitMain(.bluetooth($0)) }
        peripheral.onConnected = { [weak self] in
            self?.reassembler.reset()
            self?.engine.connected(now: now())
            emitMain(.connection(text: "Ovladač připojen – ověřuji", connected: true))
        }
        peripheral.onDisconnected = { [weak self] in
            guard let self else { return }
            self.reassembler.reset()
            self.perform(self.engine.disconnected())
            emitMain(.session(ready: false, peerKey: nil))
            emitMain(.connection(text: "Čekám na ovladač", connected: false))
        }
        peripheral.onPacket = { [weak self] packet in self?.receive(packet) }
        peripheral.onOverflow = { emitMain(.message("Bluetooth nestíhá – spojení ukončeno, držený vstup uvolněn.")) }
    }

    func start(display: CGRect) {
        queue.async { [weak self] in
            guard let self else { return }
            _ = self.engine.setDisplay(x: display.minX, y: display.minY, width: display.width, height: display.height)
            self.peripheral.start()
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + 0.1, repeating: 0.1, leeway: .milliseconds(5))
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            self.timer = t
            self.emit(.connection(text: "Čekám na ovladač", connected: false))
        }
    }

    func stop() {
        queue.sync {
            self.perform(self.engine.disconnected())
            self.timer?.cancel()
            self.timer = nil
            self.peripheral.stop()
        }
    }

    func setAccepting(_ value: Bool) { queue.async { self.perform(self.engine.setAccepting(value)) } }

    func openPairingWindow() {
        queue.async {
            self.engine.openPairingWindow(now: now())
            self.wasPairingOpen = true
            self.emit(.pairingWindow(open: true))
        }
    }

    func confirmPairing() {
        queue.async {
            self.perform(self.engine.confirmPairing())
            self.syncPairingWindow()
        }
    }

    func rejectPairing() {
        queue.async {
            self.perform(self.engine.rejectPairing())
            self.syncPairingWindow()
        }
    }

    func updateDisplay(_ r: CGRect) {
        queue.async { self.perform(self.engine.setDisplay(x: r.minX, y: r.minY, width: r.width, height: r.height)) }
    }

    func updateTrusted(_ peers: [TrustedPeer]) {
        trust.set(peers)
        queue.async {
            if let key = self.engine.sessionPeerKey, !self.trust.contains(key) {
                self.peripheral.dropActiveCentral(ignoreFor: 60)
            }
        }
    }

    // MARK: Interní

    private func receive(_ packet: Data) {
        guard let full = reassembler.accept(packet), let msg = try? LinkMessage.decode(full) else { return }
        perform(engine.handle(msg, now: now()))
    }

    private func tick() {
        peripheral.checkStall()
        perform(engine.tick(now: now()))
        syncPairingWindow()
    }

    private func syncPairingWindow() {
        let open = engine.isPairingWindowOpen
        if open != wasPairingOpen {
            wasPairingOpen = open
            emit(.pairingWindow(open: open))
        }
    }

    private func perform(_ outputs: [EngineOutput]) {
        for o in outputs {
            switch o {
            case .send(let msg):
                peripheral.send(fragmenter.fragments(for: msg.encoded(), maxPacket: peripheral.maxPacket))
            case .inject(let m):
                injector.inject(m)
            case let .pairingCode(code, name):
                emit(.pairingCode(code: code, peerName: name))
            case .trust(let peer):
                trust.insert(peer.publicKey)
                emit(.trust(peer))
                emit(.pairingFinished)
            case .peerConfirmedPairing:
                emit(.peerConfirmedPairing)
            case .pairingAborted(let reason):
                emit(.pairingAborted(reason))
            case .sessionEstablished(let key):
                emit(.session(ready: true, peerKey: key))
                emit(.connection(text: "Spojeno a ověřeno", connected: true))
            case .disconnect(let reason):
                peripheral.dropActiveCentral(ignoreFor: 60)
                emit(.message(reason))
            case .reconnect(let reason):
                peripheral.dropActiveCentral(ignoreFor: 5)
                emit(.message(reason))
            case .info(let text):
                emit(.message(text))
            case .remoteDisplay, .receiverAccepting, .failback:
                break
            }
        }
    }
}
