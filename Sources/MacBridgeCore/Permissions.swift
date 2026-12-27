import Foundation

/// Systémová oprávnění, která MacBridge může potřebovat (Bluetooth se řeší zvlášť přes CoreBluetooth).
public enum PermissionKind: String, CaseIterable, Sendable {
    /// Zpřístupnění pro všechny aplikace – aktivní event tap ovladače.
    case accessibility
    /// Sledování vstupu – čtení událostí klávesnice a myši ovladačem.
    case inputMonitoring
    /// Odesílání (syntéza) událostí – přehrávání vstupu na přijímači (CGPreflight/RequestPostEventAccess).
    case postEvents

    public var czechTitle: String {
        switch self {
        case .accessibility: return "Zpřístupnění (Accessibility)"
        case .inputMonitoring: return "Sledování vstupu (Input Monitoring)"
        case .postEvents: return "Ovládání počítače – odesílání událostí"
        }
    }
}

/// Jediný zdroj pravdy o tom, co která role potřebuje. Přijímač nikdy nezjišťuje ani nežádá
/// Zpřístupnění ani Sledování vstupu – jen odesílání událostí (a Bluetooth).
public enum PermissionRequirements {
    public static func required(for role: DeviceRole, inputMode: ReceiverInputMode = .events) -> [PermissionKind] {
        switch role {
        case .controller: return [.accessibility, .inputMonitoring]
        case .receiver: return inputMode == .events ? [.postEvents] : [] // HID: stačí Bluetooth
        }
    }

    /// Smí se pro danou roli vyvolat systémový dotaz na toto oprávnění?
    public static func canRequest(_ kind: PermissionKind, role: DeviceRole) -> Bool {
        required(for: role).contains(kind)
    }
}

/// Dotazy na systém. Volá se jen to, co role potřebuje (ověřeno testy s nahrávací náhradou).
public protocol PermissionProbe {
    /// Zpřístupnění platné pro všechny aplikace (na macOS 27.3+ ne jen pro vybrané aplikace).
    func accessibilityForAllApps() -> Bool
    func listenEventAccess() -> Bool
    func postEventAccess() -> Bool
}

/// Stav oprávnění pro jednu roli. Oprávnění, která role nepotřebuje, se vůbec nezjišťují.
public struct PermissionSnapshot: Equatable, Sendable {
    public let role: DeviceRole
    public let granted: [PermissionKind: Bool]
    public let inputMode: ReceiverInputMode

    public init(role: DeviceRole, granted: [PermissionKind: Bool], inputMode: ReceiverInputMode = .events) {
        self.role = role
        self.inputMode = inputMode
        self.granted = granted
    }

    /// Bezpečný výchozí stav před první kontrolou: nic není povoleno (žádné falešné „připraveno“).
    public static func unknown(role: DeviceRole) -> PermissionSnapshot {
        PermissionSnapshot(role: role, granted: [:])
    }

    public static func read(role: DeviceRole, inputMode: ReceiverInputMode = .events, probe: PermissionProbe) -> PermissionSnapshot {
        var g: [PermissionKind: Bool] = [:]
        for kind in PermissionRequirements.required(for: role, inputMode: inputMode) {
            switch kind {
            case .accessibility: g[kind] = probe.accessibilityForAllApps()
            case .inputMonitoring: g[kind] = probe.listenEventAccess()
            case .postEvents: g[kind] = probe.postEventAccess()
            }
        }
        return PermissionSnapshot(role: role, granted: g, inputMode: inputMode)
    }

    public var required: [PermissionKind] { PermissionRequirements.required(for: role, inputMode: inputMode) }

    /// Nezjištěné oprávnění se počítá jako chybějící.
    public func isGranted(_ kind: PermissionKind) -> Bool { granted[kind] == true }

    public var missing: [PermissionKind] { required.filter { !isGranted($0) } }

    public var isReady: Bool { missing.isEmpty }

    /// Krátká česká zpráva pro nabídku a hlášení; nil, když nic nechybí.
    public var czechMissingSummary: String? {
        guard !isReady else { return nil }
        switch role {
        case .controller:
            return "Chybí oprávnění: " + missing.map(\.czechTitle).joined(separator: ", ")
        case .receiver:
            return "Chybí oprávnění k odesílání událostí (ovládání tohoto Macu)"
        }
    }
}

/// Rozhodnutí při změně oprávnění: odzbrojit sdílení / přijímání, jakmile oprávnění zmizí.
public enum PermissionGuard {
    /// Smí se sdílení (ovladač) nebo přijímání (přijímač) zapnout?
    public static func canArm(_ snapshot: PermissionSnapshot) -> Bool { snapshot.isReady }

    /// Zpráva, pokud je třeba aktivní režim vypnout; nil = ponechat.
    public static func disarmReason(armed: Bool, snapshot: PermissionSnapshot) -> String? {
        guard armed, !snapshot.isReady else { return nil }
        switch snapshot.role {
        case .controller:
            return "Sdílení vypnuto: macOS odebral potřebné oprávnění (\(snapshot.missing.map(\.czechTitle).joined(separator: ", ")))."
        case .receiver:
            return "Přijímání vypnuto: macOS odebral oprávnění k odesílání událostí."
        }
    }
}
