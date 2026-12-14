import CoreGraphics
import Foundation
import Testing
@testable import LiveSubtitle

@MainActor
@Suite(.serialized)
struct AcceptanceCaptionTests {
    @Test func testA15A16DisplayChangesReuseRetainedTranslations() async throws {
        try await withAcceptanceRig(mode: .local) { rig in
            for index in 0..<10 {
                let text = "Display fixture \(index)."
                await rig.emit(text, at: Int64(index) * 2_000)
                try await rig.waitForTranslation(text)
            }
            let identity = await rig.session.currentStatus.identity
            let callsBeforeDisplayChanges = await rig.localCalls.count
            #expect(callsBeforeDisplayChanges == 10)
            for count in [3, 1, 10, 3] {
                for style in [DisplayStyle.bilingual, .translationOnly] {
                    await rig.session.setDisplay(.init(displayCount: count, displayStyle: style))
                    let snapshot = try #require(rig.renderer.latest)
                    #expect(snapshot.displayCount == count)
                    #expect(snapshot.displayStyle == style)
                    #expect(snapshot.segments.count == RuntimePolicy.retainedSegmentLimit)
                    let layout = SubtitleLayout(snapshot: snapshot, size: CGSize(width: 640, height: 1_400))
                    let visible = Set(layout.lines.compactMap(\.segmentID))
                    #expect(visible == Set(snapshot.segments.suffix(count).map(\.segmentID)))
                    if style == .translationOnly { #expect(!layout.lines.contains { $0.role == .source }) }
                }
            }
            #expect(await rig.session.currentStatus.identity == identity)
            #expect(await rig.localCalls.count == callsBeforeDisplayChanges)
            #expect(rig.source.startCount == 1)
            #expect(await rig.speech.startCount == 1)
            #expect(AcceptanceHTTP.bodies(host: rig.host).isEmpty)
        }
    }


    @Test func testA14CheckpointRolloverDoesNotLoseAnUtterance() async throws {
        try await withAcceptanceRig(mode: .local) { rig in
            for index in 0..<10 {
                let text = "Checkpoint fixture \(index)."
                await rig.emit(text, at: Int64(index) * 2_000)
                try await rig.waitForTranslation(text)
            }
            await rig.emit("Eleventh fixture.", at: 20_000)
            await rig.emit("Twelfth fixture.", at: 22_000)
            try await rig.waitForTranslation("Twelfth fixture.")
            #expect(rig.translated("Eleventh fixture.") != nil,
                    "A14: bounded checkpoint rollover must not discard the triggering utterance")
            #expect(rig.renderer.latest?.segments.count == RuntimePolicy.retainedSegmentLimit)
        }
    }

    @Test func testCumulativeJapaneseResultsReplaceOneTranslationRow() async throws {
        try await withAcceptanceRig(mode: .local) { rig in
            await rig.session.setDisplay(.init(displayCount: 3, displayStyle: .translationOnly))
            let utterance = UUID()
            let updates: [(String, Int64, Int64, Bool)] = [
                ("ただいま", 0, 600, false),
                ("ただいま確認", 0, 1_250, false),
                ("ただいま確認します", 0, 2_200, false),
                ("ただいま確認します。", 100, 2_450, true)
            ]
            var originalSegmentID: UUID?
            for (revision, update) in updates.enumerated() {
                let (text, start, end, final) = update
                let arrival = UInt64(revision) * 950
                rig.clock.advance(toMilliseconds: arrival)
                let range = task06Range(start, end)
                let coarseSpan = TranscriptSpan(characterRange: 0..<text.count, audioRange: range)
                await rig.speech.emit(.transcript(task06Event(utteranceID: utterance,
                    revision: UInt64(revision), text: text, range: range, spans: [coarseSpan],
                    isFinal: final, receivedAt: rig.clock.now())))
                rig.clock.advance(toMilliseconds: arrival + 480)
                if revision == 1 { continue }
                try await rig.waitForTranslation(text)
                let snapshot = try #require(rig.renderer.latest)
                let ids = Set(SubtitleLayout(snapshot: snapshot, size: CGSize(width: 960, height: 540))
                    .lines.compactMap(\.segmentID))
                #expect(snapshot.segments.count == 1)
                #expect(ids.count == 1)
                let id = try #require(snapshot.segments.first(where: { $0.sourceText == text })?.segmentID)
                if let originalSegmentID { #expect(id == originalSegmentID) }
                else { originalSegmentID = id }
            }

            await rig.emit("ただいま確認します。", at: 4_000)
            try await integrationEventually("Distinct speech with the same text must keep its own caption") {
                rig.renderer.latest?.segments.count == 2 &&
                    rig.renderer.latest?.segments.allSatisfy {
                        if case .translated = $0.translationState { return true }
                        return false
                    } == true
            }
        }
    }

    // Segmenter emits remove + upsert when final speech merges provisional rows.
    // This catches a coordinator/store contract gap that isolated module suites cannot see.
    @Test func testA13MergedFinalRemovesSupersededRowsFromDisplay() async throws {
        try await withAcceptanceRig(mode: .local) { rig in
            let utteranceID = UUID()
            for (revision, text, end) in [(0, "Alpha.", 1_000), (1, "Alpha.Bravo.", 2_000)] {
                await rig.speech.emit(.transcript(task06Event(utteranceID: utteranceID,
                    revision: UInt64(revision), text: text, range: task06Range(0, Int64(end)),
                    receivedAt: rig.clock.now())))
                try await integrationEventually("Provisional row was not displayed") {
                    (rig.renderer.latest?.segments.count ?? 0) == revision + 1
                }
            }
            await rig.speech.emit(.transcript(task06Event(utteranceID: utteranceID, revision: 2,
                text: "Alpha.Bravo.", range: task06Range(0, 2_000), isFinal: true,
                receivedAt: rig.clock.now())))
            try await rig.waitForTranslation("Alpha.Bravo.")
            #expect(rig.renderer.latest?.segments.map(\.sourceText) == ["Alpha.Bravo."],
                    "A13: superseded provisional rows must disappear after final merge")
        }
    }
}
