import CoreGraphics
import Foundation

/// Drží místní kurzor na místě, zatímco myš ovládá přijímač.
///
/// `CGAssociateMouseAndMouseCursorPosition(0)` platí jen pro aplikaci v popředí, MacBridge ale běží
/// na pozadí. Přesun kurzoru (warp) s nenulovou dobou potlačení odpojí myš od kurzoru odkudkoli,
/// jen na omezenou dobu – proto se odpojení včas obnovuje a případný posun se hned vrací.
public struct CursorHold {
    /// Na jak dlouho jeden přesun odpojí myš. Po pádu aplikace se myš po této době připojí sama.
    public static let detachInterval: TimeInterval = 5
    /// Jak často se odpojení obnovuje. Častější přesuny by macOS mohl vyhodnotit jako zatřesení myší.
    static let refreshInterval: TimeInterval = 0.75
    /// První přesun se dělá uvnitř event tapu; krátce poté se zopakuje mimo něj.
    static let confirmDelay: TimeInterval = 0.04
    /// Nejkratší odstup dvou oprav.
    static let minGap: TimeInterval = 0.008
    /// Přesun končí na celých bodech, menší rozdíl není pohyb.
    static let tolerance: CGFloat = 2

    public private(set) var park: CGPoint?
    private var lastWarp: TimeInterval = 0
    private var nextRefresh: TimeInterval = 0

    public init() {}

    public mutating func pin(at point: CGPoint, now: TimeInterval) {
        park = point
        lastWarp = now
        nextRefresh = now + Self.confirmDelay
    }

    public mutating func release() { park = nil }

    /// Kam kurzor teď přesunout, nebo nil, když není co dělat.
    public mutating func correction(cursor: CGPoint, now: TimeInterval) -> CGPoint? {
        guard let park else { return nil }
        let moved = abs(cursor.x - park.x) > Self.tolerance || abs(cursor.y - park.y) > Self.tolerance
        guard now >= nextRefresh || (moved && now - lastWarp >= Self.minGap) else { return nil }
        lastWarp = now
        nextRefresh = now + Self.refreshInterval
        return park
    }
}
