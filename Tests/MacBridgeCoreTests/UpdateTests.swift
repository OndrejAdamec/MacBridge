import Foundation
import Testing
@testable import MacBridgeCore

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

private let current = SemanticVersion(major: 0, minor: 1, patch: 2)

@Suite("Aktualizace: verze")
struct SemanticVersionTests {
    @Test func parsesStrictNumericVersions() {
        #expect(SemanticVersion("0.1.2") == SemanticVersion(major: 0, minor: 1, patch: 2))
        #expect(SemanticVersion("v10.20.30", allowVPrefix: true) == SemanticVersion(major: 10, minor: 20, patch: 30))
        for bad in ["", "1.2", "1.2.3.4", "1.2.3-beta", "1.2.3+build", "01.2.3", " 1.2.3", "1.2.3 ", "a.b.c", "1..3", "１.２.３", "v1.2.3"] {
            #expect(SemanticVersion(bad) == nil, "\(bad)")
        }
        #expect(SemanticVersion("1.2.3", allowVPrefix: true) == nil)
        #expect(SemanticVersion("V1.2.3", allowVPrefix: true) == nil)
    }

    @Test func numericOrdering() {
        let v = { SemanticVersion($0)! }
        #expect(v("0.1.10") > v("0.1.9"))
        #expect(v("0.10.0") > v("0.9.99"))
        #expect(v("1.0.0") > v("0.99.99"))
        #expect(v("0.1.2") == v("0.1.2"))
    }
}

@Suite("Aktualizace: vyhodnocení odpovědi GitHubu (fixtury)")
struct UpdateEvaluatorTests {
    @Test func newerStableReleaseIgnoresPayloadURLs() throws {
        let r = UpdateEvaluator.evaluate(statusCode: 200, body: try fixture("release_newer"), current: current)
        let expected = AvailableUpdate(version: SemanticVersion(major: 0, minor: 2, patch: 0))
        #expect(r == .success(.available(expected)))
        // Fixture obsahuje podvržené html_url i asset URL; výsledek uchová jen striktní verzi.
        let encoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(expected)) as? [String: Any])
        #expect(Set(encoded.keys) == ["version"])
    }

    @Test func sameOrOlderIsUpToDate() throws {
        #expect(UpdateEvaluator.evaluate(statusCode: 200, body: try fixture("release_same"), current: current)
                == .success(.upToDate(latest: current)))
        #expect(UpdateEvaluator.evaluate(statusCode: 200, body: try fixture("release_older"), current: current)
                == .success(.upToDate(latest: SemanticVersion(major: 0, minor: 1, patch: 1))))
    }

    @Test(arguments: ["release_prerelease", "release_draft", "release_suffix_tag", "release_path_tag", "release_no_v_tag"])
    func unsuitableReleasesAreIgnored(_ name: String) throws {
        #expect(UpdateEvaluator.evaluate(statusCode: 200, body: try fixture(name), current: current) == .failure(.unsuitableRelease))
    }

    @Test func malformedBodies() throws {
        #expect(UpdateEvaluator.evaluate(statusCode: 200, body: try fixture("release_missing_fields"), current: current) == .failure(.invalidResponse))
        #expect(UpdateEvaluator.evaluate(statusCode: 200, body: try fixture("not_json"), current: current) == .failure(.invalidResponse))
        #expect(UpdateEvaluator.evaluate(statusCode: 200, body: Data(), current: current) == .failure(.invalidResponse))
    }

    @Test func httpStatuses() throws {
        let body = try fixture("release_newer")
        #expect(UpdateEvaluator.evaluate(statusCode: 404, body: Data(), current: current) == .failure(.noReleases))
        #expect(UpdateEvaluator.evaluate(statusCode: 403, body: body, current: current) == .failure(.rateLimited))
        #expect(UpdateEvaluator.evaluate(statusCode: 429, body: body, current: current) == .failure(.rateLimited))
        #expect(UpdateEvaluator.evaluate(statusCode: 500, body: body, current: current) == .failure(.httpStatus(500)))
        #expect(UpdateCheckError.httpStatus(500).czechMessage.contains("HTTP 500"))
    }

    @Test func errorClassification() {
        #expect(UpdateEvaluator.classify(URLError(.notConnectedToInternet)) == .offline)
        #expect(UpdateEvaluator.classify(URLError(.timedOut)) == .network)
        #expect(UpdateEvaluator.classify(CocoaError(.fileNoSuchFile)) == .network)
    }
}

@Suite("Aktualizace: plánování, stav a kontrola")
struct UpdateSchedulingTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func dailyDue() {
        #expect(UpdatePolicy.isDue(lastAttempt: nil, now: t0))
        #expect(!UpdatePolicy.isDue(lastAttempt: t0, now: t0.addingTimeInterval(23 * 3600)))
        #expect(UpdatePolicy.isDue(lastAttempt: t0, now: t0.addingTimeInterval(24 * 3600)))
        // Hodiny posunuté dozadu → kontrola je na řadě (nezasekne se na dny).
        #expect(UpdatePolicy.isDue(lastAttempt: t0.addingTimeInterval(3600), now: t0))
    }

    @Test func cachedUpdateLifecycle() {
        var s = UpdateState()
        let newer = AvailableUpdate(version: SemanticVersion(major: 0, minor: 2, patch: 0))
        s.record(.available(newer))
        #expect(s.pendingUpdate(current: current) == newer)
        // Po instalaci novější verze se nabídka nezobrazí.
        #expect(s.pendingUpdate(current: SemanticVersion(major: 0, minor: 2, patch: 0)) == nil)
        #expect(s.pendingUpdate(current: nil) == nil)
        s.record(.upToDate(latest: current))
        #expect(s.cachedUpdate == nil)
    }

    @Test func statePersistence() throws {
        let suite = "MacBridgeUpdateTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UpdateStateStore(defaults: defaults)
        #expect(store.load() == UpdateState())
        #expect(store.load().autoCheckEnabled)
        var s = UpdateState()
        s.autoCheckEnabled = false
        s.lastAttempt = t0
        s.cachedUpdate = AvailableUpdate(version: SemanticVersion(major: 1, minor: 0, patch: 0))
        store.save(s)
        #expect(store.load() == s)
    }

    @Test func checkerSendsFixedAnonymousRequest() async throws {
        let body = try fixture("release_newer")
        let captured = RequestBox()
        let checker = UpdateChecker { request in
            captured.set(request)
            return (body, 200)
        }
        let r = await checker.check(current: current)
        #expect(r == .success(.available(AvailableUpdate(version: SemanticVersion(major: 0, minor: 2, patch: 0)))))
        let req = try #require(captured.get())
        #expect(req.url?.absoluteString == "https://api.github.com/repos/OndrejAdamec/MacBridge/releases/latest")
        #expect(req.httpMethod == "GET")
        #expect(req.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(req.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(req.value(forHTTPHeaderField: "User-Agent") == "MacBridge-UpdateCheck/0.1.2")
        #expect(!req.httpShouldHandleCookies)
    }

    @Test func checkerMapsTransportFailures() async {
        let offline = UpdateChecker { _ in throw URLError(.notConnectedToInternet) }
        #expect(await offline.check(current: current) == .failure(.offline))
        let any = UpdateChecker { _ in (Data(), 200) }
        #expect(await any.check(current: nil) == .failure(.unknownCurrentVersion))
    }
}

private final class RequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: URLRequest?
    func set(_ r: URLRequest) { lock.withLock { request = r } }
    func get() -> URLRequest? { lock.withLock { request } }
}
