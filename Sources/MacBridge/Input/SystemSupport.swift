import AppKit
import ApplicationServices
import CoreGraphics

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

/// Stav oprávnění. Aplikace sama nic nemění – jen zjišťuje a na pokyn uživatele vyvolá systémový dotaz.
struct PermissionStatus: Equatable {
    var accessibility: Bool
    var inputMonitoring: Bool
    var postEvents: Bool

    static func current() -> PermissionStatus {
        PermissionStatus(accessibility: AXIsProcessTrusted(),
                         inputMonitoring: CGPreflightListenEventAccess(),
                         postEvents: CGPreflightPostEventAccess())
    }

    /// Ovladač potřebuje aktivní event tap (Zpřístupnění + Sledování vstupu).
    var controllerReady: Bool { accessibility && inputMonitoring }
    /// Přijímač potřebuje posílat události (Zpřístupnění).
    var receiverReady: Bool { accessibility || postEvents }

    static func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func requestInputMonitoring() { _ = CGRequestListenEventAccess() }
    static func requestPostEvents() { _ = CGRequestPostEventAccess() }

    enum Pane: String {
        case accessibility = "Privacy_Accessibility"
        case inputMonitoring = "Privacy_ListenEvent"
        case bluetooth = "Privacy_Bluetooth"
    }

    static func open(_ pane: Pane) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane.rawValue)") {
            NSWorkspace.shared.open(url)
        }
    }
}
