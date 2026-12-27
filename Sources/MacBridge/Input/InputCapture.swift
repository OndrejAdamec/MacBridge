import AppKit
import CoreGraphics
import Darwin
import Foundation
import MacBridgeCore

/// Zachytávání vstupu na ovladači pomocí CGEventTap.
///
/// Bezpečnostní zásady:
/// - tap existuje jen když uživatel zapnul sdílení,
/// - nouzová zkratka ⌃⌥⌘ Esc se vyhodnocuje jako první a vždy vrací vstup lokálně,
/// - o režimu rozhoduje výhradně `CaptureStateMachine`; jeho efekty se provádějí pod zámkem,
///   takže se souběžné přechody (tap vs. failback z jiného vlákna) nemohou proplést,
/// - zastavení a nouzový návrat připojí kurzor vždy (idempotentně), i když stav tvrdí „lokálně“,
/// - žádná událost se neukládá ani neloguje.
final class InputCapture {
    struct Callbacks {
        /// Okamžitě odeslat (tlačítka, klávesy, scroll, řídicí zprávy). Nesmí synchronně volat zpět do InputCapture.
        var send: (SecureMessage) -> Void
        /// Pohyb – smí se slučovat (posílá se jen poslední pozice).
        var move: (SecureMessage) -> Void
        /// Vstup pro Bluetooth klávesnici a myš (jen v režimu HID).
        var hid: (HIDInput) -> Void
        var modeChanged: (_ remote: Bool, _ reason: String?) -> Void
        /// Uživatel stiskl nouzovou zkratku.
        var emergency: () -> Void
    }

    private let lock = NSLock()
    private var machine: CaptureStateMachine
    private let callbacks: Callbacks

    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var stopped = false

    init(local: CGRect, remote: CGRect, placement: Placement, callbacks: Callbacks) {
        machine = CaptureStateMachine(local: local, remote: remote, placement: placement)
        self.callbacks = callbacks
    }

    var isRunning: Bool { lock.withLock { tap != nil } }
    var isRemote: Bool { lock.withLock { machine.isRemote } }

    // MARK: Řízení

    /// Vytvoří event tap. Vrací false, pokud systém tap nepovolil (chybí oprávnění).
    func start() -> Bool {
        if isRunning { return true }
        let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                    .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                                    .otherMouseDown, .otherMouseUp, .otherMouseDragged,
                                    .scrollWheel, .keyDown, .keyUp, .flagsChanged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: inputCaptureCallback, userInfo: userInfo)
        else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        lock.withLock { self.tap = tap; self.stopped = false }
        CursorSafety.install()
        // Vlákno drží silnou referenci na self, dokud běží – callback nikdy nesáhne na uvolněný objekt.
        let thread = Thread { [self] in
            let rl = CFRunLoopGetCurrent()
            lock.withLock { runLoop = rl }
            CFRunLoopAddSource(rl, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            // Smyčka s timeoutem: stop() funguje, i kdyby přišel dřív, než se uloží runLoop.
            while !lock.withLock({ stopped }) {
                CFRunLoopRunInMode(.defaultMode, 0.25, false)
            }
            CFRunLoopRemoveSource(rl, source, .commonModes)
        }
        thread.name = "MacBridge.EventTap"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    func stop() {
        forceLocal(reason: nil, unconditionalAttach: true)
        let (tap, rl) = lock.withLock { () -> (CFMachPort?, CFRunLoop?) in
            let t = (self.tap, self.runLoop)
            self.tap = nil; self.runLoop = nil; self.stopped = true
            return t
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let rl { CFRunLoopStop(rl) }
    }

    func update(local: CGRect, remote: CGRect, placement: Placement) {
        lock.withLock { machine.updateGeometry(local: local, remote: remote, placement: placement) }
    }

    /// Smí kurzor přejít na přijímač? (spojení navázáno, přijímač přijímá, sdílení zapnuto)
    func setCanEnter(_ value: Bool) {
        lock.withLock { apply(machine.setCanEnter(value, reason: "Přijímač není připraven – návrat na tento Mac.")) }
    }

    /// Bezpečný návrat na lokální vstup – volatelné z libovolného vlákna, idempotentní.
    /// `unconditionalAttach`: připojit kurzor k myši i tehdy, když stav tvrdí „lokálně“ (stop, nouze).
    func forceLocal(reason: String?, unconditionalAttach: Bool = false) {
        lock.withLock {
            let effects = machine.exitToLocal(reason: reason, warpTo: nil)
            apply(effects)
            if unconditionalAttach && effects.isEmpty { CursorSafety.attach() }
        }
    }

    func setUsesHID(_ on: Bool) { lock.withLock { apply(machine.setUsesHID(on)) } }

    func noteRemoteCursor(_ p: CGPoint) { lock.withLock { machine.noteRemoteCursor(p) } }

    /// Kontrola zdraví tapu (volat periodicky z jiného vlákna).
    func checkHealth() {
        guard let tap = lock.withLock({ self.tap }) else { return }
        if !CGEvent.tapIsEnabled(tap: tap) {
            forceLocal(reason: "Systém vypnul zachytávání vstupu – návrat na tento Mac.", unconditionalAttach: true)
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }

    /// Provede efekty stavového automatu. Volat POUZE pod `lock`.
    private func apply(_ effects: [CaptureStateMachine.Effect]) {
        for e in effects {
            switch e {
            case .detachCursor(let park):
                CGWarpMouseCursorPosition(park)
                CursorSafety.detach()
            case .attachCursor(let point):
                CursorSafety.attach()
                if let point { CGWarpMouseCursorPosition(point) }
            case .send(let m): callbacks.send(m)
            case .move(let m): callbacks.move(m)
            case .hid(let input): callbacks.hid(input)
            case let .modeChanged(remote, reason): callbacks.modeChanged(remote, reason)
            }
        }
    }

    // MARK: Zpracování událostí (vlákno event tapu)

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = lock.withLock({ self.tap }) { CGEvent.tapEnable(tap: tap, enable: true) }
            forceLocal(reason: "Zachytávání bylo přerušeno systémem – návrat na tento Mac.", unconditionalAttach: true)
            return Unmanaged.passUnretained(event)
        }

        // 1) Nouzový únik má vždy přednost.
        if type == .keyDown {
            let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            if EmergencyEscape.matches(keyCode: keyCode, flags: event.flags.rawValue, isDown: true) {
                forceLocal(reason: "Nouzový návrat (\(EmergencyEscape.displayString)).", unconditionalAttach: true)
                callbacks.emergency()
                return nil
            }
        }

        return lock.withLock { () -> Unmanaged<CGEvent>? in
            if type == .keyDown || type == .keyUp {
                let (pass, effects) = machine.key(UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)),
                                                  down: type == .keyDown, flags: event.flags.rawValue,
                                                  autorepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
                apply(effects)
                return pass ? Unmanaged.passUnretained(event) : nil
            }
            if !machine.isRemote {
                guard type == .mouseMoved else { return Unmanaged.passUnretained(event) }
                let delta = CGVector(dx: CGFloat(event.getIntegerValueField(.mouseEventDeltaX)),
                                     dy: CGFloat(event.getIntegerValueField(.mouseEventDeltaY)))
                let (pass, effects) = machine.localMouseMoved(to: event.location, delta: delta,
                                                              buttonsDown: anyMouseButtonDown(),
                                                              flags: event.flags.rawValue)
                apply(effects)
                return pass ? Unmanaged.passUnretained(event) : nil
            }
            apply(remoteEffects(type: type, event: event))
            return nil // v režimu přijímače se lokálně nedoručí nic (výjimka: uvolnění kláves výše)
        }
    }

