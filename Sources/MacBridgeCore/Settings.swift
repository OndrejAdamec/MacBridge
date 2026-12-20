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

    public init() {}

    public func isTrusted(_ key: Data) -> Bool { trustedPeers.contains { $0.publicKey == key } }

    public mutating func trust(_ peer: TrustedPeer) {
        trustedPeers.removeAll { $0.publicKey == peer.publicKey }
        trustedPeers.append(peer)
    }

    public mutating func forget(_ key: Data) { trustedPeers.removeAll { $0.publicKey == key } }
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
