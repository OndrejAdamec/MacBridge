import AppKit
import Combine
import MacBridgeCore
import SwiftUI

struct PairingUIState: Equatable {
    var code: String?
    var peerName: String
    var localConfirmed = false
    var peerConfirmed = false
}

@MainActor
final class AppModel: ObservableObject {
    /// Pro kontrolu aktualizací: zjištění, zda je bezpečné restartovat (bez silných vazeb).
    static weak var current: AppModel?

    var controlActivity: ControlActivity {
        ControlActivity(sharingEnabled: sharingEnabled, acceptingInput: acceptingInput, remoteActive: isRemoteActive)
    }

    @Published private(set) var settings: BridgeSettings
    @Published var bluetooth: BluetoothAvailability = .unknown
    @Published var connectionText = "Neaktivní"
    @Published var linkConnected = false
    @Published var sessionReady = false
    @Published var sessionPeerName: String?
    @Published var sharingEnabled = false      // ovladač: uživatel zapnul sdílení
    @Published var acceptingInput = false      // přijímač: uživatel povolil přijímání vstupu
    @Published var receiverAccepting = false   // ovladač: přijímač hlásí, že přijímá
    @Published var isRemoteActive = false
    @Published var hidState = HIDLinkState.off // ovladač: Bluetooth klávesnice a myš
    @Published var pairing: PairingUIState?
    @Published var pairingWindowOpen = false
    @Published var discovered: [DiscoveredReceiver] = []
    @Published var lastMessage: String?
    /// Do první kontroly bezpečně „nic nepovoleno“; zjišťuje se jen to, co potřebuje aktuální role.
    @Published var permissions = PermissionSnapshot.unknown(role: .controller)
    @Published var remoteRect: CGRect?
    @Published var remoteName: String?
    @Published var localBounds = Displays.unionBounds()
    @Published var identityError: String?

    private let hud = SwitchHUD()
    private let store = SettingsStore()
    private let identity: DeviceIdentity?
    private let name = ComputerName.current
    private var controller: ControllerService?
    private var receiver: ReceiverService?
    private var observers: [NSObjectProtocol] = []
    private var permissionTimer: Timer?
    /// Brání App Nap zpomalit heartbeat a uvolňování kláves; uspání Macu nebrání.
    private var activityToken: NSObjectProtocol?

    /// Stav pro ikonu v menu baru.
    var indicator: ControlIndicator {
        let controller = settings.role == .controller
        return ControlIndicator(enabled: controller ? sharingEnabled : acceptingInput,
                                peerReady: sessionReady && (!controller || receiverAccepting && (hidState == .off || hidState == .ready)),
                                remoteActive: isRemoteActive, side: settings.placement.side)
    }

    var role: DeviceRole { settings.role }
    var fingerprint: String { identity?.fingerprint ?? "—" }
    var placement: Placement { settings.placement }

    /// Velikost přijímače pro náhled (poslední známá, nebo výchozí).
    var remoteSizeForPreview: CGSize {
        if let r = remoteRect { return r.size }
        return CGSize(width: settings.lastRemoteSize.width, height: settings.lastRemoteSize.height)
    }

