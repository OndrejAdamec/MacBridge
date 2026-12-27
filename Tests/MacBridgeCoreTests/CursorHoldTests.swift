import CoreGraphics
import Testing
@testable import MacBridgeCore

@Suite("Držení místního kurzoru při ovládání přijímače")
struct CursorHoldTests {
    private let park = CGPoint(x: 1727, y: 400)

    /// Zaparkovaný kurzor po prvním potvrzení.
    private func settled(at now: Double = 100) -> CursorHold {
        var hold = CursorHold()
        hold.pin(at: park, now: now)
        _ = hold.correction(cursor: park, now: now + CursorHold.confirmDelay)
        return hold
    }

    @Test func nothingIsHeldLocally() {
        var hold = CursorHold()
        #expect(hold.correction(cursor: CGPoint(x: 5, y: 5), now: 1) == nil)
    }

    @Test func parkingIsConfirmedShortlyAfterEntering() {
        var hold = CursorHold()
        hold.pin(at: park, now: 100)
        #expect(hold.correction(cursor: park, now: 100.001) == nil)
        #expect(hold.correction(cursor: park, now: 100 + CursorHold.confirmDelay) == park)
    }

    @Test func movedCursorIsPutBack() {
        var hold = settled()
        #expect(hold.correction(cursor: CGPoint(x: 1700, y: 410), now: 100.2) == park)
    }

    @Test func roundingIsNotTreatedAsMovement() {
        var hold = settled()
        #expect(hold.correction(cursor: CGPoint(x: 1726.2, y: 400.6), now: 100.2) == nil)
    }

    @Test func correctionsAreRateLimited() {
        var hold = settled()
        let away = CGPoint(x: 1600, y: 400)
        #expect(hold.correction(cursor: away, now: 100.2) == park)
        #expect(hold.correction(cursor: away, now: 100.201) == nil)
        #expect(hold.correction(cursor: away, now: 100.2 + CursorHold.minGap * 1.5) == park)
    }

    @Test func detachmentIsRenewedLongBeforeItExpires() {
        var hold = settled()
        var lastWarp = 100 + CursorHold.confirmDelay
        var longest = 0.0
        for step in 1...600 {
            let now = 100 + CursorHold.confirmDelay + Double(step) * 0.05
            if hold.correction(cursor: park, now: now) != nil {
                longest = max(longest, now - lastWarp)
                lastWarp = now
            }
        }
        #expect(longest > 0)
        #expect(longest < CursorHold.detachInterval / 2)
    }

    @Test func releaseStopsHolding() {
        var hold = settled()
        hold.release()
        #expect(hold.correction(cursor: .zero, now: 200) == nil)
    }
}
