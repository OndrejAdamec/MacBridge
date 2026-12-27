import CoreGraphics
import Foundation

/// Stavový automat zachytávání na ovladači. Je jediným zdrojem pravdy o tom, zda je vstup
/// přesměrován na přijímač. Každý přechod vrací seznam efektů, které aplikace provede
/// (odpojení/připojení kurzoru, odeslání zpráv, notifikace UI).
///
/// Klíčová vlastnost: návrat na lokální vstup – ať už hranou, nouzovou zkratkou, výpadkem
/// nebo zastavením – vždy vede přes `exitToLocal`, který vrátí kompletní úklid
/// (`.send(.leave)`, `.attachCursor`, `.modeChanged(false)`), a to právě jednou.
public struct CaptureStateMachine {
    public enum Effect: Equatable {
        /// Zaparkovat lokální kurzor a odpojit ho od pohybu myši.
        case detachCursor(park: CGPoint)
        /// Znovu připojit kurzor k myši (a případně ho přesunout).
        case attachCursor(warpTo: CGPoint?)
        /// Odeslat ihned (pořadí je zachováno).
        case send(SecureMessage)
        /// Odeslat pohyb – smí se slučovat.
        case move(SecureMessage)
        /// Vstup pro virtuální Bluetooth klávesnici a myš.
        case hid(HIDInput)
        case modeChanged(remote: Bool, reason: String?)
        /// Zkratka pro přepnutí teď nemůže na přijímač přejít.
        case switchRefused
    }

    public private(set) var router: EdgeRouter
    public private(set) var isRemote = false
    public private(set) var canEnter = false
    /// Tlačítka myši stisknutá během ovládání přijímače.
    public private(set) var remoteButtons: Set<MouseButtonNumber> = []
    /// Poslední známé modifikátory během ovládání přijímače.
    public private(set) var remoteFlags: UInt64 = 0
    /// Klávesy stisknuté až během ovládání přijímače.
    public private(set) var remoteKeys: Set<UInt16> = []
    /// Klávesy držené při návratu – přijímač je už uvolnil, jejich autorepeat se nesmí psát lokálně.
    private var keysHeldOnReturn: Set<UInt16> = []
    /// Režim Bluetooth klávesnice a myši: posílá se relativní pohyb a návrat řídí hlášená poloha kurzoru.
    public private(set) var usesHID = false
    private var edge = ReportedEdge()
    /// Zkratka pro přepnutí; nil = vypnutá.
    public private(set) var switchShortcut: SwitchShortcut?
    /// Klávesa zkratky, kterou uživatel ještě drží – její opakování ani uvolnění nepatří žádnému Macu.
    private var shortcutKeyDown: UInt16?
    /// Zkratka byla stisknuta, na přijímač se přejde po puštění všech jejích kláves.
    private var pendingEnter = false

    public init(local: CGRect, remote: CGRect, placement: Placement) {
        router = EdgeRouter(local: local, remote: remote, placement: placement)
    }

    public mutating func updateGeometry(local: CGRect, remote: CGRect, placement: Placement) {
        router.local = local
        router.remote = remote
        router.placement = placement
    }

    /// Změna režimu během ovládání přijímače vždy nejdřív vrátí vstup lokálně.
    public mutating func setUsesHID(_ on: Bool) -> [Effect] {
        guard on != usesHID else { return [] }
        let effects = exitToLocal(reason: "Změnil se způsob ovládání.", warpTo: nil)
        usesHID = on
        return effects
    }

    /// Přijímač ohlásil skutečnou polohu kurzoru.
    public mutating func noteRemoteCursor(_ p: CGPoint) { if isRemote { edge.cursor = p } }

    /// Smí kurzor přejít na přijímač? Při `false` se okamžitě vrátí lokálně.
    public mutating func setCanEnter(_ value: Bool, reason: String) -> [Effect] {
        canEnter = value
        return value ? [] : exitToLocal(reason: reason, warpTo: nil)
    }

    /// Pohyb myši v lokálním režimu. `passThrough` = doručit událost lokálně.
    /// Přechod je zakázán, pokud je držené tlačítko myši nebo modifikátor (⇧⌃⌥⌘fn).
    public mutating func localMouseMoved(to point: CGPoint, delta: CGVector, buttonsDown: Bool,
                                         flags: UInt64) -> (passThrough: Bool, effects: [Effect]) {
        guard !isRemote else { return (false, remoteMouseMoved(dx: Int64(delta.dx), dy: Int64(delta.dy))) }
        guard canEnter, !buttonsDown, flags & ModifierBits.held == 0 else { return (true, []) }
        let effects = beginRemote(router.localMouseMoved(to: point, delta: delta))
        return (effects.isEmpty, effects)
    }

