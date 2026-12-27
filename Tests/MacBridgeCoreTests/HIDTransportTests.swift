import Foundation
import Testing
@testable import MacBridgeCore

private func mouse(_ buttons: UInt8, _ values: Int8...) -> HIDReport { .mouse(Data([buttons] + values.map(UInt8.init(bitPattern:)))) }
private let key = HIDReport.keyboard(Data([0, 0, 4, 0, 0, 0, 0, 0]))

@Suite("Fronta Bluetooth klávesnice a myši (0.1.6)")
struct HIDOutboxTests {
    private let host = UUID()

    private func queued(_ reports: [HIDReport], capacity: Int = 128) -> [HIDReport] {
        var o = HIDOutbox(capacity: capacity)
        for r in reports { _ = o.enqueue([r], to: host, now: 0) }
        var out: [HIDReport] = []
        while let f = o.first { out.append(f.report); o.removeFirst() }
        return out
    }

    @Test func motionIsMergedOnAllAxes() {
        #expect(queued([mouse(1, 10, -5, 1, 2), mouse(1, 20, -5, 0, -4), mouse(1, 1, 0, 0, 0)]) == [mouse(1, 31, -10, 1, -2)])
    }

    @Test func mergeStopsAtReportRange() {
        #expect(queued([mouse(0, 100, 0, 0, 0), mouse(0, 27, 0, 0, 0)]) == [mouse(0, 127, 0, 0, 0)])
        #expect(queued([mouse(0, 100, 0, 0, 0), mouse(0, 28, 0, 0, 0)]).count == 2)
        #expect(queued([mouse(0, 0, -127, 0, 0), mouse(0, 0, -1, 0, 0)]).count == 2)
        #expect(queued([mouse(0, 0, 0, 0, 127), mouse(0, 5, 0, 0, 1)]).count == 2)
    }

    @Test func totalMotionIsPreserved() {
        let steps = (0..<500).map { Int8(($0 * 37) % 255 - 127) }
        let sum = queued(steps.map { mouse(0, $0, 0, 0, 0) }, capacity: 1000).reduce(0) {
            guard case .mouse(let d) = $1 else { return $0 }
            return $0 + Int(Int8(bitPattern: d[1]))
        }
        #expect(sum == steps.reduce(0) { $0 + Int($1) })
    }

    /// Stisk i puštění musí zůstat na místě, kde nastaly.
    @Test func buttonChangesAreNeverMerged() {
        let drag = [mouse(0, 5, 0, 0, 0), mouse(1, 0, 0, 0, 0), mouse(1, 5, 0, 0, 0), mouse(0, 0, 0, 0, 0), mouse(0, 50, 0, 0, 0)]
        #expect(queued(drag) == drag)
    }

    @Test func keysAndOtherHostsKeepOrder() {
        #expect(queued([mouse(0, 1, 0, 0, 0), key, mouse(0, 1, 0, 0, 0)]).count == 3)
        #expect(queued([key, key]).count == 2)
        var o = HIDOutbox()
        let other = UUID()
        _ = o.enqueue([mouse(0, 1, 0, 0, 0)], to: host, now: 0)
        _ = o.enqueue([mouse(0, 1, 0, 0, 0)], to: other, now: 0)
        #expect(o.count == 2)
        o.removeAll(for: host)
        #expect(o.count == 1 && o.first?.host == other)
    }

    @Test func overflowIsAllOrNothing() {
        var o = HIDOutbox(capacity: 3)
        let filled = o.enqueue([key, key], to: host, now: 0)
        let tooMany = o.enqueue([key, key], to: host, now: 0)
        #expect(filled && !tooMany && o.count == 2)
        let last = o.enqueue([mouse(0, 1, 0, 0, 0)], to: host, now: 0)
        let merged = o.enqueue([mouse(0, 1, 0, 0, 0)], to: host, now: 0) // plná fronta, ale pohyb se sloučí
        #expect(last && merged && o.count == 3)
        o.clear()
        #expect(o.isEmpty)
    }

    /// Neustálý pohyb nesmí zaseknutou frontu omlazovat.
    @Test func mergingDoesNotHideStall() {
        var o = HIDOutbox(maxAge: 1)
        for i in 0...11 { _ = o.enqueue([mouse(0, 1, 0, 0, 0)], to: host, now: Double(i) * 0.1) }
        #expect(o.count == 1)
        #expect(!o.isStalled(now: 0.9))
        #expect(o.isStalled(now: 1.1))
    }
}

@Suite("Zápis do služby přijímače (0.1.6)")
struct WriteGateTests {
    @Test func onlyActiveControllerMayWrite() {
        let active = UUID()
        #expect(WriteGate.accepts(sender: active, active: active))
        #expect(!WriteGate.accepts(sender: UUID(), active: active))
        #expect(!WriteGate.accepts(sender: active, active: nil))
    }
}
