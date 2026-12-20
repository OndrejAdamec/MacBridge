import MacBridgeCore
import SwiftUI

struct MenuView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Divider()
            if let err = model.identityError {
                Label(err, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            if model.role == .controller { controllerSection } else { receiverSection }
            if model.pairing != nil { PairingBox() }
            if let msg = model.lastMessage {
                Text(msg).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Label("Nouzový návrat: \(EmergencyEscape.displayString)", systemImage: "exclamationmark.shield")
                .font(.caption)
            HStack {
                Button("Nastavení…") {
                    openWindow(id: "settings")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button("Ukončit") {
                    model.shutdown()
                    NSApp.terminate(nil)
                }
            }
        }
        .padding(14)
        .frame(width: 340)
        .menuWindowHugsContent()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("MacBridge").font(.headline)
                Spacer()
                Text(model.role == .controller ? "Ovladač" : "Přijímač")
                    .font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
            }
            Label(model.connectionText, systemImage: model.sessionReady ? "lock.fill" : (model.linkConnected ? "link" : "antenna.radiowaves.left.and.right"))
                .font(.subheadline)
                .foregroundStyle(model.sessionReady ? .green : .secondary)
            if model.bluetooth != .ready {
                Text(model.bluetooth.czech).font(.caption).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private var controllerSection: some View {
        Toggle("Sdílet klávesnici a myš", isOn: Binding(get: { model.sharingEnabled }, set: { model.setSharing($0) }))
            .toggleStyle(.switch)
        if model.sharingEnabled {
            Group {
                if model.isRemoteActive {
                    Label("Ovládáte: \(model.remoteName ?? "přijímač")", systemImage: "cursorarrow.motionlines")
                        .foregroundStyle(.blue)
                    Button("Vrátit vstup na tento Mac") { model.returnToLocal() }
                } else if !model.sessionReady {
                    Text("Čekám na ověřené spojení s přijímačem.")
                } else if !model.receiverAccepting {
                    Text("Přijímač zatím nepovolil přijímání vstupu.")
                } else {
                    Text("Připraveno – přejeďte kurzorem přes hranu: \(sideName(model.placement.side)).")
                }
            }
            .font(.caption)
        }
        if !model.permissions.controllerReady {
            Label("Chybí oprávnění (Zpřístupnění / Sledování vstupu)", systemImage: "hand.raised")
                .font(.caption).foregroundStyle(.orange)
        }
        if model.settings.trustedPeers.isEmpty || model.pairing != nil {
            discoveredList
        }
    }

    private var discoveredList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Nalezené přijímače (Bluetooth LE)").font(.caption).foregroundStyle(.secondary)
            if model.discovered.isEmpty {
                Text("Žádný – spusťte MacBridge na druhém Macu v roli Přijímač.").font(.caption)
            }
            ForEach(model.discovered) { d in
                HStack {
                    Text(d.name)
                    Spacer()
                    Button("Spárovat") { model.pair(with: d) }.disabled(model.pairing != nil)
                }
            }
        }
    }

    @ViewBuilder private var receiverSection: some View {
        Toggle("Přijímat vstup z ovladače", isOn: Binding(get: { model.acceptingInput }, set: { model.setAccepting($0) }))
            .toggleStyle(.switch)
        if !model.permissions.receiverReady {
            Label("Chybí oprávnění Zpřístupnění", systemImage: "hand.raised").font(.caption).foregroundStyle(.orange)
        }
        if model.pairingWindowOpen {
            Label("Párování povoleno (2 min). Na ovladači zvolte „Spárovat“.", systemImage: "timer").font(.caption)
        } else {
            Button("Povolit párování na 2 minuty") { model.openPairingWindow() }
        }
    }

    private func sideName(_ s: ScreenSide) -> String {
        switch s {
        case .left: return "vlevo"
        case .right: return "vpravo"
        case .above: return "nahoře"
        case .below: return "dole"
        }
    }
}

struct PairingBox: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let p = model.pairing {
            VStack(alignment: .leading, spacing: 6) {
                Text("Párování s „\(p.peerName)“").font(.subheadline.bold())
                if let code = p.code {
                    Text("Porovnejte kód na obou Macích:").font(.caption)
                    Text(formatted(code)).font(.system(size: 30, weight: .semibold, design: .monospaced))
                    if p.localConfirmed {
                        Text(p.peerConfirmed ? "Obě strany potvrdily." : "Čekám na potvrzení na druhém Macu…").font(.caption)
                    } else {
                        HStack {
                            Button("Kód se shoduje") { model.confirmPairing() }.keyboardShortcut(.defaultAction)
                            Button("Neshoduje se", role: .destructive) { model.cancelPairing() }
                        }
                    }
                } else {
                    Text("Navazuji spojení…").font(.caption)
                    Button("Zrušit") { model.cancelPairing() }
                }
            }
            .padding(8)
            .background(.yellow.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func formatted(_ code: String) -> String {
        "\(code.prefix(3)) \(code.suffix(3))"
    }
}
