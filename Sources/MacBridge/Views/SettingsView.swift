import MacBridgeCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        TabView {
            GeneralTab().tabItem { Label("Obecné", systemImage: "gearshape") }
            ArrangementView().tabItem { Label("Uspořádání", systemImage: "rectangle.on.rectangle") }
            DevicesTab().tabItem { Label("Zařízení", systemImage: "lock.shield") }
            PermissionsTab().tabItem { Label("Oprávnění", systemImage: "hand.raised") }
        }
        .padding()
    }
}

struct GeneralTab: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var updates: UpdateController

    var body: some View {
        Form {
            Picker("Role tohoto Macu", selection: Binding(get: { model.role }, set: { model.setRole($0) })) {
                ForEach(DeviceRole.allCases, id: \.self) { Text($0.czechName).tag($0) }
            }
            .pickerStyle(.radioGroup)
            Text("Ovladač je Mac s fyzickou klávesnicí a myší (např. Mac Pro). Přijímač je Mac, který se ovládá (např. Mac mini).")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("Stav", value: model.connectionText)
            LabeledContent("Bluetooth", value: model.bluetooth.czech)
            LabeledContent("Otisk tohoto zařízení", value: model.fingerprint)
            Section("Aktualizace") {
                Toggle("Automaticky kontrolovat aktualizace (1× denně)", isOn: Binding(
                    get: { updates.state.autoCheckEnabled }, set: { updates.setAutoCheck($0) }))
                Toggle("Automaticky stahovat a instalovat aktualizace", isOn: Binding(
                    get: { updates.state.autoInstallEnabled }, set: { updates.setAutoInstall($0) }))
                    .disabled(!updates.canInstall)
                Text("Výchozí stav: vypnuto. Po zapnutí se ověřená aktualizace stáhne na pozadí a nainstaluje se při ukončení MacBridge – nikdy během sdílení, přijímání nebo ovládání.")
                    .font(.caption).foregroundStyle(.secondary)
                Label("Po každé aktualizaci (i ruční) je kvůli podpisu ad hoc nutné v Nastavení systému → Soukromí a zabezpečení znovu povolit oprávnění (ovladač: Zpřístupnění a Sledování vstupu; přijímač: odesílání událostí): MacBridge odeberte (–) a přidejte znovu. Do té doby sdílení ani přijímání nepůjde zapnout.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
                if let reason = updates.installUnavailableReason {
                    Text(reason).font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("Nainstalovaná verze", value: updates.currentVersionText)
                LabeledContent("Poslední kontrola", value: updates.state.lastAttempt?.formatted(date: .abbreviated, time: .shortened) ?? "zatím neproběhla")
                if let version = updates.installableVersion {
                    Button("Nainstalovat verzi \(version)…") { updates.installUpdate() }
                }
                if let update = updates.availableUpdate {
                    Button("Otevřít stránku vydání \(update.version.description)") { updates.openReleasePage() }
                }
                HStack {
                    Button("Zkontrolovat nyní") { updates.checkNow() }.disabled(updates.isChecking)
                    if let status = updates.manualStatus { Text(status).font(.caption).foregroundStyle(.secondary) }
                }
                Text("Kontroluje se jen veřejný seznam vydání a podepsaný kanál aktualizací na GitHubu (OndrejAdamec/MacBridge). Bez vašeho souhlasu se nic nestahuje ani neinstaluje, neodesílají se žádné osobní údaje ani telemetrie. Každá aktualizace se před instalací ověřuje podpisem EdDSA proti klíči vestavěnému v aplikaci.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Bezpečnost") {
                Text("""
                • Spojení je přímé přes Bluetooth LE, nezávislé na síti, VPN nebo IP.
                • Komunikovat lze jen se spárovaným zařízením (ověření 6místným kódem), relace je šifrovaná (X25519 + ChaCha20-Poly1305, podpisy Ed25519).
                • Sdílení i přijímání je po spuštění vždy vypnuté – zapíná ho uživatel.
                • Nouzový návrat: \(EmergencyEscape.displayString) – vrátí vstup a vypne sdílení.
                • Při výpadku spojení se ovladač do 1,5 s vrátí na lokální vstup a přijímač uvolní držené klávesy.
                • Vstup se nikam neukládá ani neloguje.
                """)
                .font(.callout)
            }
        }
        .formStyle(.grouped)
    }
}

struct DevicesTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section("Důvěryhodná zařízení") {
                if model.settings.trustedPeers.isEmpty {
                    Text("Zatím žádné. Spárujte zařízení z menu MacBridge.").foregroundStyle(.secondary)
                }
                ForEach(model.settings.trustedPeers) { peer in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(peer.name)
                            Text("Otisk \(peer.fingerprint) · spárováno \(peer.pairedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Odebrat", role: .destructive) { model.forget(peer) }
                    }
                }
            }
            if model.role == .controller {
                Section("Přijímače v dosahu") {
                    if model.discovered.isEmpty { Text("Hledám…").foregroundStyle(.secondary) }
                    ForEach(model.discovered) { d in
                        HStack {
                            Text(d.name)
                            Text("RSSI \(d.rssi)").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Spárovat") { model.pair(with: d) }.disabled(model.pairing != nil)
                        }
                    }
                }
            } else {
                Section("Párování") {
                    if model.pairingWindowOpen {
                        Text("Párování je povoleno – na ovladači zvolte tento Mac a stiskněte „Spárovat“.")
                    } else {
                        Button("Povolit párování na 2 minuty") { model.openPairingWindow() }
                    }
                }
            }
            if model.pairing != nil {
                Section { PairingBox() }
            }
        }
        .formStyle(.grouped)
    }
}