    init() {
        settings = store.load()
        defer { AppModel.current = self }
        do {
            identity = try IdentityFileStore(url: IdentityFileStore.defaultURL()).loadOrCreate()
        } catch {
            identity = nil
            identityError = "Nelze vytvořit identitu zařízení: \(error.localizedDescription)"
        }
        permissions = PermissionActions.snapshot(for: settings)
        startServices()

        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutdown() }
        })
        // Oprávnění se mohou změnit v Nastavení systému – jen čteme stav, nic neměníme.
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPermissions() }
        }
    }

    // MARK: Životní cyklus služeb

    private func startServices() {
        guard let identity else { return }
        activityToken = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                              reason: "Bluetooth spojení MacBridge")
        let emit: (LinkEvent) -> Void = { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e) }
        }
        switch settings.role {
        case .controller:
            let s = ControllerService(identity: identity, name: name, settings: settings, localBounds: localBounds, emit: emit)
            controller = s
            s.start()
        case .receiver:
            let s = ReceiverService(identity: identity, name: name, settings: settings, emit: emit)
            receiver = s
            s.start(display: localBounds)
        }
    }

    private func stopServices() {
        controller?.stop()
        receiver?.stop()
        if let token = activityToken { ProcessInfo.processInfo.endActivity(token); activityToken = nil }
        controller = nil
        receiver = nil
        sharingEnabled = false
        acceptingInput = false
        receiverAccepting = false
        isRemoteActive = false
        hud.hide()
        hidState = .off
        sessionReady = false
        linkConnected = false
        pairing = nil
        pairingWindowOpen = false
        discovered = []
        remoteRect = nil
    }

    func shutdown() {
        controller?.returnToLocal()
        stopServices()
    }

    func setRole(_ role: DeviceRole) {
        guard role != settings.role else { return }
        stopServices()
        settings.role = role
        store.save(settings)
        connectionText = "Neaktivní"
        // Nová role = nový výčet oprávnění; dotazy pro starou roli se už neprovádějí.
        permissions = PermissionActions.snapshot(for: settings)
        startServices()
    }

    /// Přijímač: přepnout způsob přehrávání vstupu. Přijímání se tím vypne a zapíná ho znovu uživatel.
    func setInputMode(_ mode: ReceiverInputMode) {
        guard mode != settings.inputMode else { return }
        stopServices()
        settings.inputMode = mode
        store.save(settings)
        permissions = PermissionActions.snapshot(for: settings)
        startServices()
        lastMessage = "Způsob ovládání změněn. Zapněte znovu „Přijímat vstup z ovladače“."
    }

    func setPointerSpeed(_ speed: Double) {
        settings.hidPointerSpeed = speed
        store.save(settings)
        controller?.updateHIDPointerSpeed(settings.hidPointerSpeed)
    }

    func setSwitchShortcut(_ shortcut: SwitchShortcut?) {
        settings.switchShortcut = shortcut
        store.save(settings)
        controller?.updateSwitchShortcut(shortcut)
    }

    func setShowsSwitchHUD(_ on: Bool) {
        settings.showsSwitchHUD = on
        store.save(settings)
        if !on { hud.hide() }
    }

    private func showHUD(_ text: String, symbol: String) {
        if settings.showsSwitchHUD { hud.show(text, symbol: symbol) }
    }

    func retryHID() { controller?.retryHID() }

    // MARK: Akce uživatele

    func setSharing(_ on: Bool) {
        refreshPermissions()
        if on && !PermissionGuard.canArm(permissions) {
            lastMessage = (permissions.czechMissingSummary ?? "Chybí oprávnění") + " – viz Nastavení → Oprávnění."
            sharingEnabled = false
            return
        }
        sharingEnabled = on
        controller?.setSharing(on)
    }

    func setAccepting(_ on: Bool) {
        refreshPermissions()
        if on && !PermissionGuard.canArm(permissions) {
            lastMessage = (permissions.czechMissingSummary ?? "Chybí oprávnění") + " – viz Nastavení → Oprávnění."
            acceptingInput = false
            return
        }
        acceptingInput = on
        receiver?.setAccepting(on)
    }

    func returnToLocal() { controller?.returnToLocal() }

    func pair(with device: DiscoveredReceiver) {
        pairing = PairingUIState(code: nil, peerName: device.name)
        controller?.pair(with: device.id)
    }

    func openPairingWindow() { receiver?.openPairingWindow() }

    func confirmPairing() {
        pairing?.localConfirmed = true
        controller?.confirmPairing()
        receiver?.confirmPairing()
    }

    func cancelPairing() {
        pairing = nil
        controller?.cancelPairing()
        receiver?.rejectPairing()
    }

    func forget(_ peer: TrustedPeer) {
        settings.forget(peer.publicKey)
        store.save(settings)
        controller?.updateTrusted(settings.trustedPeers)
        receiver?.updateTrusted(settings.trustedPeers)
    }

    func updatePlacement(_ p: Placement) {
        let clamped = p.clamped(local: localBounds.size, remote: remoteSizeForPreview)
        guard clamped != settings.placement else { return }
        settings.placement = clamped
        store.save(settings)
        controller?.updatePlacement(clamped)
    }

    func refreshPermissions() {
        let p = PermissionActions.snapshot(for: settings)
        if p != permissions { permissions = p }
        // Odebrané oprávnění = okamžitě vypnout aktivní režim (žádné falešné „připraveno“).
        switch settings.role {
        case .controller:
            if let reason = PermissionGuard.disarmReason(armed: sharingEnabled, snapshot: p) {
                lastMessage = reason
                controller?.returnToLocal()
                sharingEnabled = false
                controller?.setSharing(false)
            }
        case .receiver:
            if let reason = PermissionGuard.disarmReason(armed: acceptingInput, snapshot: p) {
                lastMessage = reason
                acceptingInput = false
                receiver?.setAccepting(false)
            }
        }
    }

    /// Systémový dotaz na oprávnění – jen pro oprávnění aktuální role.
    func requestPermission(_ kind: PermissionKind) {
        PermissionActions.request(kind, role: settings.role)
        refreshPermissions()
    }

    private func screensChanged() {
        localBounds = Displays.unionBounds()
        controller?.updateLocalBounds(localBounds)
        receiver?.updateDisplay(localBounds)
    }

    // MARK: Události ze služeb

    private func handle(_ e: LinkEvent) {
        switch e {
        case .bluetooth(let b): bluetooth = b
        case .discovered(let list): discovered = list
        case let .connection(text, connected):
            connectionText = text
            linkConnected = connected
        case let .session(ready, key):
            sessionReady = ready
            sessionPeerName = key.flatMap { k in settings.trustedPeers.first { $0.publicKey == k }?.name }
            if !ready { receiverAccepting = false; isRemoteActive = false }
        case let .pairingCode(code, name):
            if pairing == nil { pairing = PairingUIState(code: code, peerName: name) }
            pairing?.code = code
            pairing?.peerName = name
        case .peerConfirmedPairing:
            pairing?.peerConfirmed = true
        case .pairingFinished:
            pairing = nil
        case .pairingAborted(let reason):
            pairing = nil
            lastMessage = "Párování nedokončeno: \(reason) Nic nebylo uloženo."
        case .pairingWindow(let open):
            pairingWindowOpen = open
            if !open, pairing?.code == nil { pairing = nil }
        case .trust(let peer):
            settings.trust(peer)
            store.save(settings)
            lastMessage = "Zařízení „\(peer.name)“ je nyní důvěryhodné."
        case let .remoteDisplay(rect, name):
            remoteRect = rect
            remoteName = name
            settings.lastRemoteSize = CodableSize(width: rect.width, height: rect.height)
            store.save(settings)
        case .receiverAccepting(let a): receiverAccepting = a
        case .remoteActive(let r):
            // Opožděná událost po vypnutí sdílení nesmí ukázat, že se ovládá přijímač.
            guard r != isRemoteActive, !r || sharingEnabled else { break }
            isRemoteActive = r
            showHUD(r ? "Ovládáte: \(remoteName ?? "přijímač")" : "Ovládáte tento Mac",
                    symbol: r ? indicator.symbolName : "desktopcomputer")
        case .switchRefused:
            showHUD("Na přijímač teď nelze přejít", symbol: ControlIndicator.waiting.symbolName)
        case .hid(let s): hidState = s
        case let .peerUsesHID(on, key):
            guard settings.isTrusted(key) else { break }
            settings.setUsesHID(on, peer: key)
            store.save(settings)
        case .hidBound(let b):
            guard settings.isTrusted(b.peerKey) else { break }
            settings.setBinding(b)
            store.save(settings)
        case .captureFailed:
            sharingEnabled = false
            lastMessage = "Zachytávání vstupu nelze spustit – udělte oprávnění Zpřístupnění a Sledování vstupu."
        case .emergencyStop:
            sharingEnabled = false
            isRemoteActive = false
            lastMessage = "Nouzové zastavení: sdílení vypnuto (\(EmergencyEscape.displayString))."
        case .message(let m): lastMessage = m
        }
    }
}
