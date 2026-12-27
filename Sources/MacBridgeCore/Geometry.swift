import CoreGraphics
import Foundation

/// Na které straně ovladače (controller) leží obrazovka přijímače.
/// Souřadnice odpovídají CoreGraphics globálnímu prostoru: počátek vlevo nahoře, osa Y roste dolů.
public enum ScreenSide: String, Codable, CaseIterable, Sendable {
    case left, right, above, below

    /// Osa, podél které se měří posun (offset).
    public var isHorizontalNeighbour: Bool { self == .left || self == .right }
}

/// Umístění přijímače vůči ovladači. `offset` je posun počátku přijímače podél sdílené hrany
/// v bodech (points): pro left/right ve svislém směru, pro above/below ve vodorovném.
public struct Placement: Codable, Equatable, Sendable {
    public var side: ScreenSide
    public var offset: Double

    public init(side: ScreenSide, offset: Double = 0) {
        self.side = side
        self.offset = offset
    }

    public static let `default` = Placement(side: .right, offset: 0)

    /// Obdélník přijímače ve virtuálním prostoru ovladače (přiložený k hraně `local`).
    public func remoteVirtualRect(local: CGRect, remoteSize: CGSize) -> CGRect {
        switch side {
        case .right:
            return CGRect(x: local.maxX, y: local.minY + offset, width: remoteSize.width, height: remoteSize.height)
        case .left:
            return CGRect(x: local.minX - remoteSize.width, y: local.minY + offset, width: remoteSize.width, height: remoteSize.height)
        case .above:
            return CGRect(x: local.minX + offset, y: local.minY - remoteSize.height, width: remoteSize.width, height: remoteSize.height)
        case .below:
            return CGRect(x: local.minX + offset, y: local.maxY, width: remoteSize.width, height: remoteSize.height)
        }
    }

    /// Povolený rozsah offsetu tak, aby se hrany překrývaly alespoň o `minOverlap` bodů.
    public static func offsetRange(side: ScreenSide, local: CGSize, remote: CGSize, minOverlap: Double = 40) -> ClosedRange<Double> {
        let (l, r) = side.isHorizontalNeighbour ? (Double(local.height), Double(remote.height)) : (Double(local.width), Double(remote.width))
        let overlap = min(minOverlap, l, r)
        let lower = -(r - overlap)
        let upper = l - overlap
        return lower <= upper ? lower...upper : 0...0
    }

    public func clamped(local: CGSize, remote: CGSize, minOverlap: Double = 40) -> Placement {
        let range = Placement.offsetRange(side: side, local: local, remote: remote, minOverlap: minOverlap)
        return Placement(side: side, offset: min(max(offset, range.lowerBound), range.upperBound))
    }

    /// Přichycení přetaženého obdélníku přijímače k nejbližší straně ovladače.
    /// `draggedOrigin` je levý horní roh přijímače relativně k levému hornímu rohu ovladače
    /// (ve stejných jednotkách jako velikosti).
    public static func snapped(local: CGSize, remote: CGSize, draggedOrigin: CGPoint, minOverlap: Double = 40) -> Placement {
        let lc = CGPoint(x: local.width / 2, y: local.height / 2)
        let rc = CGPoint(x: draggedOrigin.x + remote.width / 2, y: draggedOrigin.y + remote.height / 2)
        let nx = (rc.x - lc.x) / max((local.width + remote.width) / 2, 1)
        let ny = (rc.y - lc.y) / max((local.height + remote.height) / 2, 1)
        let placement: Placement
        if abs(nx) >= abs(ny) {
            placement = Placement(side: nx >= 0 ? .right : .left, offset: Double(draggedOrigin.y))
        } else {
            placement = Placement(side: ny >= 0 ? .below : .above, offset: Double(draggedOrigin.x))
        }
        return placement.clamped(local: local, remote: remote, minOverlap: minOverlap)
    }
}

/// Stavový automat přechodu kurzoru přes hranu obrazovky.
/// Ovladač drží virtuální polohu kurzoru v souřadnicích přijímače, takže ztracený paket
/// s pohybem nevede k rozjetí polohy (posílá se absolutní pozice).
public struct EdgeRouter: Sendable {
    public enum Mode: Equatable, Sendable {
        case local
        case remote(CGPoint)
    }

    public enum Action: Equatable, Sendable {
        case none
        /// Přepnout na přijímač: vstupní bod v souřadnicích přijímače a kam zaparkovat lokální kurzor.
        case enterRemote(remotePoint: CGPoint, parkLocal: CGPoint)
        /// Nová poloha kurzoru na přijímači.
        case moveRemote(CGPoint)
        /// Návrat na ovladač – kam umístit lokální kurzor.
        case returnLocal(localPoint: CGPoint)
    }

    /// Ohraničení všech displejů ovladače (globální CG souřadnice).
    public var local: CGRect
    /// Ohraničení všech displejů přijímače (globální CG souřadnice přijímače).
    public var remote: CGRect
    public var placement: Placement
    public private(set) var mode: Mode = .local

    public init(local: CGRect, remote: CGRect, placement: Placement) {
        self.local = local
        self.remote = remote
        self.placement = placement
    }

