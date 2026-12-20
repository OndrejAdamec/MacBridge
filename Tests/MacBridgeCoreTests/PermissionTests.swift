import Foundation
import Testing
@testable import MacBridgeCore

/// Nahrávací náhrada: zaznamená, na co se aplikace systému ptala.
private final class RecordingProbe: PermissionProbe {
    var ax: Bool
    var listen: Bool
    var post: Bool
    private(set) var calls: [PermissionKind] = []

    init(ax: Bool = false, listen: Bool = false, post: Bool = false) {
        self.ax = ax; self.listen = listen; self.post = post
    }

    func accessibilityForAllApps() -> Bool { calls.append(.accessibility); return ax }
    func listenEventAccess() -> Bool { calls.append(.inputMonitoring); return listen }
    func postEventAccess() -> Bool { calls.append(.postEvents); return post }
}

@Suite("Oprávnění podle role (macOS 27.3+, přijímač bez AX)")
struct PermissionTests {
    @Test func receiverQueriesOnlyPostEventAccess() {
        let probe = RecordingProbe(ax: true, listen: true, post: true)
        let s = PermissionSnapshot.read(role: .receiver, probe: probe)
        #expect(probe.calls == [.postEvents])
        #expect(s.required == [.postEvents])
        #expect(s.granted.keys.sorted { $0.rawValue < $1.rawValue } == [.postEvents])
        #expect(s.isReady)
    }

    @Test func receiverIgnoresAccessibilityEvenWhenGranted() {
        // Dřívější chyba: přijímač byl „připraven“ díky AXIsProcessTrusted() (accessibility || postEvents).
        let probe = RecordingProbe(ax: true, listen: true, post: false)
        let s = PermissionSnapshot.read(role: .receiver, probe: probe)
        #expect(!s.isReady)
        #expect(s.missing == [.postEvents])
        #expect(!probe.calls.contains(.accessibility))
        #expect(!probe.calls.contains(.inputMonitoring))
    }

    @Test func receiverShowsSingleRow() {
        #expect(PermissionRequirements.required(for: .receiver).count == 1)
    }

    @Test func controllerQueriesAccessibilityAndInputMonitoringOnly() {
        let probe = RecordingProbe(ax: true, listen: true, post: false)
        let s = PermissionSnapshot.read(role: .controller, probe: probe)
        #expect(probe.calls == [.accessibility, .inputMonitoring])
        #expect(s.isReady)
    }

    @Test(arguments: [(false, false), (true, false), (false, true)])
    func controllerNeedsBoth(ax: Bool, listen: Bool) {
        let s = PermissionSnapshot.read(role: .controller, probe: RecordingProbe(ax: ax, listen: listen, post: true))
        #expect(!s.isReady)
        #expect(!PermissionGuard.canArm(s))
        #expect(s.czechMissingSummary != nil)
    }

    @Test func requestsAreRoleScoped() {
        #expect(PermissionRequirements.canRequest(.postEvents, role: .receiver))
        #expect(!PermissionRequirements.canRequest(.accessibility, role: .receiver))
        #expect(!PermissionRequirements.canRequest(.inputMonitoring, role: .receiver))
        #expect(PermissionRequirements.canRequest(.accessibility, role: .controller))
        #expect(PermissionRequirements.canRequest(.inputMonitoring, role: .controller))
        #expect(!PermissionRequirements.canRequest(.postEvents, role: .controller))
    }

    @Test func unknownStateIsNeverReady() {
        for role in DeviceRole.allCases {
            let s = PermissionSnapshot.unknown(role: role)
            #expect(!s.isReady)
            #expect(!PermissionGuard.canArm(s))
        }
    }

    @Test func roleSwitchChangesQueriedPermissions() {
        let probe = RecordingProbe(ax: true, listen: true, post: true)
        _ = PermissionSnapshot.read(role: .controller, probe: probe)
        let before = probe.calls.count
        _ = PermissionSnapshot.read(role: .receiver, probe: probe)
        #expect(Array(probe.calls.dropFirst(before)) == [.postEvents])
    }

    @Test func revocationDisarmsReceiving() {
        let probe = RecordingProbe(post: true)
        let ok = PermissionSnapshot.read(role: .receiver, probe: probe)
        #expect(PermissionGuard.disarmReason(armed: true, snapshot: ok) == nil)
        probe.post = false
        let revoked = PermissionSnapshot.read(role: .receiver, probe: probe)
        let reason = PermissionGuard.disarmReason(armed: true, snapshot: revoked)
        #expect(reason?.contains("Přijímání vypnuto") == true)
        #expect(reason?.contains("Zpřístupnění") == false)
        // Nezapnutý režim se nemění.
        #expect(PermissionGuard.disarmReason(armed: false, snapshot: revoked) == nil)
    }

    @Test func revocationDisarmsSharing() {
        let probe = RecordingProbe(ax: true, listen: true)
        probe.ax = false
        let s = PermissionSnapshot.read(role: .controller, probe: probe)
        #expect(PermissionGuard.disarmReason(armed: true, snapshot: s)?.contains("Sdílení vypnuto") == true)
    }

    @Test func receiverMessagesNeverMentionAccessibility() {
        let s = PermissionSnapshot.unknown(role: .receiver)
        let msg = s.czechMissingSummary ?? ""
        #expect(!msg.contains("Zpřístupnění"))
        #expect(!msg.contains("Sledování vstupu"))
    }
}
