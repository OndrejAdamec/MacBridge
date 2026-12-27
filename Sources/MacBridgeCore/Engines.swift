import Foundation

// Protokolová logika obou stran nezávislá na přenosu (BLE) a na systémovém vstupu.
// Aplikace jen doručuje zprávy, volá `tick` a provádí výstupy.

public enum EngineOutput: Equatable {
    /// Odeslat zprávu protějšku.
    case send(LinkMessage)
    /// Přehrát vstupní událost (jen přijímač).
    case inject(SecureMessage)
    /// Zobrazit kód k porovnání.
    case pairingCode(code: String, peerName: String)
    /// Párování dokončeno – OBĚ strany potvrdily shodu kódu. Teprve teď se protějšek uloží.
    case trust(TrustedPeer)
    /// Protějšek potvrdil shodu kódu (autentizovaně), čeká se na místního uživatele.
    case peerConfirmedPairing
    /// Párování skončilo bez uložení důvěry (odmítnutí, vypršení, odpojení, chyba).
    case pairingAborted(reason: String)
    case sessionEstablished(peerKey: Data)
    case remoteDisplay(x: Double, y: Double, width: Double, height: Double, name: String)
    case receiverAccepting(Bool)
    /// Přijímač používá režim Bluetooth klávesnice a myši.
    case receiverHID(accepting: Bool)
    /// Poloha kurzoru na přijímači (režim HID).
    case remoteCursor(x: Float, y: Float)
    /// Přijímač v režimu HID: začít/přestat hlásit polohu kurzoru.
    case watchCursor(Bool)
    /// Přijímač v režimu HID: umístit kurzor ke hraně, přes kterou uživatel přejel.
    case placeCursor(x: Float, y: Float)
    /// Ovladač se musí okamžitě vrátit na lokální vstup.
    case failback(reason: String)
    /// Ukončit spojení (např. nedůvěryhodný protějšek).
    case disconnect(reason: String)
    /// Spojení se odmlčelo – zrušit ho a hned navázat znovu (protějšek zůstává důvěryhodný).
    case reconnect(reason: String)
    case info(String)
}

/// Stav rozpracovaného párování sdílený oběma stranami: důvěra se uloží až po
/// potvrzení místním uživatelem I autentizovaném potvrzení protějšku (v libovolném pořadí).
struct PendingConfirmation {
    var local = false
    var peer = false
    var both: Bool { local && peer }
}

// MARK: - Přijímač

public final class ReceiverEngine {
    private let identity: DeviceIdentity
    private let name: String
    private let isTrusted: (Data) -> Bool

    private var pairingUntil: TimeInterval?
    private var responder: PairingResponder?
    private var confirmation = PendingConfirmation()
    private var channel: SecureChannel?
    private var watchdog = LinkWatchdog(timeout: SafetyTimings.receiverRelease)
    private var held = HeldInputState()
    private var pointer: (x: Float, y: Float) = (0, 0)
    private var display: SecureMessage?
    /// Poslední okamžik, kdy připojené zařízení mělo důvod držet místo (připojení, párování, ověřená zpráva).
    private var linkActiveAt: TimeInterval?

    /// Uživatel povolil přijímání vstupu (a aplikace má oprávnění).
    public private(set) var accepting = false
    private let inputMode: ReceiverInputMode

    public init(identity: DeviceIdentity, name: String, inputMode: ReceiverInputMode = .events,
                isTrusted: @escaping (Data) -> Bool) {
        self.identity = identity
        self.name = name
        self.inputMode = inputMode
        self.isTrusted = isTrusted
    }

    public var hasSession: Bool { channel?.peerConfirmed == true }
    public var sessionPeerKey: Data? { channel?.peerIdentityKey }
    public var isPairingWindowOpen: Bool { pairingUntil != nil }
    public var isPairingInProgress: Bool { responder != nil }
    public var heldState: HeldInputState { held }

    /// Ovladač se připojil (BLE). Od této chvíle běží lhůta na ověření.
    public func connected(now: TimeInterval) { linkActiveAt = now }

    public func openPairingWindow(now: TimeInterval) {
        pairingUntil = now + SafetyTimings.pairingWindow
        clearPending()
    }