    /// Volá se pod zámkem.
    private func remoteEffects(type: CGEventType, event: CGEvent) -> [CaptureStateMachine.Effect] {
        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            return machine.remoteMouseMoved(dx: event.getIntegerValueField(.mouseEventDeltaX),
                                            dy: event.getIntegerValueField(.mouseEventDeltaY), raw: rawMotion(event))
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
            let down = type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown
            return machine.remoteButton(UInt8(clamping: event.getIntegerValueField(.mouseEventButtonNumber)), down: down,
                                        clickState: UInt8(clamping: event.getIntegerValueField(.mouseEventClickState)))
        case .scrollWheel:
            return machine.remoteInput(.scroll(
                lineDelta1: Int16(clamping: event.getIntegerValueField(.scrollWheelEventDeltaAxis1)),
                lineDelta2: Int16(clamping: event.getIntegerValueField(.scrollWheelEventDeltaAxis2)),
                pointDelta1: Int16(clamping: event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)),
                pointDelta2: Int16(clamping: event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)),
                continuous: event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0,
                phase: UInt8(clamping: event.getIntegerValueField(.scrollWheelEventScrollPhase)),
                momentumPhase: UInt8(clamping: event.getIntegerValueField(.scrollWheelEventMomentumPhase))))
        case .flagsChanged:
            return machine.remoteInput(.flagsChanged(keyCode: UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)),
                                                     flags: event.flags.rawValue))
        default:
            return []
        }
    }

    /// Pohyb bez akcelerace tohoto Macu; některé zdroje ho neuvádějí, pak platí běžný pohyb.
    private func rawMotion(_ event: CGEvent) -> CGVector? {
        guard machine.usesHID, let fx = CGEventField(rawValue: 170), let fy = CGEventField(rawValue: 171) else { return nil }
        let v = CGVector(dx: event.getDoubleValueField(fx), dy: event.getDoubleValueField(fy))
        return v == .zero || !v.dx.isFinite || !v.dy.isFinite ? nil : v
    }

    /// Jakékoliv tlačítko myši (vč. bočních tlačítek MX Master) držené lokálně.
    private func anyMouseButtonDown() -> Bool {
        NSEvent.pressedMouseButtons != 0
    }
}

/// Jediné místo, které odpojuje/připojuje kurzor od myši, plus pojistky pro ukončení procesu.
enum CursorSafety {
    private static let lock = NSLock()
    private static var detached = false
    private static var installed = false
    private static var signalSources: [DispatchSourceSignal] = []

    static func detach() {
        lock.withLock { detached = true }
        CGAssociateMouseAndMouseCursorPosition(0)
    }

    static func attach() {
        lock.withLock { detached = false }
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    /// Pojistky: atexit a SIGTERM/SIGINT/SIGHUP vždy připojí kurzor zpět.
    /// (Tvrdý pád – SIGKILL/SIGSEGV – zachytit bezpečně nelze; viz README.)
    static func install() {
        let first = lock.withLock { () -> Bool in defer { installed = true }; return !installed }
        guard first else { return }
        atexit { CGAssociateMouseAndMouseCursorPosition(1) }
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler {
                CGAssociateMouseAndMouseCursorPosition(1)
                exit(128 + sig)
            }
            src.resume()
            signalSources.append(src)
        }
    }
}

private func inputCaptureCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                  userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let capture = Unmanaged<InputCapture>.fromOpaque(userInfo).takeUnretainedValue()
    return capture.handle(type: type, event: event)
}
