import AppKit
import Combine
import MacBridgeCore
import Sparkle

/// Kontrola a (volitelně) instalace aktualizací.
///
/// - Kontrola metadat přes GitHub API (funguje i pro vydání bez kanálu Sparkle, např. v0.1.1).
/// - Instalace přes Sparkle 2: podepsaný kanál (EdDSA) + podepsaný ZIP, připnutý veřejný klíč.
///   Pokud konfigurace v Info.plist nesedí, Sparkle se nespustí (fail closed).
/// - Plánované kontroly Sparkle neotevírají okna (tzv. jemné připomínky) – jen tečka v ikoně a položka v menu.
/// - Restart po instalaci se odloží, dokud běží sdílení / přijímání / ovládání; před restartem se vstup uvolní.
/// - Síť běží asynchronně, BLE ani zachytávání vstupu neblokuje, okno se samo neaktivuje.
@MainActor
final class UpdateController: ObservableObject {
    @Published private(set) var state: UpdateState
    @Published private(set) var isChecking = false
    /// Výsledek poslední RUČNÍ kontroly (česky). Automatické kontroly ho nemění.
    @Published private(set) var manualStatus: String?
    /// Verze nalezená v ověřeném kanálu Sparkle (lze nainstalovat).
    @Published private(set) var installableVersion: String?
    /// Aktualizace stažená na pozadí, nainstaluje se při ukončení (nebo tlačítkem, je-li bezpečno).
    @Published private(set) var readyOnQuitVersion: String?
    /// Restart po instalaci čeká na bezpečný stav.
    @Published private(set) var relaunchPostponed = false
    /// Proč instalace aktualizací není k dispozici (nil = Sparkle běží).
    @Published private(set) var installUnavailableReason: String?

    let currentVersion: SemanticVersion?
    private let store = UpdateStateStore()
    private let checker: UpdateChecker
    private var timer: Timer?
    private var safetyTimer: Timer?
    private var sparkle: SparkleBridge?
    private let relaunchGate = RelaunchGate()
    private var immediateInstall: (() -> Void)?

    /// Novější verze podle GitHub API (záložní informace + odkaz na stránku vydání).
    var availableUpdate: AvailableUpdate? { state.pendingUpdate(current: currentVersion) }
    /// Má se v ikoně zobrazit tečka?
    var hasUpdateIndicator: Bool { availableUpdate != nil || installableVersion != nil || readyOnQuitVersion != nil }
    var currentVersionText: String { currentVersion?.description ?? "neznámá" }
    var canInstall: Bool { sparkle != nil }

    private var activity: ControlActivity { AppModel.current?.controlActivity ?? .idle }
    var restartBlockingReason: String? { activity.czechBlockingReason }