    private func clearPending() {
        responder = nil
        confirmation = PendingConfirmation()
    }

    private func closePairingWindow() {
        pairingUntil = nil
        clearPending()
    }

    /// Ukončí rozpracované párování bez uložení důvěry.
    private func abortPairing(_ reason: String, notifyPeer: Bool) -> [EngineOutput] {
        let wasPairing = responder != nil || pairingUntil != nil
        closePairingWindow()
        guard wasPairing else { return [] }
        return (notifyPeer ? [.send(.pairReject(reason: reason))] : []) + [.pairingAborted(reason: reason)]
    }

    public func setAccepting(_ value: Bool) -> [EngineOutput] {
        accepting = value
        var out = value ? [] : releaseAll()
        out += sendState()
        if !value, inputMode == .bluetoothHID { out.append(.watchCursor(false)) }
        return out
    }

    /// V režimu HID se `receiverState` hlásí vždy jako „nepřijímá“: starší ovladač, který režim nezná,
    /// tak nezačne posílat události, které by se tu nepřehrály. `hidState` musí jít první.
    private func sendState() -> [EngineOutput] {
        switch inputMode {
        case .events: return sendSecure(.receiverState(accepting: accepting))
        case .bluetoothHID: return sendSecure(.hidState(accepting: accepting)) + sendSecure(.receiverState(accepting: false))
        }
    }

    /// Poslat ovladači polohu kurzoru (jen režim HID a jen se svolením uživatele).
    public func reportCursor(x: Double, y: Double) -> [EngineOutput] {
        guard inputMode == .bluetoothHID, accepting else { return [] }
        return sendSecure(.cursor(x: Float(x), y: Float(y)))
    }

    public func setDisplay(x: Double, y: Double, width: Double, height: Double) -> [EngineOutput] {
        display = .displayInfo(x: x, y: y, width: width, height: height, name: name)
        return display.map { sendSecure($0) } ?? []
    }

    /// Uživatel na přijímači potvrdil, že se kódy shodují.
    public func confirmPairing() -> [EngineOutput] {
        guard let r = responder, r.result != nil, !confirmation.local, let msg = r.confirmationMessage() else { return [] }
        confirmation.local = true
        // Uložit důvěru (pokud už potvrdil i protějšek) DŘÍV, než odejde naše potvrzení –
        // protějšek pak může okamžitě zahájit relaci a ta musí najít uložený klíč.
        let finished = finishPairingIfBothConfirmed()
        let trust = finished.filter { if case .trust = $0 { return true } else { return false } }
        let rest = finished.filter { if case .trust = $0 { return false } else { return true } }
        return trust + [.send(msg)] + rest
    }

    public func rejectPairing() -> [EngineOutput] {
        abortPairing("Uživatel na přijímači párování zrušil.", notifyPeer: true)
    }

    private func finishPairingIfBothConfirmed() -> [EngineOutput] {
        guard confirmation.both, let result = responder?.result else { return [] }
        let peer = TrustedPeer(publicKey: result.peerIdentityKey, name: result.peerName)
        closePairingWindow()
        return [.trust(peer)]
    }