    /// Společný začátek ovládání přijímače pro hranu i zkratku.
    private mutating func beginRemote(_ action: EdgeRouter.Action) -> [Effect] {
        guard case let .enterRemote(rp, park) = action else { return [] }
        isRemote = true
        pendingEnter = false
        remoteButtons = []
        remoteFlags = 0
        remoteKeys = []
        keysHeldOnReturn = []
        edge = ReportedEdge()
        return [.detachCursor(park: park),
                .send(.enter(x: Float(rp.x), y: Float(rp.y))),
                .modeChanged(remote: true, reason: nil)]
    }

    public mutating func setSwitchShortcut(_ shortcut: SwitchShortcut?) {
        guard shortcut != switchShortcut else { return }
        switchShortcut = shortcut
        pendingEnter = false
    }

    /// Klávesa z pohledu zkratky pro přepnutí. Vrací nil, pokud ke zkratce nepatří (pak ji zpracuje `key`).
    /// Nouzový únik se vyhodnocuje ještě předtím.
    ///
    /// Návrat na ovladač je okamžitý. Přechod na přijímač počká, až uživatel zkratku pustí – jinak by
    /// ⌃⌥⌘ zůstaly na ovladači zdánlivě stisknuté a na přijímač by přišlo jen jejich uvolnění.
    public mutating func shortcutKey(_ keyCode: UInt16, down: Bool, flags: UInt64, autorepeat: Bool,
                                     cursor: CGPoint, buttonsDown: Bool) -> [Effect]? {
        if keyCode == shortcutKeyDown {
            if !down {
                shortcutKeyDown = nil
                return finishPendingEnter(flags: flags, cursor: cursor, buttonsDown: buttonsDown)
            }
            if autorepeat { return [] }
            shortcutKeyDown = nil // uvolnění se ztratilo, jde o nový stisk
        }
        guard down else { return nil }
        pendingEnter = false // jiná klávesa čekající přechod ruší
        guard !autorepeat, let shortcut = switchShortcut, shortcut.matches(keyCode: keyCode, flags: flags) else { return nil }
        shortcutKeyDown = keyCode
        if isRemote { return exitToLocal(reason: nil, warpTo: nil) }
        guard canEnter else { return [.switchRefused] }
        pendingEnter = true
        return []
    }

    /// Změna modifikátorů v lokálním režimu. Událost samotná se vždy doručí lokálně.
    public mutating func localModifiersChanged(flags: UInt64, cursor: CGPoint, buttonsDown: Bool) -> [Effect] {
        isRemote ? [] : finishPendingEnter(flags: flags, cursor: cursor, buttonsDown: buttonsDown)
    }

    private mutating func finishPendingEnter(flags: UInt64, cursor: CGPoint, buttonsDown: Bool) -> [Effect] {
        guard pendingEnter, shortcutKeyDown == nil, flags & ModifierBits.held == 0 else { return [] }
        pendingEnter = false
        guard canEnter, !buttonsDown else { return [.switchRefused] }
        return beginRemote(router.enterAtCenter(parkLocal: cursor))
    }

    /// Pohyb myši v režimu přijímače. Návrat hranou je blokován, dokud je na přijímači
    /// drženo tlačítko (tažení) nebo modifikátor – kurzor se jen ořízne u hrany.
    /// `raw` je pohyb senzoru bez akcelerace; v režimu HID akceleraci přidá až přijímač.
    public mutating func remoteMouseMoved(dx: Int64, dy: Int64, raw: CGVector? = nil) -> [Effect] {
        guard isRemote else { return [] }
        let allowReturn = remoteButtons.isEmpty && remoteFlags & ModifierBits.held == 0
        if usesHID {
            if let p = edge.returnPoint(dx: Double(dx), dy: Double(dy), local: router.local, remote: router.remote,
                                        placement: router.placement, allowed: allowReturn) {
                return exitToLocal(reason: nil, warpTo: p)
            }
            return [.hid(.move(dx: raw.map { Double($0.dx) } ?? Double(dx), dy: raw.map { Double($0.dy) } ?? Double(dy)))]
        }
        switch router.remoteMouseMoved(delta: CGVector(dx: CGFloat(dx), dy: CGFloat(dy)), allowReturn: allowReturn) {
        case .moveRemote(let p):
            return [.move(.mouseMove(x: Float(p.x), y: Float(p.y), dx: Int16(clamping: dx), dy: Int16(clamping: dy)))]
        case .returnLocal(let p):
            return exitToLocal(reason: nil, warpTo: p)
        default:
            return []
        }
    }

