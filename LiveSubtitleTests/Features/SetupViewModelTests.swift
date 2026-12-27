import Foundation
#if FEATURES_HOST_CHECK
#else
import Testing
@testable import LiveSubtitle
#endif

@MainActor
func featureMainActorEventually(
    _ message: String,
    condition: @MainActor () -> Bool
) async throws {
    for _ in 0..<500 {
        if condition() { return }
        await Task.yield()
    }
    throw FeatureTestFailure(message: message)
}

@MainActor
func testInitialSetupAndResources() async throws {
    let profile = makeFeatureProfile()
    let defaults = FeatureTestRig(profiles: [profile], keyedProfileIDs: [profile.id])
    let setup = defaults.makeSetupViewModel()
    await setup.load()
    try featureRequire(setup.requestedMode == .local, "initial mode was not local")
    try featureRequire(setup.sourceLanguage.rawValue == "en", "English suggestion was not visible")
    try featureRequire(setup.targetLanguage.rawValue == "zh-Hans", "zh-Hans suggestion was not visible")
    try featureRequire(setup.availableSourceLanguages.map(\.rawValue) == ["en", "en-US"], "source choices were not editable")
    try featureRequire(setup.availableTargetLanguages.map(\.rawValue) == ["zh-Hans", "zh-Hant"], "target choices were not editable")

    await setup.selectTargetLanguage(LanguageIdentifier(rawValue: "en"))
    setup.start()
    for _ in 0..<5 { await Task.yield() }
    try featureRequire(await defaults.session.preparedConfigs.isEmpty, "same-language selection started preparation")

    await setup.selectTargetLanguage(LanguageIdentifier(rawValue: "zh-Hans"))
    await defaults.capability.setReport(CapabilityReport(
        sourceLanguages: [LanguageIdentifier(rawValue: "en")],
        targetLanguages: [LanguageIdentifier(rawValue: "zh-Hans")],
        assets: LanguageAssetStatus(recognition: .unsupported, localTranslation: .ready),
        blockers: [.unsupportedLanguage]
    ))
    setup.start()
    for _ in 0..<5 { await Task.yield() }
    try featureRequire(defaults.assets.prepareCount == 0, "unsupported language attempted asset preparation")

    let aiProfile = makeFeatureProfile()
    let aiRig = FeatureTestRig(
        preferences: makeFeaturePreferences(mode: .ai, profileID: aiProfile.id),
        profiles: [aiProfile],
        keyedProfileIDs: [aiProfile.id],
        assetStatus: LanguageAssetStatus(recognition: .missing, localTranslation: .missing)
    )
    let aiSetup = aiRig.makeSetupViewModel()
    await aiSetup.load()
    aiSetup.start()
    try await featureMainActorEventually("AI did not prepare local fallback assets") {
        aiRig.assets.prepareCount == 1
    }
    try featureRequire(!aiSetup.statusText.contains("%"), "preparation invented percentage progress")

    await aiRig.capability.setReport(CapabilityReport(
        sourceLanguages: [LanguageIdentifier(rawValue: "en")],
        targetLanguages: [LanguageIdentifier(rawValue: "zh-Hans")],
        assets: LanguageAssetStatus(recognition: .ready, localTranslation: .ready),
        blockers: []
    ))
    aiRig.assets.setStatus(LanguageAssetStatus(recognition: .ready, localTranslation: .ready))
    aiRig.assets.emit(.finished)
    aiRig.assets.finish()
    try await featureEventually("prepared AI session did not start") {
        await aiRig.session.preparedConfigs.count == 1
    }
    let config = try await featureUnwrapConfig(aiRig.session)
    try featureRequire(config.requestedMode == .ai, "start lost the requested AI mode")
    try featureRequire(aiRig.log.values.contains("start"), "ready resources did not lead to capture start")

    let blockedRig = FeatureTestRig(
        preferences: makeFeaturePreferences(mode: .ai, profileID: aiProfile.id),
        profiles: [aiProfile],
        keyedProfileIDs: [aiProfile.id],
        assetStatus: LanguageAssetStatus(recognition: .ready, localTranslation: .missing)
    )
    let blockedSetup = blockedRig.makeSetupViewModel()
    await blockedSetup.load()
    blockedSetup.start()
    try await featureMainActorEventually("missing local translation did not enter preparation") {
        blockedRig.assets.prepareCount == 1
    }
    blockedRig.assets.emit(.finished)
    blockedRig.assets.finish()
    try await featureMainActorEventually("missing local fallback did not leave preparing state") {
        !blockedSetup.isPreparing
    }
    try featureRequire(await blockedRig.session.preparedConfigs.isEmpty, "AI started without local fallback resources")
}