    public func handle(_ message: LinkMessage, now: TimeInterval) -> [EngineOutput] {
        switch message {
        case .pairCommit(let commit):
            guard let until = pairingUntil, now <= until else {
                return [.send(.pairReject(reason: "Na přijímači není povoleno párování."))]
            }
            let r = PairingResponder(identity: identity, name: name)
            responder = r
            confirmation = PendingConfirmation()
            guard let reply = try? r.handle(commit: commit) else { return [] }
            return [.send(reply)]
        case .pairReveal(let reveal):
            guard let r = responder else { return [] }
            do {
                try r.handle(reveal: reveal)
            } catch {
                return abortPairing("Ověření párování selhalo.", notifyPeer: true)
            }
            guard let result = r.result else { return [] }
            return [.pairingCode(code: result.code, peerName: result.peerName)]
        case .pairConfirm(let tag):
            guard let r = responder, r.result != nil else { return [] }
            guard r.verifyPeerConfirmation(tag) else {
                return abortPairing("Neplatné potvrzení párování.", notifyPeer: true)
            }
            confirmation.peer = true
            return [.peerConfirmedPairing] + finishPairingIfBothConfirmed()
        case .pairReject(let reason):
            return abortPairing(reason, notifyPeer: false)
        case .sessionInit(let m):
            do {
                let (reply, ch) = try SessionResponder.handle(initMessage: m, identity: identity, isTrusted: isTrusted)
                // Nahrazení relace: nejdřív uvolnit vše držené ze staré relace (a skutečně to přehrát).
                let released = releaseAll()
                channel = ch
                watchdog.reset()
                // Ověřený ovladač začíná znovu – lhůta ze staré relace ho nesmí odpojit před zprávou hello.
                if linkActiveAt != nil { linkActiveAt = now }
                return released + [.send(reply)]
            } catch {
                return [.send(.sessionReject(reason: "Ovladač není spárovaný s tímto Macem.")),
                        .disconnect(reason: "Nedůvěryhodné zařízení")]
            }
        case let .secure(counter, sealed):
            guard let channel, let msg = try? channel.open(counter: counter, sealed: sealed) else { return [] }
            watchdog.noteActivity(at: now)
            if linkActiveAt != nil { linkActiveAt = now }
            return handleSecure(msg, peer: channel.peerIdentityKey)
        case .pairResponse, .sessionAccept, .sessionReject:
            return []
        }
    }

    private func handleSecure(_ msg: SecureMessage, peer: Data) -> [EngineOutput] {
        switch msg {
        case .hello:
            var out: [EngineOutput] = [.sessionEstablished(peerKey: peer)]
            if let display { out += sendSecure(display) }
            out += sendState()
            return out
        case .heartbeat(let seq):
            return sendSecure(.heartbeatAck(seq: seq))
        case .leave, .releaseAll:
            return releaseAll() + (inputMode == .bluetoothHID ? [.watchCursor(false)] : [])
        case .displayInfo, .receiverState, .heartbeatAck, .hidState, .cursor:
            return []
        case .watchCursor(let on):
            return inputMode == .bluetoothHID && (accepting || !on) ? [.watchCursor(on)] : []
        default:
            guard msg.isInputEvent, accepting else { return [] }
            guard inputMode == .events else {
                // Klávesy a myš přicházejí jako Bluetooth příslušenství; tudy se nesmí přehrát nic.
                if case let .enter(x, y) = msg, x.isFinite, y.isFinite { return [.placeCursor(x: x, y: y)] }
                return []
            }
            switch msg {
            case let .mouseMove(x, y, _, _), let .enter(x, y), let .mouseButton(_, _, _, x, y):
                pointer = (x, y)
            default: break
            }
            return held.apply(msg) ? [.inject(msg)] : []
        }
    }

    /// Volat periodicky (např. 10×/s).
    public func tick(now: TimeInterval) -> [EngineOutput] {
        var out: [EngineOutput] = []
        if let until = pairingUntil, now > until {
            out += abortPairing("Okno pro párování vypršelo.", notifyPeer: responder != nil)
        }
        if watchdog.isExpired(at: now), !held.isEmpty {
            out += releaseAll()
            out.append(.info("Spojení se odmlčelo – držené klávesy uvolněny."))
        }
        // Přijímač obsluhuje jediného ovladače, takže neověřené nebo mrtvé spojení nesmí místo blokovat.
        if let since = linkActiveAt {
            if responder != nil {
                linkActiveAt = now
            } else if now - since > (hasSession ? SafetyTimings.silentSession : SafetyTimings.unauthenticatedLink) {
                linkActiveAt = nil
                out.append(.reconnect(reason: "Připojené zařízení se neověřilo nebo neodpovídá – uvolňuji místo."))
            }
        }
        return out
    }

    /// Spojení zaniklo (BLE odpojení).
    public func disconnected() -> [EngineOutput] {
        var out = releaseAll()
        if inputMode == .bluetoothHID { out.append(.watchCursor(false)) }
        if responder != nil { out += abortPairing("Spojení přerušeno během párování.", notifyPeer: false) }
        channel = nil
        linkActiveAt = nil
        watchdog.reset()
        return out
    }

    private func releaseAll() -> [EngineOutput] {
        let msgs = held.releaseMessages(x: pointer.x, y: pointer.y)
        held.reset()
        return msgs.map { .inject($0) }
    }

