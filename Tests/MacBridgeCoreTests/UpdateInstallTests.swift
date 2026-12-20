import Foundation
import Testing
@testable import MacBridgeCore

private let validKey = Data(repeating: 7, count: 32).base64EncodedString()

private func info(feed: String? = SparkleConfiguration.expectedFeedURL, key: String? = validKey,
                  signedFeed: Bool? = true) -> [String: Any] {
    var d: [String: Any] = [:]
    if let feed { d["SUFeedURL"] = feed }
    if let key { d["SUPublicEDKey"] = key }
    if let signedFeed { d["SURequireSignedFeed"] = signedFeed }
    return d
}

@Suite("Instalace aktualizací: konfigurace Sparkle (fail closed)")
struct SparkleConfigurationTests {
    @Test func acceptsPinnedConfiguration() throws {
        let c = try SparkleConfiguration.validate(infoDictionary: info()).get()
        #expect(c.feedURL.absoluteString == "https://github.com/OndrejAdamec/MacBridge/releases/latest/download/appcast.xml")
    }

    @Test func rejectsEverythingElse() {
        #expect(SparkleConfiguration.validate(infoDictionary: info(feed: nil)) == .failure(.missingFeedURL))
        #expect(SparkleConfiguration.validate(infoDictionary: info(feed: "https://evil.example.com/appcast.xml")) == .failure(.unexpectedFeedURL))
        #expect(SparkleConfiguration.validate(infoDictionary: info(feed: "http://github.com/OndrejAdamec/MacBridge/releases/latest/download/appcast.xml")) == .failure(.unexpectedFeedURL))
        #expect(SparkleConfiguration.validate(infoDictionary: info(key: nil)) == .failure(.missingPublicKey))
        #expect(SparkleConfiguration.validate(infoDictionary: info(key: "__SPARKLE_PUBLIC_KEY__")) == .failure(.missingPublicKey))
        #expect(SparkleConfiguration.validate(infoDictionary: info(key: "not base64!")) == .failure(.invalidPublicKey))
        #expect(SparkleConfiguration.validate(infoDictionary: info(key: Data(count: 31).base64EncodedString())) == .failure(.invalidPublicKey))
        #expect(SparkleConfiguration.validate(infoDictionary: info(signedFeed: nil)) == .failure(.signedFeedNotRequired))
        #expect(SparkleConfiguration.validate(infoDictionary: info(signedFeed: false)) == .failure(.signedFeedNotRequired))
    }

    /// Kontrola skutečného Resources/Info.plist v repozitáři: připnutý klíč, oficiální kanál,
    /// podepsaný kanál vyžadován a automatická instalace ve výchozím stavu vypnutá.
    @Test func repositoryInfoPlistIsPinnedAndSafe() throws {
        let plistURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let dict = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        _ = try SparkleConfiguration.validate(infoDictionary: dict).get()
        #expect(dict["SUAutomaticallyUpdate"] as? Bool == false)
        #expect(dict["SUEnableAutomaticChecks"] as? Bool == true)
        #expect(dict["SUScheduledCheckInterval"] as? Int == 86400)
        #expect(dict["SUVerifyUpdateBeforeExtraction"] as? Bool == true)
    }
}

@Suite("Instalace aktualizací: bezpečný restart")
struct RelaunchSafetyTests {
    @Test func activityBlocksRestart() {
        #expect(ControlActivity.idle.isSafeToRestart)
        #expect(ControlActivity.idle.czechBlockingReason == nil)
        let sharing = ControlActivity(sharingEnabled: true, acceptingInput: false, remoteActive: false)
        let accepting = ControlActivity(sharingEnabled: false, acceptingInput: true, remoteActive: false)
        let remote = ControlActivity(sharingEnabled: true, acceptingInput: false, remoteActive: true)
        for a in [sharing, accepting, remote] { #expect(!a.isSafeToRestart) }
        #expect(remote.czechBlockingReason == "právě ovládáte druhý Mac")
        #expect(accepting.czechBlockingReason == "je zapnuté přijímání vstupu")
    }

    @Test func gatePostponesUntilSafeAndPreparesFirst() {
        let gate = RelaunchGate()
        var log: [String] = []
        let active = ControlActivity(sharingEnabled: true, acceptingInput: false, remoteActive: false)
        #expect(gate.shouldPostpone(activity: active) { log.append("relaunch") })
        #expect(gate.isPending)
        // Stále aktivní → nic.
        #expect(!gate.resumeIfSafe(activity: active) { log.append("prepare") })
        #expect(log.isEmpty)
        // Bezpečno → nejdřív uvolnit vstup, pak restart; právě jednou.
        #expect(gate.resumeIfSafe(activity: .idle) { log.append("prepare") })
        #expect(log == ["prepare", "relaunch"])
        #expect(!gate.resumeIfSafe(activity: .idle) { log.append("prepare") })
        #expect(log.count == 2)
    }

    @Test func gateDoesNotPostponeWhenIdle() {
        let gate = RelaunchGate()
        #expect(!gate.shouldPostpone(activity: .idle) {})
        #expect(!gate.isPending)
    }
}

@Suite("Instalace aktualizací: uložený stav")
struct UpdateStateMigrationTests {
    @Test func legacyStateKeepsValuesAndDefaultsAutoInstallOff() throws {
        // Stav uložený verzí bez automatické instalace.
        let legacy = #"{"autoCheckEnabled":false,"lastAttempt":800000000,"cachedUpdate":{"version":{"major":0,"minor":2,"patch":0}}}"#
        let s = try JSONDecoder().decode(UpdateState.self, from: Data(legacy.utf8))
        #expect(s.autoCheckEnabled == false)
        #expect(s.autoInstallEnabled == false)
        #expect(s.lastAttempt == Date(timeIntervalSinceReferenceDate: 800_000_000))
        #expect(s.cachedUpdate?.version == SemanticVersion(major: 0, minor: 2, patch: 0))
        #expect(UpdateState().autoInstallEnabled == false)
        let empty = try JSONDecoder().decode(UpdateState.self, from: Data("{}".utf8))
        #expect(empty == UpdateState())
    }
}
