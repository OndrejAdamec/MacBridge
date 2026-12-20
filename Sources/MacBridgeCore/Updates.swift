import Foundation

// Kontrola aktualizací přes veřejné GitHub Releases API.
// Pouze čte metadata posledního vydání – nic nestahuje, neinstaluje, neposílá žádné údaje
// o uživateli ani tokeny. Otevírá se jen kanonická stránka vydání pevného repozitáře.

/// Číselná verze ve tvaru X.Y.Z (bez pre-release/build přípon).
public struct SemanticVersion: Comparable, Equatable, Codable, CustomStringConvertible, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major; self.minor = minor; self.patch = patch
    }

    /// Přijímá „1.2.3“. S `allowVPrefix` i „v1.2.3“. Cokoliv jiného (1.2, 1.2.3-beta, 01.2.3, mezery) odmítne.
    public init?(_ string: String, allowVPrefix: Bool = false) {
        var s = Substring(string)
        if allowVPrefix {
            guard s.first == "v" else { return nil }
            s = s.dropFirst()
        }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var nums: [Int] = []
        for p in parts {
            guard !p.isEmpty, p.count <= 9, p.allSatisfy({ $0.isASCII && $0.isNumber }),
                  p == "0" || p.first != "0", let n = Int(p) else { return nil }
            nums.append(n)
        }
        self.init(major: nums[0], minor: nums[1], patch: nums[2])
    }

    public var description: String { "\(major).\(minor).\(patch)" }
    public var tag: String { "v\(description)" }

    public static func < (a: SemanticVersion, b: SemanticVersion) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }
}

/// Dostupná aktualizace. URL se vždy skládá z pevného repozitáře a ověřeného tagu.
public struct AvailableUpdate: Codable, Equatable, Sendable {
    public let version: SemanticVersion

    public init(version: SemanticVersion) { self.version = version }

    public var tag: String { version.tag }
    public var releasePageURL: URL { UpdatePolicy.releasePageURL(for: version) }
}

public enum UpdatePolicy {
    public static let owner = "OndrejAdamec"
    public static let repository = "MacBridge"
    public static let checkInterval: TimeInterval = 24 * 60 * 60
    public static let latestReleaseAPI = URL(string: "https://api.github.com/repos/\(owner)/\(repository)/releases/latest")!

    public static func releasePageURL(for version: SemanticVersion) -> URL {
        // Tag obsahuje jen „v“, číslice a tečky – není co escapovat.
        URL(string: "https://github.com/\(owner)/\(repository)/releases/tag/\(version.tag)")!
    }

    /// Je automatická kontrola na řadě? Čas v budoucnosti (posun hodin) se bere jako „na řadě“.
    public static func isDue(lastAttempt: Date?, now: Date, interval: TimeInterval = checkInterval) -> Bool {
        guard let lastAttempt else { return true }
        let elapsed = now.timeIntervalSince(lastAttempt)
        return elapsed < 0 || elapsed >= interval
    }
}

public enum UpdateCheckError: Error, Equatable {
    case offline
    case network
    case rateLimited
    case noReleases
    case httpStatus(Int)
    case invalidResponse
    /// Poslední vydání je koncept / předběžné / nemá platný tag vX.Y.Z.
    case unsuitableRelease
    case unknownCurrentVersion

    /// Česká hláška pro ruční kontrolu (automatická kontrola selhává tiše).
    public var czechMessage: String {
        switch self {
        case .offline: return "Nelze se připojit k internetu. Zkuste to později."
        case .network: return "GitHub není dostupný. Zkuste to později."
        case .rateLimited: return "GitHub dočasně omezil počet dotazů. Zkuste to později."
        case .noReleases: return "Zatím nebyla vydána žádná verze."
        case .httpStatus(let code): return "Server vrátil neočekávanou odpověď (HTTP \(code))."
        case .invalidResponse: return "Odpověď serveru nelze přečíst."
        case .unsuitableRelease: return "Poslední vydání není stabilní verze ve tvaru vX.Y.Z."
        case .unknownCurrentVersion: return "Nelze zjistit verzi této aplikace."
        }
    }
}

public enum UpdateCheckResult: Equatable, Sendable {
    case upToDate(latest: SemanticVersion)
    case available(AvailableUpdate)
}