struct PermissionsTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Text("MacBridge nikdy sám nemění oprávnění. Tlačítko „Požádat“ jen vyvolá systémový dotaz; povolení udělujete v Nastavení systému → Soukromí a zabezpečení. Po udělení může být nutné aplikaci restartovat. Plný přístup k disku není potřeba.")
                    .font(.callout)
            }
            Section(model.role == .controller ? "Ovladač potřebuje" : "Přijímač potřebuje") {
                ForEach(model.permissions.required, id: \.self) { kind in
                    row(kind.czechTitle, detail: detail(for: kind),
                        ok: model.permissions.isGranted(kind),
                        request: { model.requestPermission(kind) },
                        pane: PermissionActions.pane(for: kind))
                }
                row("Bluetooth", detail: "Přímé spojení obou Maců. Systém se zeptá při prvním použití.",
                    ok: model.bluetooth == .ready, request: nil, pane: .bluetooth)
            }
            Section("macOS 27.3 a novější") {
                Text(model.role == .controller ? controllerNote : receiverNote)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Button("Znovu zkontrolovat") { model.refreshPermissions() }
            }
        }
        .formStyle(.grouped)
    }

    private func detail(for kind: PermissionKind) -> String {
        switch kind {
        case .accessibility:
            return "Aktivní event tap – zachycení a potlačení lokálního vstupu. Musí platit pro všechny aplikace."
        case .inputMonitoring:
            return "Čtení událostí klávesnice a myši."
        case .postEvents:
            return "Přehrávání kláves a myši z ovladače (CGEvent). Jiná oprávnění přijímač nepotřebuje."
        }
    }

    private var receiverNote: String {
        "Od macOS 27.3 Apple rozdělil dřívější oprávnění na „Zpřístupnění“ a „System & App Protection Override“ (přepsání ochrany systému a aplikací). „Požádat“ vyvolá jen systémový dotaz na odesílání událostí; kam ho macOS zařadí, určuje systém. Nabídne‑li systém výběr konkrétních aplikací, nemusí takové omezené povolení stačit pro globální přehrávání vstupu – MacBridge pak zůstane neaktivní a ukáže chybějící oprávnění. Volbu „Ptát se vždy“ nedoporučujeme, dotaz by přerušoval ovládání. Udělujte jen to, co odpovídá vašemu záměru; MacBridge nic neobchází."
    }

    private var controllerNote: String {
        "Od macOS 27.3 může být Zpřístupnění povoleno jen pro vybrané aplikace. Ovladač proto kontroluje přístup ke všem aplikacím; omezené povolení se zobrazí jako chybějící. Podle verze systému se tato volba může nacházet pod „System & App Protection Override“. MacBridge nic neobchází a nezaručuje, že omezené povolení bude stačit."
    }

    private func row(_ title: String, detail: String, ok: Bool, request: (() -> Void)?, pane: PermissionActions.Pane) -> some View {
        HStack(alignment: .top) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle")
                .foregroundStyle(ok ? .green : .orange)
            VStack(alignment: .leading) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !ok, let request { Button("Požádat") { request() } }
            Button("Otevřít Nastavení") { PermissionActions.open(pane) }
        }
    }
}