@MainActor
func testDefaultLanguagesResolveToRegionalCandidates() async throws {
    let ready = LanguageAssetStatus(recognition: .ready, localTranslation: .ready)
    let rig = FeatureTestRig(capabilityReport: CapabilityReport(
        sourceLanguages: [LanguageIdentifier(rawValue: "en_GB"), LanguageIdentifier(rawValue: "en_US")],
        targetLanguages: [LanguageIdentifier(rawValue: "zh_Hant_TW"), LanguageIdentifier(rawValue: "zh_Hans_CN")],
        assets: ready, blockers: []
    ))
    let setup = rig.makeSetupViewModel()
    await setup.load()
    try featureRequire(setup.sourceLanguage.rawValue == "en_US", "English default did not resolve to the SDK regional candidate")
    try featureRequire(setup.targetLanguage.rawValue == "zh_Hans_CN", "Simplified Chinese default did not retain its script when resolving")
    try featureRequire(setup.availableSourceLanguages.contains(setup.sourceLanguage), "resolved source has no Picker tag")
    try featureRequire(setup.availableTargetLanguages.contains(setup.targetLanguage), "resolved target has no Picker tag")
    let configs = await rig.capability.checkedConfigs
    try featureRequire(configs.last?.sourceLanguage.rawValue == "en_US" && configs.last?.targetLanguage.rawValue == "zh_Hans_CN",
                       "resource status was not rechecked for the resolved language pair")
}

@MainActor
func testLanguagePickerRetainsSelectionWhileCapabilitiesLoad() async throws {
    let rig = FeatureTestRig(preferences: makeFeaturePreferences(source: "en-GB", target: "zh-Hant"), capabilityReport: CapabilityReport(
        sourceLanguages: [LanguageIdentifier(rawValue: "en_US")],
        targetLanguages: [LanguageIdentifier(rawValue: "zh_Hans_CN")],
        assets: LanguageAssetStatus(recognition: .unsupported, localTranslation: .unsupported),
        blockers: [.unsupportedLanguage]
    ))
    let setup = rig.makeSetupViewModel()
    await rig.capability.suspendNextCheck()
    let loading = Task { await setup.load() }
    try await featureEventually("capability load did not suspend") { await rig.capability.checkedConfigs.count == 1 }
    try featureRequire(setup.availableSourceLanguages.contains(setup.sourceLanguage), "stored source has no Picker tag while capabilities load")
    try featureRequire(setup.availableTargetLanguages.contains(setup.targetLanguage), "stored target has no Picker tag while capabilities load")
    await rig.capability.releaseCheck()
    await loading.value
    try featureRequire(setup.sourceLanguage.rawValue == "en-GB", "unavailable regional selection silently changed to a supported region")
    try featureRequire(setup.targetLanguage.rawValue == "zh-Hant", "Traditional Chinese silently changed script")
    try featureRequire(setup.availableSourceLanguages.contains(setup.sourceLanguage), "unavailable source has no Picker tag")
    try featureRequire(setup.availableTargetLanguages.contains(setup.targetLanguage), "unavailable target has no Picker tag")
    setup.start()
    try await featureMainActorEventually("unsupported pair did not finish checking") { !setup.isPreparing }
    try featureRequire(await rig.session.preparedConfigs.isEmpty, "unsupported retained selection started a session")
    try featureRequire(setup.assetStatus.recognition == .unsupported, "retained Picker selection was treated as supported")
}