/// Vyhodnocení odpovědi GitHubu (bez sítě – testovatelné na fixturách).
public enum UpdateEvaluator {
    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
    }

    public static func evaluate(statusCode: Int, body: Data, current: SemanticVersion) -> Result<UpdateCheckResult, UpdateCheckError> {
        switch statusCode {
        case 200: break
        case 404: return .failure(.noReleases)
        case 403, 429: return .failure(.rateLimited)
        default: return .failure(.httpStatus(statusCode))
        }
        guard body.count <= 2_000_000, let release = try? JSONDecoder().decode(Release.self, from: body) else {
            return .failure(.invalidResponse)
        }
        guard !release.draft, !release.prerelease,
              let latest = SemanticVersion(release.tag_name, allowVPrefix: true) else {
            return .failure(.unsuitableRelease)
        }
        return .success(latest > current ? .available(AvailableUpdate(version: latest)) : .upToDate(latest: latest))
    }

    public static func classify(_ error: Error) -> UpdateCheckError {
        guard let urlError = error as? URLError else { return .network }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
            return .offline
        default:
            return .network
        }
    }
}

/// Trvalý stav kontroly aktualizací (samostatný klíč v UserDefaults – nemění formát nastavení).
public struct UpdateState: Codable, Equatable, Sendable {
    public var autoCheckEnabled = true
    /// Automatické stažení a instalace (Sparkle). Výslovný souhlas – výchozí VYPNUTO.
    public var autoInstallEnabled = false
    public var lastAttempt: Date?
    public var cachedUpdate: AvailableUpdate?

    public init() {}

    private enum CodingKeys: String, CodingKey { case autoCheckEnabled, autoInstallEnabled, lastAttempt, cachedUpdate }

    /// Tolerantní dekódování: chybějící klíče (starší uložený stav) dostanou výchozí hodnoty.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        autoCheckEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoCheckEnabled) ?? true
        autoInstallEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoInstallEnabled) ?? false
        lastAttempt = try c.decodeIfPresent(Date.self, forKey: .lastAttempt)
        cachedUpdate = try? c.decodeIfPresent(AvailableUpdate.self, forKey: .cachedUpdate)
    }

    /// Uložená aktualizace má smysl jen pokud je novější než běžící verze.
    public func pendingUpdate(current: SemanticVersion?) -> AvailableUpdate? {
        guard let cachedUpdate, let current, cachedUpdate.version > current else { return nil }
        return cachedUpdate
    }

    public mutating func record(_ result: UpdateCheckResult) {
        switch result {
        case .available(let u): cachedUpdate = u
        case .upToDate: cachedUpdate = nil
        }
    }
}

public final class UpdateStateStore {
    private let defaults: UserDefaults
    private let key = "MacBridge.updates.v1"

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> UpdateState {
        guard let data = defaults.data(forKey: key),
              let s = try? JSONDecoder().decode(UpdateState.self, from: data) else { return UpdateState() }
        return s
    }

    public func save(_ state: UpdateState) {
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: key) }
    }
}

/// Kontrola s injektovatelným přenosem (v aplikaci URLSession, v testech fixtury).
public struct UpdateChecker: Sendable {
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, Int)

    private let fetch: Fetch
    public init(fetch: @escaping Fetch) { self.fetch = fetch }

    public static func request(appVersion: String) -> URLRequest {
        var r = URLRequest(url: UpdatePolicy.latestReleaseAPI, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        r.httpMethod = "GET"
        r.httpShouldHandleCookies = false
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        // Obecný identifikátor klienta (GitHub ho vyžaduje) – bez údajů o uživateli či zařízení.
        r.setValue("MacBridge-UpdateCheck/\(appVersion)", forHTTPHeaderField: "User-Agent")
        return r
    }

    public func check(current: SemanticVersion?) async -> Result<UpdateCheckResult, UpdateCheckError> {
        guard let current else { return .failure(.unknownCurrentVersion) }
        do {
            let (data, status) = try await fetch(UpdateChecker.request(appVersion: current.description))
            return UpdateEvaluator.evaluate(statusCode: status, body: data, current: current)
        } catch {
            return .failure(UpdateEvaluator.classify(error))
        }
    }
}

