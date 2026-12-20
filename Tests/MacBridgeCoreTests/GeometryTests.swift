import CoreGraphics
import Testing
@testable import MacBridgeCore

@Suite("Uspořádání obrazovek a přechod hranou")
struct GeometryTests {
    // Ovladač: dva displeje 2560×1440 vedle sebe → ohraničení 5120×1440.
    let local = CGRect(x: 0, y: 0, width: 5120, height: 1440)
    // Přijímač: 1920×1080, s vlastním (nenulovým) počátkem.
    let remote = CGRect(x: 0, y: 0, width: 1920, height: 1080)

    @Test func enterRightAndReturn() {
        var r = EdgeRouter(local: local, remote: remote, placement: Placement(side: .right, offset: 100))
        // Pohyb doprava uprostřed hrany, ale mimo překryv (y < 100) → nic.
        #expect(r.localMouseMoved(to: CGPoint(x: 5119, y: 50), delta: CGVector(dx: 5, dy: 0)) == .none)
        // V překryvu → vstup.
        let a = r.localMouseMoved(to: CGPoint(x: 5119, y: 600), delta: CGVector(dx: 5, dy: 0))
        #expect(a == .enterRemote(remotePoint: CGPoint(x: 0, y: 500), parkLocal: CGPoint(x: 5119, y: 600)))
        #expect(r.isRemote)
        // Pohyb na přijímači.
        #expect(r.remoteMouseMoved(delta: CGVector(dx: 30, dy: 10)) == .moveRemote(CGPoint(x: 30, y: 510)))
        // Návrat zpět přes levou hranu přijímače.
        let back = r.remoteMouseMoved(delta: CGVector(dx: -40, dy: 0))
        #expect(back == .returnLocal(localPoint: CGPoint(x: 5119, y: 610)))
        #expect(!r.isRemote)
    }

    @Test func noEnterWhenMovingAwayOrNotAtEdge() {
        var r = EdgeRouter(local: local, remote: remote, placement: .default)
        #expect(r.localMouseMoved(to: CGPoint(x: 5119, y: 10), delta: CGVector(dx: -3, dy: 0)) == .none)
        #expect(r.localMouseMoved(to: CGPoint(x: 4000, y: 10), delta: CGVector(dx: 3, dy: 0)) == .none)
        #expect(!r.isRemote)
    }

    @Test func remoteClampsAtFarEdges() {
        var r = EdgeRouter(local: local, remote: remote, placement: .default)
        _ = r.localMouseMoved(to: CGPoint(x: 5119, y: 10), delta: CGVector(dx: 1, dy: 0))
        #expect(r.remoteMouseMoved(delta: CGVector(dx: 99999, dy: -500)) == .moveRemote(CGPoint(x: 1919, y: 0)))
        #expect(r.remoteMouseMoved(delta: CGVector(dx: 0, dy: 99999)) == .moveRemote(CGPoint(x: 1919, y: 1079)))
    }

    @Test func returnOnlyWithinOverlap() {
        // Přijímač vyšší než ovladač – přechod zpět mimo překryv se jen ořízne.
        let tallRemote = CGRect(x: 0, y: 0, width: 1000, height: 3000)
        var r = EdgeRouter(local: CGRect(x: 0, y: 0, width: 1000, height: 1000), remote: tallRemote,
                           placement: Placement(side: .right, offset: -1000))
        _ = r.localMouseMoved(to: CGPoint(x: 999, y: 0), delta: CGVector(dx: 1, dy: 0))
        #expect(r.remotePoint == CGPoint(x: 0, y: 1000))
        _ = r.remoteMouseMoved(delta: CGVector(dx: 10, dy: 1500)) // y = 2500, mimo překryv
        #expect(r.remoteMouseMoved(delta: CGVector(dx: -50, dy: 0)) == .moveRemote(CGPoint(x: 0, y: 2500)))
        #expect(r.isRemote)
    }

    @Test func leftAboveBelow() {
        var left = EdgeRouter(local: local, remote: remote, placement: Placement(side: .left, offset: 0))
        #expect(left.localMouseMoved(to: CGPoint(x: 0, y: 20), delta: CGVector(dx: -2, dy: 0))
                == .enterRemote(remotePoint: CGPoint(x: 1919, y: 20), parkLocal: CGPoint(x: 0, y: 20)))
        #expect(left.remoteMouseMoved(delta: CGVector(dx: 5, dy: 0)) == .returnLocal(localPoint: CGPoint(x: 0, y: 20)))

