#if !TASK10_HOST_CHECK
import Foundation
import Testing
@testable import LiveSubtitle

struct TranslationContextTests {
    @Test func queuedWorkCannotRestoreOldContext() async throws {
        let rig = try await task10MakeRig()
        for i in 0...2 { await rig.scheduler.submit(task10Segment(start: Int64(i * 1000))) }
        try await task10Eventually("slots missing") { await rig.ai.receivedJobs.count == 2 }
        await rig.scheduler.resetContext()
        await rig.ai.succeed(await rig.ai.receivedJobs[0])
        try await task10Eventually("queued job missing") { await rig.ai.receivedJobs.count == 3 }
        #expect(await rig.ai.receivedJobs[2].context.isEmpty)
        await rig.ai.succeed(await rig.ai.receivedJobs[1])
        await rig.scheduler.submit(task10Segment(start: 3000))
        try await task10Eventually("next job missing") { await rig.ai.receivedJobs.count == 4 }
        #expect(await rig.ai.receivedJobs[3].context.isEmpty)
        await task10Stop(rig)
    }

    @Test func testContextBoundedBySegmentsAndCharacters() async throws {
        let rig = try await task10MakeRig()
        for i in 0...5 {
            await rig.scheduler.submit(task10Segment(start: Int64(i * 1000), text: String(i)))
            try await task10Eventually("missing job") { await rig.ai.receivedJobs.count > i }
            let job = await rig.ai.receivedJobs[i]
            if i == 4 { #expect(job.context.map(\.sourceText) == ["1","2","3"]) }
            if i == 5 { #expect(job.context.map(\.sourceText) == ["3","4"]) }
            await rig.ai.succeed(job, text: String(repeating: "字", count: i < 2 ? 1 : 200))
            try await task10Eventually("missing result") { await task10Translations(rig.collector.events).count > i }
        }
        await task10Stop(rig)
    }

    @Test func testContextResetsOnSilenceDiscontinuityAndEpoch() async throws {
        let rig = try await task10MakeRig()
        for (i, start) in [0, 6000, 12001, 13001, 14001].enumerated() {
            if i == 3 { await rig.scheduler.resetContext() }
            if i == 4 {
                try await rig.scheduler.setMode(.ai, identity: task10Identity(sessionID: rig.identity.sessionID, engineEpoch: 3),
                                                config: rig.config, profile: rig.profile)
            }
            await rig.scheduler.submit(task10Segment(start: Int64(start)))
            try await task10Eventually("missing job") { await rig.ai.receivedJobs.count > i }
            let job = await rig.ai.receivedJobs[i]
            #expect(job.context.count == (i == 1 ? 1 : 0))
            await rig.ai.succeed(job)
        }
        await task10Stop(rig)
    }

    @Test func testContextUsesOnlyFinalAIText() async throws {
        let rig = try await task10MakeRig()
        await rig.scheduler.submit(task10Segment(stability: .provisional))
        try await task10Eventually("draft missing") { await rig.local.receivedJobs.count == 1 }
        await rig.local.succeed(await rig.local.receivedJobs[0], text: "draft")
        await rig.scheduler.submit(task10Segment(text: "first"))
        try await task10Eventually("final missing") { await rig.ai.receivedJobs.count == 1 }
        await rig.ai.succeed(await rig.ai.receivedJobs[0], text: "译文")
        try await task10Eventually("translation missing") { await task10Translations(rig.collector.events).count == 2 }
        await rig.scheduler.submit(task10Segment(start: 1000))
        try await task10Eventually("second missing") { await rig.ai.receivedJobs.count == 2 }
        #expect(await rig.ai.receivedJobs[1].context == [.init(sourceText: "first", translatedText: "译文")])
        await task10Stop(rig)
    }
}
#endif
