import AppKit
import ApplicationServices
import CoreGraphics
import MacBridgeCore

enum Displays {
    /// Ohraničení všech aktivních displejů v globálních CG souřadnicích (počátek vlevo nahoře).
    static func unionBounds() -> CGRect {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return CGDisplayBounds(CGMainDisplayID()) }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return CGDisplayBounds(CGMainDisplayID()) }
        return ids.prefix(Int(count)).map { CGDisplayBounds($0) }.reduce(CGRect.null) { $0.union($1) }
    }
}

enum ComputerName {
    static var current: String { Host.current().localizedName ?? "Mac" }
}

/// Skutečné dotazy na systém. Nic nemění; dotaz s výzvou se vyvolá jen na pokyn uživatele.
/// Které funkce se volají, určuje `PermissionRequirements` podle role – přijímač nikdy nevolá AX ani Listen.
struct SystemPermissionProbe: PermissionProbe {
    func accessibilityForAllApps() -> Bool {
        if #available(macOS 27.3, *) {
            // Od macOS 27.3 vrací AXIsProcessTrusted() true i tehdy, když uživatel povolil jen
            // vybrané aplikace. Event tap ovladače potřebuje přístup ke všem aplikacím.
            let options = [kAXTrustedCheckOptionTargetBundleIdentifier as String: kAXTrustedCheckTargetAllApplications as String]
            return AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        return AXIsProcessTrusted()
    }

    func listenEventAccess() -> Bool { CGPreflightListenEventAccess() }
    func postEventAccess() -> Bool { CGPreflightPostEventAccess() }
}

enum PermissionActions {
    static func snapshot(for role: DeviceRole) -> PermissionSnapshot {
        PermissionSnapshot.read(role: role, probe: SystemPermissionProbe())
    }

    /// Vyvolá systémový dotaz – jen pro oprávnění, které daná role skutečně potřebuje.
    static func request(_ kind: PermissionKind, role: DeviceRole) {
        guard PermissionRequirements.canRequest(kind, role: role) else { return }
        switch kind {
        case .accessibility:
            var options: [String: Any] = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            if #available(macOS 27.3, *) {
                options[kAXTrustedCheckOptionTargetBundleIdentifier as String] = kAXTrustedCheckTargetAllApplications as String
            }
            _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        case .inputMonitoring:
            _ = CGRequestListenEventAccess()
        case .postEvents:
            _ = CGRequestPostEventAccess()
        }
    }

    enum Pane: String {
        case accessibility = "Privacy_Accessibility"
        case inputMonitoring = "Privacy_ListenEvent"
        case bluetooth = "Privacy_Bluetooth"
        /// Kořen Soukromí a zabezpečení. Umístění oprávnění k odesílání událostí se liší podle verze
        /// macOS (od 27.3 bývá v „System & App Protection Override“), proto přijímač nevede na Zpřístupnění.
        case privacy = ""
    }

    static func pane(for kind: PermissionKind) -> Pane {
        switch kind {
        case .accessibility: return .accessibility
        case .inputMonitoring: return .inputMonitoring
        case .postEvents: return .privacy
        }
    }

    static func open(_ pane: Pane) {
        let base = "x-apple.systempreferences:com.apple.preference.security"
        let string = pane.rawValue.isEmpty ? base : "\(base)?\(pane.rawValue)"
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }
}