    private func sendSecure(_ m: SecureMessage) -> [EngineOutput] {
        guard let channel, channel.peerConfirmed, let sealed = try? channel.seal(m) else { return [] }
        return [.send(sealed)]
    }
}

// MARK: - Ovladač

public final class ControllerEngine {
    private let identity: DeviceIdentity
    private let name: String
    private let isTrusted: (Data) -> Bool

    private var initiator: PairingInitiator?
    private var pairingDeadline: TimeInterval = 0
    private var confirmation = PendingConfirmation()
    private var sessionInitiator: SessionInitiator?
    private var channel: SecureChannel?
    private var watchdog = LinkWatchdog(timeout: SafetyTimings.controllerFailback)
    private var lastHeartbeatSent: TimeInterval = 0
    private var heartbeatSeq: UInt32 = 0
    /// Čas prvního heartbeatu, na který zatím nic nepřišlo.
    private var unansweredSince: TimeInterval?
    /// Odkdy se čeká na odpověď na zahájení relace (nastavuje `tick`).
    private var handshakeSince: TimeInterval?

    public init(identity: DeviceIdentity, name: String, isTrusted: @escaping (Data) -> Bool) {
        self.identity = identity
        self.name = name
        self.isTrusted = isTrusted
    }

    public var hasSession: Bool { channel != nil }
    public var sessionPeerKey: Data? { channel?.peerIdentityKey }
    public var isPairing: Bool { initiator != nil }

    public func beginPairing(now: TimeInterval) -> [EngineOutput] {
        let i = PairingInitiator(identity: identity, name: name)
        initiator = i
        pairingDeadline = now + SafetyTimings.pairingWindow
        confirmation = PendingConfirmation()
        return [.send(i.start())]
    }

    private func abortPairing(_ reason: String, notifyPeer: Bool) -> [EngineOutput] {
        guard initiator != nil else { return [] }
        initiator = nil
        confirmation = PendingConfirmation()
        return (notifyPeer ? [.send(.pairReject(reason: reason))] : []) + [.pairingAborted(reason: reason)]
    }

    public func cancelPairing() -> [EngineOutput] {
        abortPairing("Uživatel na ovladači párování zrušil.", notifyPeer: true)
    }

    public func confirmPairing() -> [EngineOutput] {
        guard let i = initiator, i.result != nil, !confirmation.local, let msg = i.confirmationMessage() else { return [] }
        confirmation.local = true
        // Uložit důvěru (pokud už potvrdil i protějšek) DŘÍV, než odejde naše potvrzení –
        // protějšek pak může okamžitě zahájit relaci a ta musí najít uložený klíč.
        let finished = finishPairingIfBothConfirmed()
        let trust = finished.filter { if case .trust = $0 { return true } else { return false } }
        let rest = finished.filter { if case .trust = $0 { return false } else { return true } }
        return trust + [.send(msg)] + rest
    }

    private func finishPairingIfBothConfirmed() -> [EngineOutput] {
        guard confirmation.both, let result = initiator?.result else { return [] }
        initiator = nil
        confirmation = PendingConfirmation()
        // Pořadí je důležité: .trust se zpracuje (uloží) dřív, než se odešle zahájení relace.
        return [.trust(TrustedPeer(publicKey: result.peerIdentityKey, name: result.peerName))] + beginSession()
    }

    public func beginSession() -> [EngineOutput] {
        let s = SessionInitiator(identity: identity, isTrusted: isTrusted)
        sessionInitiator = s
        handshakeSince = nil
        guard let m = try? s.start() else { return [] }
        return [.send(m)]
    }