func featureUnwrapConfig(_ session: FeatureSessionDouble) async throws -> SessionConfig {
    guard let config = await session.preparedConfigs.first else {
        throw FeatureTestFailure(message: "missing prepared config")
    }
    return config
}

@MainActor
func testCancelledPreparationNeverStartsCapture() async throws {
    let rig = FeatureTestRig(
        assetStatus: LanguageAssetStatus(recognition: .missing, localTranslation: .missing)
    )
    let setup = rig.makeSetupViewModel()
    await setup.load()
    setup.start()
    try await featureMainActorEventually("preparation did not begin") {
        rig.assets.prepareCount == 1 && setup.isPreparing
    }
    try featureRequire(!setup.statusText.contains("%"), "indeterminate preparation displayed a percentage")
    setup.cancelPreparation()
    try await featureMainActorEventually("cancelled preparation remained busy") {
        !setup.isPreparing
    }
    for _ in 0..<10 { await Task.yield() }
    try featureRequire(await rig.session.preparedConfigs.isEmpty, "cancelled preparation prepared a session")
    try featureRequire(!rig.log.values.contains("start"), "cancelled preparation started capture")
    try featureRequire(rig.assets.cancelCount == 1, "cancellation did not reach the asset manager")
}

@MainActor
func testDisplayOnlyUpdate() async throws {
    let rig = FeatureTestRig()
    let setup = rig.makeSetupViewModel()
    await setup.load()
    try featureRequire(setup.display.displayCount == 3, "default display count was not three")
    try featureRequire(setup.display.displayStyle == .bilingual, "default style was not bilingual")

    await setup.updateDisplay(count: 1, style: .translationOnly)
    await setup.updateDisplay(count: 10, style: .bilingual)
    let displays = await rig.session.displays
    try featureRequire(displays.map(\.displayCount) == [1, 10], "display count did not cover the 1...10 bounds")
    try featureRequire(displays.first?.displayStyle == .translationOnly, "translation-only style was not applied")
    try featureRequire(!rig.log.values.contains("start"), "display update started a session")
    try featureRequire(!rig.log.values.contains("prepare"), "display update reprepared a session")
    try featureRequire(!rig.log.values.contains { $0.hasPrefix("selectMode") }, "display update changed translation mode")

    await setup.updateDisplay(count: 0, style: .translationOnly)
    await setup.updateDisplay(count: 11, style: .translationOnly)
    try featureRequire(await rig.session.displays.count == 2, "out-of-range display count reached the session")
}

@MainActor
func testLanguageChangeStopsAndRequiresRestart() async throws {
    let profile = makeFeatureProfile()
    let rig = FeatureTestRig(
        preferences: makeFeaturePreferences(mode: .ai, profileID: profile.id),
        profiles: [profile],
        keyedProfileIDs: [profile.id]
    )
    let setup = rig.makeSetupViewModel()
    await setup.load()
    await rig.session.emit(makeFeatureStatus(phase: .running, requestedMode: .ai, effectiveMode: .ai))
    try await featureMainActorEventually("running status was not observed") {
        setup.sessionStatus?.phase == .running
    }

    await setup.selectSourceLanguage(LanguageIdentifier(rawValue: "en-US"))
    try featureRequire(await rig.session.stopReasons.count == 1, "language change did not stop exactly once")
    try featureRequire(rig.assets.releaseCount == 1, "language change retained old reservations")
    try featureRequire(!rig.log.values.contains("start"), "language change restarted capture")

    let cloud = rig.makeCloudViewModel()
    await cloud.load()
    try featureRequire(await rig.session.stopReasons.count == 1, "viewing settings stopped the session")
    await cloud.testConnection()
    try featureRequire(await rig.connectionTester.testedProfiles.count == 1, "explicit connection test did not run")
    try featureRequire(!rig.log.values.contains("restoreAI"), "successful connectivity automatically restored AI")
    try featureRequire(!rig.log.values.contains("selectMode.ai"), "successful connectivity selected AI")

    await rig.session.emit(makeFeatureStatus(phase: .running, requestedMode: .ai, effectiveMode: .localFallback))
    await setup.restoreAI()
    try featureRequire(rig.log.values.contains("restoreAI"), "explicit recovery did not restore AI")
    await setup.stop()
    try featureRequire(await rig.session.stopReasons.count == 2, "user stop did not reach the session")
}