// MARK: - Instalace (Sparkle)

/// Konfigurace Sparkle načtená z Info.plist. Pokud cokoliv nesedí, instalace aktualizací
/// se vůbec nespustí (fail closed) a zůstane jen kontrola + odkaz na stránku vydání.
public struct SparkleConfiguration: Equatable, Sendable {
    public static let expectedFeedURL = "https://github.com/\(UpdatePolicy.owner)/\(UpdatePolicy.repository)/releases/latest/download/appcast.xml"

    public let feedURL: URL
    public let publicEDKey: String

    public enum Problem: Error, Equatable {
        case missingFeedURL, unexpectedFeedURL, missingPublicKey, invalidPublicKey, signedFeedNotRequired

        public var czechMessage: String {
            switch self {
            case .missingFeedURL: return "Chybí adresa kanálu aktualizací."
            case .unexpectedFeedURL: return "Adresa kanálu aktualizací neodpovídá oficiálnímu repozitáři."
            case .missingPublicKey: return "Chybí veřejný klíč pro ověření aktualizací."
            case .invalidPublicKey: return "Veřejný klíč pro ověření aktualizací je neplatný."
            case .signedFeedNotRequired: return "Sestavení nevyžaduje podepsaný kanál aktualizací."
            }
        }
    }

    public static func validate(infoDictionary info: [String: Any]) -> Result<SparkleConfiguration, Problem> {
        guard let feed = info["SUFeedURL"] as? String, !feed.isEmpty else { return .failure(.missingFeedURL) }
        guard feed == expectedFeedURL, let url = URL(string: feed) else { return .failure(.unexpectedFeedURL) }
        guard let key = info["SUPublicEDKey"] as? String, !key.isEmpty, !key.hasPrefix("__") else {
            return .failure(.missingPublicKey)
        }
        guard let raw = Data(base64Encoded: key), raw.count == 32 else { return .failure(.invalidPublicKey) }
        guard (info["SURequireSignedFeed"] as? Bool) == true else { return .failure(.signedFeedNotRequired) }
        return .success(SparkleConfiguration(feedURL: url, publicEDKey: key))
    }
}

/// Je právě aktivní ovládání? Pak se aplikace kvůli aktualizaci nesmí restartovat.
public struct ControlActivity: Equatable, Sendable {
    public var sharingEnabled: Bool
    public var acceptingInput: Bool
    public var remoteActive: Bool

    public init(sharingEnabled: Bool, acceptingInput: Bool, remoteActive: Bool) {
        self.sharingEnabled = sharingEnabled
        self.acceptingInput = acceptingInput
        self.remoteActive = remoteActive
    }

    public static let idle = ControlActivity(sharingEnabled: false, acceptingInput: false, remoteActive: false)

    /// Restart je bezpečný jen když se nesdílí, nepřijímá ani neovládá.
    public var isSafeToRestart: Bool { !sharingEnabled && !acceptingInput && !remoteActive }

    public var czechBlockingReason: String? {
        if remoteActive { return "právě ovládáte druhý Mac" }
        if sharingEnabled { return "je zapnuté sdílení klávesnice a myši" }
        if acceptingInput { return "je zapnuté přijímání vstupu" }
        return nil
    }
}

/// Odložení restartu po instalaci: uloží pokračování a spustí ho, až bude bezpečno.
public final class RelaunchGate {
    private var pending: (() -> Void)?
    public init() {}

    public var isPending: Bool { pending != nil }

    /// Vrací `true`, pokud se restart odkládá (Sparkle pak čeká na pokračování).
    public func shouldPostpone(activity: ControlActivity, resume: @escaping () -> Void) -> Bool {
        guard !activity.isSafeToRestart else { return false }
        pending = resume
        return true
    }

    /// Volat při změně stavu. Je-li bezpečno, nejdřív `prepare` (uvolnění vstupu), pak pokračování.
    @discardableResult
    public func resumeIfSafe(activity: ControlActivity, prepare: () -> Void) -> Bool {
        guard activity.isSafeToRestart, let resume = pending else { return false }
        pending = nil
        prepare()
        resume()
        return true
    }

    public func cancel() { pending = nil }
}