    public func handle(_ message: LinkMessage, now: TimeInterval) -> [EngineOutput] {
        switch message {
        case .pairResponse(let response):
            guard let i = initiator, i.result == nil else { return [] }
            guard let reveal = try? i.handle(response: response), let result = i.result else {
                return abortPairing("Neplatná odpověď při párování.", notifyPeer: true)
            }
            return [.send(reveal), .pairingCode(code: result.code, peerName: result.peerName)]
        case .pairConfirm(let tag):
            guard let i = initiator, i.result != nil else { return [] }
            guard i.verifyPeerConfirmation(tag) else {
                return abortPairing("Neplatné potvrzení párování.", notifyPeer: true)
            }
            confirmation.peer = true
            return [.peerConfirmedPairing] + finishPairingIfBothConfirmed()
        case .pairReject(let reason):
            return abortPairing(reason, notifyPeer: false)
        case .sessionAccept(let accept):
            guard let s = sessionInitiator else { return [] }
            sessionInitiator = nil
            do {
                let ch = try s.handle(accept: accept)
                channel = ch
                watchdog.noteActivity(at: now)
                unansweredSince = nil
                var out: [EngineOutput] = []
                if let hello = try? ch.seal(.hello) { out.append(.send(hello)) }
                out.append(.sessionEstablished(peerKey: ch.peerIdentityKey))
                return out
            } catch {
                return [.disconnect(reason: "Přijímač není důvěryhodný nebo neprošel ověřením.")]
            }
        case .sessionReject(let reason):
            sessionInitiator = nil
            return [.disconnect(reason: reason)]
        case let .secure(counter, sealed):
            guard let channel, let msg = try? channel.open(counter: counter, sealed: sealed) else { return [] }
            watchdog.noteActivity(at: now)
            unansweredSince = nil
            switch msg {
            case let .displayInfo(x, y, w, h, name): return [.remoteDisplay(x: x, y: y, width: w, height: h, name: name)]
            case .receiverState(let accepting): return [.receiverAccepting(accepting)]
            case .hidState(let accepting): return [.receiverHID(accepting: accepting)]
            case let .cursor(x, y): return x.isFinite && y.isFinite ? [.remoteCursor(x: x, y: y)] : []
            default: return []
            }
        case .pairCommit, .pairReveal, .sessionInit:
            return []
        }
    }

    /// Odeslat vstupní nebo řídicí zprávu přijímači.
    public func send(_ message: SecureMessage) -> [EngineOutput] {
        guard let channel, let sealed = try? channel.seal(message) else { return [] }
        return [.send(sealed)]
    }

    /// Volat periodicky (≥ 10×/s). `isRemote` = ovladač právě ovládá přijímač.
    public func tick(now: TimeInterval, isRemote: Bool) -> [EngineOutput] {
        var out: [EngineOutput] = []
        if initiator != nil, now > pairingDeadline {
            out += abortPairing("Párování vypršelo.", notifyPeer: true)
        }
        if sessionInitiator != nil {
            let since = handshakeSince ?? now
            handshakeSince = since
            if now - since > SafetyTimings.sessionHandshake {
                return out + dropDeadLink("Přijímač neodpověděl na ověření – zkouším to znovu.", isRemote: isRemote)
            }
        }
        guard channel != nil else {
            return out + (isRemote ? [.failback(reason: "Spojení není navázáno.")] : [])
        }
        if now - lastHeartbeatSent >= SafetyTimings.heartbeatInterval {
            lastHeartbeatSent = now
            heartbeatSeq &+= 1
            out += send(.heartbeat(seq: heartbeatSeq))
            if unansweredSince == nil { unansweredSince = now }
        }
        // Platí i v lokálním režimu: jinak by mrtvé spojení zůstalo „ověřené“ a nikdy by se neobnovilo.
        if let since = unansweredSince, now - since > SafetyTimings.controllerReconnect {
            return out + dropDeadLink("Přijímač neodpovídá – navazuji spojení znovu.", isRemote: isRemote)
        }
        if isRemote, watchdog.isExpired(at: now) {
            out.append(.failback(reason: "Přijímač neodpovídá."))
        }
        return out
    }

    private func dropDeadLink(_ reason: String, isRemote: Bool) -> [EngineOutput] {
        clearSession()
        return (isRemote ? [.failback(reason: reason)] : []) + [.reconnect(reason: reason)]
    }

    private func clearSession() {
        channel = nil
        sessionInitiator = nil
        handshakeSince = nil
        unansweredSince = nil
        watchdog.reset()
    }

    public func disconnected() -> [EngineOutput] {
        let aborted = abortPairing("Spojení přerušeno během párování.", notifyPeer: false)
        clearSession()
        return aborted + [.failback(reason: "Bluetooth spojení přerušeno.")]
    }
}