@MainActor
func testUserFacingStates() async throws {
    let rig = FeatureTestRig()
    let setup = rig.makeSetupViewModel()
    await setup.load()

    await rig.session.emit(makeFeatureStatus(phase: .running))
    try await featureMainActorEventually("waiting state was not presented") {
        setup.statusText.contains("等待声音")
    }
    await rig.session.emit(makeFeatureStatus(phase: .running, requestedMode: .ai, effectiveMode: .localFallback))
    try await featureMainActorEventually("fallback state was not understandable") {
        setup.statusText.contains("本地翻译")
    }
    await rig.session.emit(makeFeatureStatus(phase: .running, requestedMode: .ai, effectiveMode: .localFallback, failure: .firstTextTimeout))
    try await featureMainActorEventually("missing AI fallback reason") {
        setup.statusText.contains("首个译文") && setup.statusText.contains("本地翻译")
    }
    await rig.session.emit(makeFeatureStatus(phase: .failed, failure: .localTranslationFailed))
    try await featureMainActorEventually("local failure was not understandable") {
        setup.statusText.contains("本地翻译失败")
    }
    let forbiddenTerms = ["SpeechTranscriber", "DictationTranscriber", "SDK", "queue"]
    for term in forbiddenTerms {
        try featureRequire(!setup.statusText.contains(term), "user state leaked internal term \(term)")
    }
}

#if FEATURES_HOST_CHECK
@main
private struct FeaturesHostChecks {
    static func main() async throws {
        let checks: [(String, @MainActor () async throws -> Void)] = [
            ("testInitialSetupAndResources", testInitialSetupAndResources),
            ("testDefaultLanguagesResolveToRegionalCandidates", testDefaultLanguagesResolveToRegionalCandidates),
            ("testLanguagePickerRetainsSelectionWhileCapabilitiesLoad", testLanguagePickerRetainsSelectionWhileCapabilitiesLoad),
            ("testCancelledPreparationNeverStartsCapture", testCancelledPreparationNeverStartsCapture),
            ("testCloudSaveIsNotEnableAI", testCloudSaveIsNotEnableAI),
            ("testCloudMutationOrder", testCloudMutationOrder),
            ("testDisplayOnlyUpdate", testDisplayOnlyUpdate),
            ("testLanguageChangeStopsAndRequiresRestart", testLanguageChangeStopsAndRequiresRestart),
            ("testUserFacingStates", testUserFacingStates),
            ("testModeChangeDuringPreparationCannotStartOldAIConfig", testModeChangeDuringPreparationCannotStartOldAIConfig),
            ("testRunningModeChangeUsesLatestIntent", testRunningModeChangeUsesLatestIntent),
            ("testCancelledPreparationCanRetry", testCancelledPreparationCanRetry),
            ("testSetupAndCloudDoNotOverwriteProfileSelection", testSetupAndCloudDoNotOverwriteProfileSelection),
            ("testNilProfileSelectionIsNotImplicitlyPersisted", testNilProfileSelectionIsNotImplicitlyPersisted),
            ("testDisplayUpdatesApplyOnlyLatestIntentAfterAwait", testDisplayUpdatesApplyOnlyLatestIntentAfterAwait),
            ("testCloudMutationsAreSerialized", testCloudMutationsAreSerialized),
            ("testCloudFailureOrderKeepsKeyAndRevisionConsistent", testCloudFailureOrderKeepsKeyAndRevisionConsistent),
            ("testConnectionRequiresSavedDraft", testConnectionRequiresSavedDraft),
            ("testConnectionResultCannotOverwriteNewProfile", testConnectionResultCannotOverwriteNewProfile),
            ("testConnectionResultCannotOverwriteNewRevision", testConnectionResultCannotOverwriteNewRevision)
        ]
        var failures: [String] = []
        for (name, check) in checks {
            print("RUN \(name)")
            do {
                try await check()
                print("PASS \(name)")
            } catch {
                print("FAIL \(name): \(error)")
                failures.append(name)
            }
        }
        print("\(checks.count - failures.count)/\(checks.count) Features host checks passed; no iOS UI/device behavior tested.")
        if !failures.isEmpty {
            throw FeatureTestFailure(message: "failed: \(failures.joined(separator: ", "))")
        }
    }
}
#else
struct SetupViewModelTests {
    @Test @MainActor func testHintLimit200() async {
        let rig = FeatureTestRig()
        let setup = rig.makeSetupViewModel()
        await setup.load()
        setup.updateTopicHint(String(repeating: "👩‍🚀", count: 201))
        #expect(setup.topicHint.count == 200)
        #expect(setup.hintTruncated)
    }