    public mutating func remoteButton(_ button: MouseButtonNumber, down: Bool, clickState: UInt8) -> [Effect] {
        guard isRemote else { return [] }
        if down { remoteButtons.insert(button) } else { remoteButtons.remove(button) }
        if usesHID { return [.hid(.button(button, down: down))] }
        let p = router.remotePoint ?? .zero
        return [.send(.mouseButton(button: button, down: down, clickState: max(clickState, 1), x: Float(p.x), y: Float(p.y)))]
    }

    /// Klávesa v kterémkoli režimu. Klávesa stisknutá před přechodem patří Macu, na kterém stisk začal:
    /// na druhém se neopakuje a její uvolnění se doručí tam, kde byla stisknuta.
    public mutating func key(_ keyCode: UInt16, down: Bool, flags: UInt64,
                             autorepeat: Bool) -> (passThrough: Bool, effects: [Effect]) {
        guard isRemote else {
            if down && autorepeat { return (!keysHeldOnReturn.contains(keyCode), []) }
            let releasedByReceiver = keysHeldOnReturn.remove(keyCode) != nil
            return (down || !releasedByReceiver, [])
        }
        if down {
            if autorepeat && !remoteKeys.contains(keyCode) { return (false, []) }
            remoteKeys.insert(keyCode)
        } else if remoteKeys.remove(keyCode) == nil {
            return (true, [])
        }
        return (false, remoteInput(.key(keyCode: keyCode, down: down, flags: flags, autorepeat: autorepeat)))
    }

    /// Klávesy, modifikátory a scroll během ovládání přijímače.
    public mutating func remoteInput(_ message: SecureMessage) -> [Effect] {
        guard isRemote else { return [] }
        switch message {
        case let .key(_, _, flags, _): remoteFlags = ModifierBits.heldAfterKey(flags: flags, previous: remoteFlags)
        case let .flagsChanged(_, flags): remoteFlags = flags
        default: break
        }
        guard usesHID else { return [.send(message)] }
        switch message {
        // Opakování držené klávesy si dělá přijímač sám.
        case let .key(keyCode, down, _, autorepeat): return down && autorepeat ? [] : [.hid(.key(keyCode: keyCode, down: down))]
        case let .flagsChanged(keyCode, flags): return [.hid(.modifiers(keyCode: keyCode, flags: flags))]
        case let .scroll(line, lineX, point, pointX, continuous, _, _):
            // Druhá osa má v CGEvent kladný směr doleva, HID (AC Pan) doprava.
            return [.hid(.scroll(lines: continuous ? Double(point) / 10 : Double(line),
                                 pan: -(continuous ? Double(pointX) / 10 : Double(lineX))))]
        default: return []
        }
    }

    /// Jediná cesta zpět na lokální vstup. Idempotentní: v lokálním režimu nevrací nic.
    public mutating func exitToLocal(reason: String?, warpTo: CGPoint?) -> [Effect] {
        pendingEnter = false
        guard isRemote else { return [] }
        isRemote = false
        router.forceLocal()
        remoteButtons = []
        remoteFlags = 0
        keysHeldOnReturn = remoteKeys
        remoteKeys = []
        return (usesHID ? [.hid(.releaseAll)] : []) + [.send(.leave), .attachCursor(warpTo: warpTo), .modeChanged(remote: false, reason: reason)]
    }
}

/// Omezená fronta odchozích BLE paketů. Při přeplnění nebo „zaseknutí“ (nejstarší paket
/// čeká příliš dlouho) se nesmí nic tiše zahodit – volající má spojení uzavřít (fail closed),
/// aby přijímač uvolnil držený vstup a nedoručovaly se zastaralé události.
public struct BoundedOutbox {
    public let capacity: Int
    public let maxAge: TimeInterval
    private var items: [(packet: Data, enqueued: TimeInterval)] = []

    public init(capacity: Int = 256, maxAge: TimeInterval = 1.0) {
        self.capacity = capacity
        self.maxAge = maxAge
    }

    public var count: Int { items.count }
    public var isEmpty: Bool { items.isEmpty }
    public var first: Data? { items.first?.packet }

    /// Vloží všechny pakety, nebo žádný. `false` = přeplnění (fronta zůstane beze změny).
    public mutating func enqueue(_ packets: [Data], now: TimeInterval) -> Bool {
        guard items.count + packets.count <= capacity else { return false }
        items.append(contentsOf: packets.map { ($0, now) })
        return true
    }

    public mutating func removeFirst() { if !items.isEmpty { items.removeFirst() } }
    public mutating func clear() { items.removeAll() }

    public func isStalled(now: TimeInterval) -> Bool {
        guard let oldest = items.first else { return false }
        return now - oldest.enqueued > maxAge
    }
}
