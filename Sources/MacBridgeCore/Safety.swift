import Foundation

/// Bity modifikátorů CGEventFlags (hodnoty shodné s CoreGraphics, aby jádro nemuselo importovat AppKit).
public enum ModifierBits {
    public static let capsLock: UInt64 = 0x0001_0000
    public static let shift: UInt64 = 0x0002_0000
    public static let control: UInt64 = 0x0004_0000
    public static let option: UInt64 = 0x0008_0000
    public static let command: UInt64 = 0x0010_0000
    public static let function: UInt64 = 0x0080_0000
    public static let numericPad: UInt64 = 0x0020_0000
    /// Modifikátory, které se při uvolnění musí „pustit“ (Caps Lock je přepínač, ten ne).
    public static let held: UInt64 = shift | control | option | command | function

    /// Modifikátory, které zůstávají držené po události klávesy. Šipky, F‑klávesy, Home/End apod. nesou
    /// příznak „fn“ (a „numerická klávesnice“) i při uvolnění, aniž by kdokoli klávesu fn držel.
    /// Skutečný stav fn proto určuje jen `flagsChanged`.
    public static func heldAfterKey(flags: UInt64, previous: UInt64) -> UInt64 {
        (flags & ~(function | numericPad)) | (previous & function)
    }
}

/// Sleduje, co je na přijímači právě „drženo“, aby šlo vše bezpečně uvolnit
/// při odpojení, návratu nebo nouzovém úniku. Neukládá historii – jen aktuální stav.
public struct HeldInputState: Equatable, Sendable {
    public private(set) var keys: Set<UInt16> = []
    public private(set) var buttons: Set<MouseButtonNumber> = []
    public private(set) var flags: UInt64 = 0

    public init() {}

    public var isEmpty: Bool { keys.isEmpty && buttons.isEmpty && flags & ModifierBits.held == 0 }

    /// Aktualizuje stav. Vrací `false`, pokud se zpráva nemá přehrát
    /// (uvolnění klávesy/tlačítka, které přijímač nemá jako stisknuté).
    public mutating func apply(_ message: SecureMessage) -> Bool {
        switch message {
        case let .key(keyCode, down, flags, _):
            self.flags = ModifierBits.heldAfterKey(flags: flags, previous: self.flags)
            if down { keys.insert(keyCode); return true }
            return keys.remove(keyCode) != nil
        case let .mouseButton(button, down, _, _, _):
            if down { buttons.insert(button); return true }
            return buttons.remove(button) != nil
        case let .flagsChanged(_, flags):
            self.flags = flags
            return true
        default:
            return true
        }
    }

    /// Zprávy, které uvolní vše držené. Po jejich přehrání je třeba zavolat `reset()`.
    public func releaseMessages(x: Float, y: Float) -> [SecureMessage] {
        var out: [SecureMessage] = []
        for button in buttons.sorted() {
            out.append(.mouseButton(button: button, down: false, clickState: 1, x: x, y: y))
        }
        let keepFlags = flags & ModifierBits.capsLock
        for key in keys.sorted() {
            out.append(.key(keyCode: key, down: false, flags: keepFlags, autorepeat: false))
        }
        if flags & ModifierBits.held != 0 {
            out.append(.flagsChanged(keyCode: 0, flags: keepFlags))
        }
        return out
    }

    public mutating func reset() {
        keys = []
        buttons = []
        flags &= ModifierBits.capsLock
    }
}

/// Nouzová klávesová zkratka ⌃⌥⌘ + Esc – vždy vrací ovládání na lokální Mac.
/// Vyhodnocuje se v event tapu dřív, než se cokoliv pošle přijímači.
public enum EmergencyEscape {
    public static let escapeKeyCode: UInt16 = 53
    public static let requiredFlags: UInt64 = ModifierBits.control | ModifierBits.option | ModifierBits.command
    public static let displayString = "⌃⌥⌘ Esc"

    public static func matches(keyCode: UInt16, flags: UInt64, isDown: Bool) -> Bool {
        isDown && keyCode == escapeKeyCode && flags & requiredFlags == requiredFlags
    }
}

/// Hlídání živosti spojení. Čas se předává zvenku (testovatelnost).
public struct LinkWatchdog: Sendable {
    public var timeout: TimeInterval
    public private(set) var lastActivity: TimeInterval?

    public init(timeout: TimeInterval) { self.timeout = timeout }

    public mutating func noteActivity(at now: TimeInterval) { lastActivity = now }
    public mutating func reset() { lastActivity = nil }

    /// Vypršelo? Bez jakékoliv aktivity se za vypršelé nepovažuje (ještě nebyl start).
    public func isExpired(at now: TimeInterval) -> Bool {
        guard let lastActivity else { return false }
        return now - lastActivity > timeout
    }
}

/// Bezpečnostní časové konstanty.
public enum SafetyTimings {
    /// Interval heartbeatu ovladače.
    public static let heartbeatInterval: TimeInterval = 0.25
    /// Ovladač se vrátí na lokální vstup, pokud nepřijde potvrzení heartbeatu.
    public static let controllerFailback: TimeInterval = 1.5
    /// Přijímač uvolní držené klávesy, pokud nic nepřijde.
    public static let receiverRelease: TimeInterval = 1.0
    /// Ovladač zruší a znovu naváže spojení, když heartbeat zůstane takto dlouho bez odpovědi.
    public static let controllerReconnect: TimeInterval = 5
    /// Ovladač zruší spojení, když přijímač neodpoví na zahájení relace.
    public static let sessionHandshake: TimeInterval = 5
    /// Navázání BLE spojení (včetně nalezení služby) nesmí trvat déle.
    public static let connectTimeout: TimeInterval = 10
    /// Přijímač uvolní místo zařízení, které se neověřilo ani nepáruje.
    public static let unauthenticatedLink: TimeInterval = 10
    /// Přijímač uvolní místo ovladači, jehož ověřená relace se odmlčela.
    public static let silentSession: TimeInterval = 30
    /// Kolikrát se ovladač pokusí připojit kvůli párování a jak dlouho nejvýš.
    public static let pairingConnectAttempts = 3
    public static let pairingConnectLimit: TimeInterval = 40
    /// Délka okna pro párování na přijímači.
    public static let pairingWindow: TimeInterval = 120
}

/// Omezené opakování připojení před začátkem párování: jeden výpadek BLE ho neukončí,
/// ale zmizelý přijímač nesmí nechat uživatele čekat donekonečna.
public struct PairingConnectRetry: Equatable, Sendable {
    private let startedAt: TimeInterval
    private var failures = 0

    public init(now: TimeInterval) { startedAt = now }

    /// Připojení se nepovedlo. Vrací true, pokud se má zkusit znovu.
    public mutating func shouldRetryAfterFailure(now: TimeInterval) -> Bool {
        failures += 1
        return failures < SafetyTimings.pairingConnectAttempts && !isExpired(now: now)
    }

    public func isExpired(now: TimeInterval) -> Bool { now - startedAt > SafetyTimings.pairingConnectLimit }
}