    @Test @MainActor func testHintAppliedNextSession() async throws {
        let rig = FeatureTestRig()
        let setup = rig.makeSetupViewModel()
        await setup.load()
        setup.updateTopicHint("F1")
        setup.start()
        try await featureEventually("missing session") { await rig.session.preparedConfigs.count == 1 }
        setup.updateTopicHint("Mars")
        #expect(await rig.session.preparedConfigs.first?.topicHint == "F1")
        await setup.stop()
        setup.start()
        try await featureEventually("missing next session") { await rig.session.preparedConfigs.count == 2 }
        #expect(await rig.session.preparedConfigs.last?.topicHint == "Mars")
    }

    @Test @MainActor func defaultLanguagesResolveToRegionalCandidates() async throws { try await testDefaultLanguagesResolveToRegionalCandidates() }
    @Test @MainActor func languagePickerRetainsSelectionWhileCapabilitiesLoad() async throws { try await testLanguagePickerRetainsSelectionWhileCapabilitiesLoad() }
    @Test @MainActor func initialSetupAndResources() async throws { try await testInitialSetupAndResources() }
    @Test @MainActor func cancelledPreparationNeverStartsCapture() async throws { try await testCancelledPreparationNeverStartsCapture() }
    @Test @MainActor func displayOnlyUpdate() async throws { try await testDisplayOnlyUpdate() }
    @Test @MainActor func languageChangeStopsAndRequiresRestart() async throws { try await testLanguageChangeStopsAndRequiresRestart() }
    @Test @MainActor func userFacingStates() async throws { try await testUserFacingStates() }
}
#endif

#if !FEATURES_HOST_CHECK
extension SetupViewModelTests {
    @Test(arguments: ["stop", "cancel", "language", "mode"])
    @MainActor func startupCancellationReachesSessionBeforeWaiting(action: String) async throws {
        let rig = FeatureTestRig()
        let setup = rig.makeSetupViewModel()
        await setup.load()
        await rig.session.suspendNextStart()
        setup.start()
        try await featureEventually("start did not suspend") { await rig.session.isWaitingForStart }
        let operation = Task { @MainActor in
            switch action {
            case "stop": await setup.stop()
            case "cancel": setup.cancelPreparation()
            case "language": await setup.selectSourceLanguage(.init(rawValue: "en-GB"))
            default: await setup.selectMode(.ai)
            }
        }
        var reachedStop = false
        for _ in 0..<1_000 {
            if await !rig.session.stopReasons.isEmpty { reachedStop = true; break }
            await Task.yield()
        }
        // Always release the seam, including on RED, so a failed test cannot hang.
        await rig.session.releaseStart()
        await operation.value
        #expect(reachedStop, "UI waited for startup before invoking session.stop")
        try await featureMainActorEventually("cancellation remained busy") { !setup.isPreparing }
    }
}
#endif