        var above = EdgeRouter(local: local, remote: remote, placement: Placement(side: .above, offset: 1000))
        #expect(above.localMouseMoved(to: CGPoint(x: 500, y: 0), delta: CGVector(dx: 0, dy: -2)) == .none)
        #expect(above.localMouseMoved(to: CGPoint(x: 1500, y: 0), delta: CGVector(dx: 0, dy: -2))
                == .enterRemote(remotePoint: CGPoint(x: 500, y: 1079), parkLocal: CGPoint(x: 1500, y: 0)))
        #expect(above.remoteMouseMoved(delta: CGVector(dx: 0, dy: 3)) == .returnLocal(localPoint: CGPoint(x: 1500, y: 0)))

        var below = EdgeRouter(local: local, remote: remote, placement: Placement(side: .below, offset: 0))
        #expect(below.localMouseMoved(to: CGPoint(x: 10, y: 1439), delta: CGVector(dx: 0, dy: 4))
                == .enterRemote(remotePoint: CGPoint(x: 10, y: 0), parkLocal: CGPoint(x: 10, y: 1439)))
        #expect(below.remoteMouseMoved(delta: CGVector(dx: 0, dy: -1)) == .returnLocal(localPoint: CGPoint(x: 10, y: 1439)))
    }

    @Test func nonZeroRemoteOrigin() {
        // Přijímač s displejem vlevo od hlavního: ohraničení začíná na x = -1920.
        let r2 = CGRect(x: -1920, y: -200, width: 3840, height: 1280)
        var r = EdgeRouter(local: local, remote: r2, placement: Placement(side: .right, offset: 0))
        #expect(r.localMouseMoved(to: CGPoint(x: 5119, y: 300), delta: CGVector(dx: 1, dy: 0))
                == .enterRemote(remotePoint: CGPoint(x: -1920, y: 100), parkLocal: CGPoint(x: 5119, y: 300)))
        #expect(r.remoteMouseMoved(delta: CGVector(dx: -1, dy: 0)) == .returnLocal(localPoint: CGPoint(x: 5119, y: 300)))
    }

    @Test func placementChangeAtRuntime() {
        var r = EdgeRouter(local: local, remote: remote, placement: .default)
        r.placement = Placement(side: .below, offset: 200)
        #expect(r.localMouseMoved(to: CGPoint(x: 5119, y: 10), delta: CGVector(dx: 2, dy: 0)) == .none)
        #expect(r.localMouseMoved(to: CGPoint(x: 300, y: 1439), delta: CGVector(dx: 0, dy: 2))
                == .enterRemote(remotePoint: CGPoint(x: 100, y: 0), parkLocal: CGPoint(x: 300, y: 1439)))
    }

    @Test func forceLocal() {
        var r = EdgeRouter(local: local, remote: remote, placement: .default)
        _ = r.localMouseMoved(to: CGPoint(x: 5119, y: 10), delta: CGVector(dx: 1, dy: 0))
        r.forceLocal()
        #expect(!r.isRemote)
        #expect(r.remoteMouseMoved(delta: CGVector(dx: 1, dy: 1)) == .none)
    }

    @Test func snapping() {
        let l = CGSize(width: 1000, height: 600)
        let rs = CGSize(width: 800, height: 500)
        #expect(Placement.snapped(local: l, remote: rs, draggedOrigin: CGPoint(x: 1100, y: 50)) == Placement(side: .right, offset: 50))
        #expect(Placement.snapped(local: l, remote: rs, draggedOrigin: CGPoint(x: -900, y: -20)) == Placement(side: .left, offset: -20))
        #expect(Placement.snapped(local: l, remote: rs, draggedOrigin: CGPoint(x: 120, y: -560)) == Placement(side: .above, offset: 120))
        #expect(Placement.snapped(local: l, remote: rs, draggedOrigin: CGPoint(x: 100, y: 700)) == Placement(side: .below, offset: 100))
        // Offset se ořízne, aby zůstal překryv alespoň 40 bodů.
        #expect(Placement.snapped(local: l, remote: rs, draggedOrigin: CGPoint(x: 1500, y: 600)) == Placement(side: .right, offset: 560))
        #expect(Placement.snapped(local: l, remote: rs, draggedOrigin: CGPoint(x: 1500, y: -600)) == Placement(side: .right, offset: -460))
    }

    @Test func remoteVirtualRect() {
        let l = CGRect(x: 0, y: 0, width: 100, height: 50)
        let s = CGSize(width: 40, height: 30)
        #expect(Placement(side: .right, offset: 5).remoteVirtualRect(local: l, remoteSize: s) == CGRect(x: 100, y: 5, width: 40, height: 30))
        #expect(Placement(side: .left, offset: 5).remoteVirtualRect(local: l, remoteSize: s) == CGRect(x: -40, y: 5, width: 40, height: 30))
        #expect(Placement(side: .above, offset: 7).remoteVirtualRect(local: l, remoteSize: s) == CGRect(x: 7, y: -30, width: 40, height: 30))
        #expect(Placement(side: .below, offset: 7).remoteVirtualRect(local: l, remoteSize: s) == CGRect(x: 7, y: 50, width: 40, height: 30))
    }
}
