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
            if model.role == .receiver {
                Picker("Způsob ovládání tohoto Macu", selection: Binding(get: { model.settings.inputMode }, set: { model.setInputMode($0) })) {
                    ForEach(ReceiverInputMode.allCases, id: \.self) { Text($0.czechName).tag($0) }
                }
                .pickerStyle(.radioGroup)
                Text("V režimu Bluetooth klávesnice a myši vidí macOS ovladač jako běžné příslušenství. MacBridge tu jen hlásí polohu kurzoru, aby fungoval přejezd přes okraj.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if model.settings.usesHID {
                Slider(value: Binding(get: { model.settings.hidPointerSpeed }, set: { model.setPointerSpeed($0) }), in: 0.2...3) {
                    Text("Rychlost ukazatele na přijímači")
                } minimumValueLabel: { Text("Pomaleji") } maximumValueLabel: { Text("Rychleji") }
            }
            if model.role == .controller {
                Picker("Zkratka pro přepnutí mezi Macy", selection: Binding(get: { model.settings.switchShortcut }, set: { model.setSwitchShortcut($0) })) {
                    Text("Vypnuto").tag(SwitchShortcut?.none)
                    ForEach(SwitchShortcut.allCases, id: \.self) { Text($0.displayString).tag(SwitchShortcut?.some($0)) }
                }
                Text("Funguje, když je zapnuté sdílení. Na přijímač se přejde po puštění kláves, zpět hned. Nouzový návrat \(EmergencyEscape.displayString) platí vždy.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Po přepnutí krátce ukázat, který Mac ovládáte", isOn: Binding(
                    get: { model.settings.showsSwitchHUD }, set: { model.setShowsSwitchHUD($0) }))
            }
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
                if let notice = updates.repositoryReleaseNotice {
                    Label("Veřejné API GitHub hlásí verzi \(notice.version). Toto oznámení není kryptograficky ověřené a samo nezpřístupní odkaz ani instalaci; instalaci nabízí výhradně podepsaný kanál Sparkle.", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Zkontrolovat nyní") { updates.checkNow() }.disabled(updates.isChecking)
                    if let status = updates.manualStatus { Text(status).font(.caption).foregroundStyle(.secondary) }
                }
                Text("Veřejný seznam vydání slouží jen jako neověřené oznámení. Ovládací prvky aktualizace pocházejí výhradně z podepsaného kanálu Sparkle na GitHubu (OndrejAdamec/MacBridge). Bez vašeho souhlasu se nic nestahuje ani neinstaluje, neodesílají se žádné osobní údaje ani telemetrie. Každá aktualizace se před instalací ověřuje podpisem EdDSA proti klíči vestavěnému v aplikaci.")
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
            if model.role == .receiver, model.settings.inputMode == .events {
                Section("Bez širokého oprávnění") {
                    Text("Tento Mac může ovladač přijmout jako Bluetooth klávesnici a myš. Pak stačí jen Bluetooth.")
                    Button("Použít Bluetooth klávesnici a myš") { model.setInputMode(.bluetoothHID) }
                }
            }
            if PermissionActions.usesProtectionOverride, !model.permissions.required.isEmpty {
                Section("Jak povolit na tomto Macu") {
                    Text(overrideSteps)
                    Text(overrideNote).font(.caption).foregroundStyle(.secondary)
                }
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

    private var overrideSteps: String {
        """
        1. Klikněte na „Požádat“. Otevře se System & App Protection Override (samostatné okno s dotazem macOS neukáže).
        2. Klikněte na + a přidejte MacBridge (může být pod „Recently Requested“).
        3. Zvolte „Override System Protections“.
        4. Ukončete MacBridge a znovu ho spusťte.
        """
    }

    private var overrideNote: String {
        "Je to velmi široké oprávnění: aplikace s ním může ovládat celý Mac. Udělte ho, jen pokud této kopii MacBridge důvěřujete. Volba „Choose Apps“ pro ovládání celého Macu nestačí."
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
