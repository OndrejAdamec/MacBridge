import Foundation

public enum DeviceRole: String, Codable, CaseIterable, Sendable {
    /// Mac s fyzickou klávesnicí a myší, který ovládá druhý Mac.
    case controller
    /// Mac, na kterém se vstup přehrává.
    case receiver

    public var czechName: String {
        switch self {
        case .controller: return "Ovladač (sdílí klávesnici a myš)"
        case .receiver: return "Přijímač (je ovládán)"
        }
    }
}

public struct TrustedPeer: Codable, Equatable, Identifiable, Sendable {
    public var publicKey: Data
    public var name: String
    public var pairedAt: Date
    public var id: Data { publicKey }
    public var fingerprint: String { DeviceIdentity.fingerprint(of: publicKey) }

    public init(publicKey: Data, name: String, pairedAt: Date = Date()) {
        self.publicKey = publicKey
        self.name = name
        self.pairedAt = pairedAt
    }
}

/// Trvalé nastavení. Záměrně NEOBSAHUJE stav „sdílení zapnuto“ – po spuštění je sdílení vždy vypnuté.
public struct BridgeSettings: Codable, Equatable, Sendable {
    public var role: DeviceRole = .controller
    public var placement: Placement = .default
    /// Poslední známá velikost obrazovky přijímače (pro náhled uspořádání bez spojení).
    public var lastRemoteSize: CodableSize = CodableSize(width: 1920, height: 1080)
    public var trustedPeers: [TrustedPeer] = []
    // Pole přidaná později musí být volitelná, jinak by se starší uložené nastavení (a párování) nenačetlo.
    private var receiverInputMode: ReceiverInputMode?
    private var pointerSpeed: Double?
    /// Ovladač: přijímače, které používají režim Bluetooth klávesnice a myši.
    private var hidPeerKeys: [Data]?
    private var hidBindingList: [HIDBinding]?
    // Uloženo jako text, aby neznámá hodnota z jiné verze nezneplatnila celé nastavení.
    private var switchShortcutID: String?
    private var switchHUD: Bool?

    /// Přijímač: způsob přehrávání vstupu.
    public var inputMode: ReceiverInputMode {
        get { receiverInputMode ?? .events }
        set { receiverInputMode = newValue }
    }

    /// Ovladač: násobek rychlosti ukazatele v režimu Bluetooth klávesnice a myši.
    public var hidPointerSpeed: Double {
        get { min(max(pointerSpeed ?? 1, 0.2), 3) }
        set { pointerSpeed = newValue }
    }

    /// Ovladač: zkratka pro přepnutí mezi Macy (výchozí stav: vypnutá).
    public var switchShortcut: SwitchShortcut? {
        get { switchShortcutID.flatMap(SwitchShortcut.init(rawValue:)) }
        set { switchShortcutID = newValue?.rawValue }
    }

    /// Ovladač: krátké oznámení na obrazovce po přepnutí.
    public var showsSwitchHUD: Bool {
        get { switchHUD ?? true }
        set { switchHUD = newValue }
    }

    public var hidBindings: [HIDBinding] { hidBindingList ?? [] }
    public var usesHID: Bool { trustedPeers.contains { hidPeerKeys?.contains($0.publicKey) == true } }

    public mutating func setUsesHID(_ on: Bool, peer: Data) {
        var keys = (hidPeerKeys ?? []).filter { $0 != peer }
        if on { keys.append(peer) }
        hidPeerKeys = keys
    }

    public mutating func setBinding(_ b: HIDBinding) { hidBindingList = hidBindings.filter { $0.peerKey != b.peerKey } + [b] }

    public init() {}

    public func isTrusted(_ key: Data) -> Bool { trustedPeers.contains { $0.publicKey == key } }

    public mutating func trust(_ peer: TrustedPeer) {
        trustedPeers.removeAll { $0.publicKey == peer.publicKey }
        trustedPeers.append(peer)
    }

    public mutating func forget(_ key: Data) {
        trustedPeers.removeAll { $0.publicKey == key }
        setUsesHID(false, peer: key)
        hidBindingList = hidBindings.filter { $0.peerKey != key }
    }
}

public struct CodableSize: Codable, Equatable, Sendable {
    public var width: Double
    public var height: Double
    public init(width: Double, height: Double) { self.width = width; self.height = height }
}

public final class SettingsStore {
    private let defaults: UserDefaults
    private let key = "MacBridge.settings.v1"

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> BridgeSettings {
        guard let data = defaults.data(forKey: key),
              let s = try? JSONDecoder().decode(BridgeSettings.self, from: data) else { return BridgeSettings() }
        return s
    }

    public func save(_ settings: BridgeSettings) {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: key) }
    }
}