    var remoteVirtual: CGRect { placement.remoteVirtualRect(local: local, remoteSize: remote.size) }

    /// Pohyb myši v lokálním režimu. `point` je poloha po pohybu (systém ji již ořízl na displej),
    /// `delta` je surový pohyb myši.
    public mutating func localMouseMoved(to point: CGPoint, delta: CGVector) -> Action {
        guard case .local = mode, !local.isEmpty, !remote.isEmpty else { return .none }
        let rv = remoteVirtual
        let edgeEps: CGFloat = 1
        switch placement.side {
        case .right:
            guard delta.dx > 0, point.x >= local.maxX - edgeEps else { return .none }
            guard point.y >= max(local.minY, rv.minY), point.y < min(local.maxY, rv.maxY) else { return .none }
            let rp = CGPoint(x: remote.minX, y: remote.minY + (point.y - rv.minY))
            return enter(rp, park: CGPoint(x: local.maxX - edgeEps, y: point.y))
        case .left:
            guard delta.dx < 0, point.x <= local.minX else { return .none }
            guard point.y >= max(local.minY, rv.minY), point.y < min(local.maxY, rv.maxY) else { return .none }
            let rp = CGPoint(x: remote.maxX - edgeEps, y: remote.minY + (point.y - rv.minY))
            return enter(rp, park: CGPoint(x: local.minX, y: point.y))
        case .below:
            guard delta.dy > 0, point.y >= local.maxY - edgeEps else { return .none }
            guard point.x >= max(local.minX, rv.minX), point.x < min(local.maxX, rv.maxX) else { return .none }
            let rp = CGPoint(x: remote.minX + (point.x - rv.minX), y: remote.minY)
            return enter(rp, park: CGPoint(x: point.x, y: local.maxY - edgeEps))
        case .above:
            guard delta.dy < 0, point.y <= local.minY else { return .none }
            guard point.x >= max(local.minX, rv.minX), point.x < min(local.maxX, rv.maxX) else { return .none }
            let rp = CGPoint(x: remote.minX + (point.x - rv.minX), y: remote.maxY - edgeEps)
            return enter(rp, park: CGPoint(x: point.x, y: local.minY))
        }
    }

    /// Přechod bez hrany (klávesová zkratka): kurzor začne uprostřed přijímače, místní zůstane, kde je.
    public mutating func enterAtCenter(parkLocal: CGPoint) -> Action {
        guard case .local = mode, !local.isEmpty, !remote.isEmpty else { return .none }
        return enter(CGPoint(x: remote.midX, y: remote.midY), park: parkLocal)
    }

    private mutating func enter(_ rp: CGPoint, park: CGPoint) -> Action {
        let clampedRemote = clampToRemote(rp)
        mode = .remote(clampedRemote)
        return .enterRemote(remotePoint: clampedRemote, parkLocal: park)
    }

    /// Pohyb myši v režimu přijímače (relativní delta z myši ovladače).
    /// `allowReturn == false` (držené tlačítko / modifikátor na přijímači) → kurzor se u hrany jen ořízne.
    public mutating func remoteMouseMoved(delta: CGVector, allowReturn: Bool = true) -> Action {
        guard case .remote(let current) = mode else { return .none }
        let next = CGPoint(x: current.x + delta.dx, y: current.y + delta.dy)
        let rv = remoteVirtual
        // Přepočet do virtuálního prostoru ovladače.
        let virtual = CGPoint(x: rv.minX + (next.x - remote.minX), y: rv.minY + (next.y - remote.minY))
        let edgeEps: CGFloat = 1
        var leave: CGPoint?
        switch placement.side {
        case .right:
            if next.x < remote.minX, virtual.y >= local.minY, virtual.y < local.maxY {
                leave = CGPoint(x: local.maxX - edgeEps, y: virtual.y)
            }
        case .left:
            if next.x >= remote.maxX, virtual.y >= local.minY, virtual.y < local.maxY {
                leave = CGPoint(x: local.minX, y: virtual.y)
            }
        case .below:
            if next.y < remote.minY, virtual.x >= local.minX, virtual.x < local.maxX {
                leave = CGPoint(x: virtual.x, y: local.maxY - edgeEps)
            }
        case .above:
            if next.y >= remote.maxY, virtual.x >= local.minX, virtual.x < local.maxX {
                leave = CGPoint(x: virtual.x, y: local.minY)
            }
        }
        if let leave, allowReturn {
            mode = .local
            return .returnLocal(localPoint: leave)
        }
        let clamped = clampToRemote(next)
        mode = .remote(clamped)
        return .moveRemote(clamped)
    }

    /// Okamžitý návrat do lokálního režimu (nouzový únik, výpadek spojení).
    public mutating func forceLocal() { mode = .local }

    public var isRemote: Bool { if case .remote = mode { return true } else { return false } }

    public var remotePoint: CGPoint? { if case .remote(let p) = mode { return p } else { return nil } }

    func clampToRemote(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, remote.minX), remote.maxX - 1),
                y: min(max(p.y, remote.minY), remote.maxY - 1))
    }
}