    init() {
        let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        currentVersion = raw.flatMap { SemanticVersion($0) }
        var loaded = store.load()
        if loaded.cachedUpdate != nil, loaded.pendingUpdate(current: currentVersion) == nil {
            loaded.cachedUpdate = nil
            store.save(loaded)
        }
        state = loaded

        let config = URLSessionConfiguration.ephemeral   // bez cookies, bez trvalé cache
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        checker = UpdateChecker { request in
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }

        startSparkleIfConfigured()

        // První automatická kontrola s odstupem po startu, pak každou hodinu ověřit, zda je na řadě (1× denně).
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.autoCheckIfDue() }
        timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.autoCheckIfDue() }
        }
        timer?.tolerance = 5 * 60
        // Odložený restart: hlídat, kdy bude bezpečno.
        safetyTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.resumePostponedRelaunchIfSafe() }
        }
    }

    // MARK: Sparkle

    private func startSparkleIfConfigured() {
        switch SparkleConfiguration.validate(infoDictionary: Bundle.main.infoDictionary ?? [:]) {
        case .failure(let problem):
            installUnavailableReason = "Instalace aktualizací je vypnutá: \(problem.czechMessage)"
        case .success:
            let bridge = SparkleBridge(owner: self)
            do {
                try bridge.start(autoCheck: state.autoCheckEnabled, autoInstall: state.autoInstallEnabled)
                sparkle = bridge
                installUnavailableReason = nil
            } catch {
                installUnavailableReason = "Instalace aktualizací není k dispozici (Sparkle se nespustil)."
            }
        }
    }

    fileprivate func sparkleFound(version: String) {
        installableVersion = version
    }

    fileprivate func sparkleNoUpdate() {
        installableVersion = nil
    }

    fileprivate func sparkleWillInstallOnQuit(version: String, immediate: @escaping () -> Void) {
        readyOnQuitVersion = version
        immediateInstall = immediate
    }

    fileprivate func sparkleShouldPostponeRelaunch(resume: @escaping () -> Void) -> Bool {
        let postpone = relaunchGate.shouldPostpone(activity: activity, resume: resume)
        relaunchPostponed = postpone
        if !postpone { AppModel.current?.shutdown() }   // uvolnit vstup ještě před restartem
        return postpone
    }

    fileprivate func sparkleWillRelaunch() {
        AppModel.current?.shutdown()
    }

    private func resumePostponedRelaunchIfSafe() {
        guard relaunchGate.isPending else { return }
        if relaunchGate.resumeIfSafe(activity: activity, prepare: { AppModel.current?.shutdown() }) {
            relaunchPostponed = false
        }
    }

    // MARK: Akce uživatele

    func setAutoCheck(_ enabled: Bool) {
        state.autoCheckEnabled = enabled
        store.save(state)
        sparkle?.setAutoCheck(enabled)
        if enabled { autoCheckIfDue() }
    }

    func setAutoInstall(_ enabled: Bool) {
        state.autoInstallEnabled = enabled
        store.save(state)
        sparkle?.setAutoInstall(enabled)
    }

    func autoCheckIfDue() {
        guard state.autoCheckEnabled, currentVersion != nil,
              UpdatePolicy.isDue(lastAttempt: state.lastAttempt, now: Date()) else { return }
        run(manual: false)
    }

    /// Ruční kontrola – funguje i při vypnuté automatické kontrole. Neotevírá žádná okna.
    func checkNow() {
        run(manual: true)
        sparkle?.probe()
    }

    /// Otevře standardní dialog Sparkle (stažení, ověření podpisu, instalace). Spouští jen uživatel.
    func installUpdate() {
        guard let sparkle else { openReleasePage(); return }
        sparkle.showUpdateUI()
    }

    /// Okamžitá instalace aktualizace stažené na pozadí – jen v bezpečném stavu.
    func installReadyUpdateNow() {
        guard activity.isSafeToRestart, let immediate = immediateInstall else { return }
        immediateInstall = nil
        AppModel.current?.shutdown()
        immediate()
    }

    /// Otevře kanonickou stránku vydání (pevný repozitář + ověřený tag) ve výchozím prohlížeči.
    func openReleasePage() {
        guard let update = availableUpdate else { return }
        NSWorkspace.shared.open(update.releasePageURL)
    }

    // MARK: GitHub API (metadata)

    private func run(manual: Bool) {
        guard !isChecking else { return }
        isChecking = true
        if manual { manualStatus = "Kontroluji aktualizace…" }
        state.lastAttempt = Date()
        store.save(state)
        let checker = self.checker
        let current = currentVersion
        Task { [weak self] in
            let result = await checker.check(current: current)
            self?.finish(result, manual: manual)
        }
    }

    private func finish(_ result: Result<UpdateCheckResult, UpdateCheckError>, manual: Bool) {
        isChecking = false
        switch result {
        case .success(let r):
            state.record(r)
            store.save(state)
            if manual {
                switch r {
                case .available(let u): manualStatus = "Je dostupná nová verze \(u.version) (máte \(currentVersionText))."
                case .upToDate: manualStatus = "Používáte nejnovější verzi (\(currentVersionText))."
                }
            }
        case .failure(let error):
            // Automatická kontrola selhává tiše; uložená nabídka aktualizace zůstává.
            if manual { manualStatus = error.czechMessage }
        }
    }
}

/// Most mezi Sparkle (delegáti volaní na hlavním vlákně) a UpdateController.
private final class SparkleBridge: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    private weak var owner: UpdateController?
    private var controller: SPUStandardUpdaterController!

    init(owner: UpdateController) {
        self.owner = owner
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
    }

    private var updater: SPUUpdater { controller.updater }

    func start(autoCheck: Bool, autoInstall: Bool) throws {
        updater.automaticallyChecksForUpdates = autoCheck
        updater.automaticallyDownloadsUpdates = autoInstall
        updater.updateCheckInterval = UpdatePolicy.checkInterval
        try updater.start()
    }

    func setAutoCheck(_ v: Bool) { updater.automaticallyChecksForUpdates = v }
    func setAutoInstall(_ v: Bool) { updater.automaticallyDownloadsUpdates = v }

    /// Tichá kontrola informací (bez UI).
    func probe() { if updater.canCheckForUpdates { updater.checkForUpdateInformation() } }

    /// Standardní dialog Sparkle – vyvolaný uživatelem.
    func showUpdateUI() {
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }

    private func onMain(_ body: @MainActor (UpdateController) -> Void) {
        MainActor.assumeIsolated { if let owner { body(owner) } }
    }

    // MARK: SPUUpdaterDelegate

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        onMain { $0.sparkleFound(version: item.displayVersionString) }
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        onMain { $0.sparkleNoUpdate() }
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        // Chybějící/nepodepsaný kanál apod. – tiše; záložní kontrola přes GitHub API zůstává.
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        onMain { $0.sparkleWillInstallOnQuit(version: item.displayVersionString, immediate: immediateInstallHandler) }
        return true
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        var postpone = false
        onMain { postpone = $0.sparkleShouldPostponeRelaunch(resume: installHandler) }
        return postpone
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        onMain { $0.sparkleWillRelaunch() }
    }

    // MARK: SPUStandardUserDriverDelegate – plánované kontroly bez oken

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        false   // nikdy neotevírat okno samo od sebe – jen indikace v menu
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                  state: SPUUserUpdateState) {
        if !handleShowingUpdate { onMain { $0.sparkleFound(version: update.displayVersionString) } }
    }
}
