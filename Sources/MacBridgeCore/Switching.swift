import CoreGraphics
import Foundation

/// Volitelná zkratka pro přepnutí mezi tímto Macem a přijímačem. Modifikátory jsou vždy ⌃⌥⌘,
/// Esc je vyhrazený pro nouzový návrat a v nabídce záměrně není.
public enum SwitchShortcut: String, CaseIterable, Sendable {
    case m, space, returnKey

    public static let requiredFlags = ModifierBits.control | ModifierBits.option | ModifierBits.command

    public var keyCode: UInt16 {
        switch self {
        case .m: return 46
        case .space: return 49
        case .returnKey: return 36
        }
    }

    public var displayString: String {
        switch self {
        case .m: return "⌃⌥⌘ M"
        case .space: return "⌃⌥⌘ Mezerník"
        case .returnKey: return "⌃⌥⌘ Enter"
        }
    }

    /// Modifikátory musí sedět přesně, aby zkratka nekolidovala s jinými (např. s ⇧).
    public func matches(keyCode: UInt16, flags: UInt64) -> Bool {
        keyCode == self.keyCode && flags & ModifierBits.held == Self.requiredFlags
    }
}

/// Stav pro ikonu v menu baru a její popis pro VoiceOver.
public enum ControlIndicator: Equatable, Sendable {
    /// Sdílení ani přijímání není zapnuté.
    case idle
    /// Zapnuto, ale druhý Mac zatím není připravený.
    case waiting
    case ready
    /// Klávesnice a myš právě ovládají přijímač, který leží na dané straně.
    case remote(ScreenSide)

    public init(enabled: Bool, peerReady: Bool, remoteActive: Bool, side: ScreenSide) {
        if remoteActive { self = .remote(side) }
        else if !enabled { self = .idle }
        else { self = peerReady ? .ready : .waiting }
    }

    public var symbolName: String {
        switch self {
        case .idle: return "keyboard"
        case .waiting: return "keyboard.badge.ellipsis"
        case .ready: return "arrow.left.arrow.right.square"
        case .remote(.left): return "arrow.left.square.fill"
        case .remote(.right): return "arrow.right.square.fill"
        case .remote(.above): return "arrow.up.square.fill"
        case .remote(.below): return "arrow.down.square.fill"
        }
    }

    public var czechDescription: String {
        switch self {
        case .idle: return "MacBridge – vypnuto"
        case .waiting: return "MacBridge – čeká na druhý Mac"
        case .ready: return "MacBridge – připraveno"
        case .remote: return "MacBridge – ovládáte přijímač"
        }
    }
}
