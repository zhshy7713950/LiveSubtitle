import Foundation
import Synchronization
#if !TASK06_HOST_CHECK
import Testing
@testable import LiveSubtitle
#endif

private final class Task06Clock: MonotonicClock, Sendable {
    private let ticks = Mutex<UInt64>(0)

    func now() -> MonotonicInstant {
        MonotonicInstant(uptimeNanoseconds: ticks.withLock { $0 })
    }

    func advance(toMilliseconds milliseconds: UInt64) {
        ticks.withLock { $0 = milliseconds * 1_000_000 }
    }

    func sleep(until deadline: MonotonicInstant) async throws {
        while now().uptimeNanoseconds < deadline.uptimeNanoseconds {
            try Task.checkCancellation()
            await Task.yield()
        }
        try Task.checkCancellation()
    }
}

private actor Task06SpeechBuffer {
    private var events: [SpeechEvent] = []
    private var waiter: CheckedContinuation<SpeechEvent?, Never>?
    private var readWaiters: [CheckedContinuation<Void, Never>] = []
    private var closed = false

    func push(_ event: SpeechEvent) {
        if let waiter {
            self.waiter = nil
            waiter.resume(returning: event)
        } else {
            events.append(event)
        }
    }

    func next() async -> SpeechEvent? {
        if !events.isEmpty { return events.removeFirst() }
        if closed { return nil }
        return await withCheckedContinuation { continuation in
            waiter = continuation
            for readWaiter in readWaiters { readWaiter.resume() }
            readWaiters.removeAll()
        }
    }

    func waitForNextRead() async {
        if waiter != nil || closed { return }
        await withCheckedContinuation { readWaiters.append($0) }
    }

    func close() {
        closed = true
        waiter?.resume(returning: nil)
        waiter = nil
        for readWaiter in readWaiters { readWaiter.resume() }
        readWaiters.removeAll()
    }
}

private func task06WaitForInput(_ buffer: Task06SpeechBuffer) async throws {
    await buffer.waitForNextRead()
}

private func task06Flush() async {
    for _ in 0..<12 { await Task.yield() }
}

func task06CharacterSpans(text: String, range: AudioRange) -> [TranscriptSpan] {
    let count = max(text.count, 1)
    let duration = range.end.value - range.start.value
    return (0..<text.count).map { index in
        let start = range.start.value + duration * Int64(index) / Int64(count)
        let end = range.start.value + duration * Int64(index + 1) / Int64(count)
        return TranscriptSpan(characterRange: index..<(index + 1),
                              audioRange: AudioRange(start: AudioTimestamp(value: start, timescale: range.start.timescale),
                                                     end: AudioTimestamp(value: end, timescale: range.start.timescale)))
    }
}

private func checkRevisionReplacesSameSegment() async throws {
    let clock = Task06Clock()
    let segmenter = CaptionSegmenter(clock: clock)
    let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
    let output = await segmenter.start(input: input)
    var iterator = output.makeAsyncIterator()
    let id = UUID()

    continuation.yield(.transcript(task06Event(utteranceID: id, text: "Draft draft", range: task06Range(0, 1_000),
                                               receivedAt: task06Instant(0))))
    await task06Flush()
    clock.advance(toMilliseconds: 300)
    continuation.yield(.transcript(task06Event(utteranceID: id, revision: 1, text: "Draft",
                                               range: task06Range(0, 1_000), receivedAt: task06Instant(300))))
    guard case .upsert(let first)? = await iterator.next() else {
        throw Task06CheckFailure(message: "stable shortened text did not produce a caption")
    }
    clock.advance(toMilliseconds: 400)
    continuation.yield(.transcript(task06Event(utteranceID: id, revision: 2, text: "Draft revised",
                                               range: task06Range(0, 1_400), receivedAt: task06Instant(400))))
    guard case .upsert(let revised)? = await iterator.next() else {
        throw Task06CheckFailure(message: "a revised emitted segment did not update")
    }
    clock.advance(toMilliseconds: 500)
    continuation.yield(.transcript(task06Event(utteranceID: id, revision: 3, text: "Draft revised.",
                                               range: task06Range(0, 1_500), isFinal: true,
                                               receivedAt: task06Instant(500))))
    guard case .upsert(let final)? = await iterator.next() else {
        throw Task06CheckFailure(message: "final punctuation did not update the same segment")
    }
    try task06Require(first.segmentID == revised.segmentID && revised.segmentID == final.segmentID,
                      "revisions must retain segment identity")
    try task06Require(first.sourceText == "Draft" && revised.sourceText == "Draft revised" && final.sourceText == "Draft revised.",
                      "shortening, duplicate words and final punctuation must replace rather than append")
    try task06Require(first.sourceRevision < revised.sourceRevision && revised.sourceRevision < final.sourceRevision,
                      "every emitted source revision must increase")
    try task06Require(final.stability == .final && final.audioRange.end == task06Time(1_500),
                      "final must merge the revised audio range")
    await segmenter.reset()
    continuation.finish()
}

private func checkTimedSegmentation() async throws {
    do {
        let clock = Task06Clock()
        let segmenter = CaptionSegmenter(clock: clock)
        let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
        let output = await segmenter.start(input: input)
        var iterator = output.makeAsyncIterator()
        let id = UUID()
        continuation.yield(.transcript(task06Event(utteranceID: id, text: "pause", range: task06Range(0, 400),
                                                   receivedAt: task06Instant(0))))
        await task06Flush()
        clock.advance(toMilliseconds: 450)
        guard case .upsert(let paused)? = await iterator.next() else {
            throw Task06CheckFailure(message: "pause deadline did not close the caption")
        }
        clock.advance(toMilliseconds: 500)
        let spans = [
            TranscriptSpan(characterRange: 0..<5, audioRange: task06Range(0, 400)),
            TranscriptSpan(characterRange: 5..<10, audioRange: task06Range(500, 900))
        ]
        continuation.yield(.transcript(task06Event(utteranceID: id, revision: 1, text: "pause next",
                                                   range: task06Range(0, 900), spans: spans,
                                                   receivedAt: task06Instant(500))))
        await task06Flush()
        clock.advance(toMilliseconds: 600)
        continuation.yield(.transcript(task06Event(utteranceID: id, revision: 2, text: "pause next",
                                                   range: task06Range(0, 900), spans: spans, isFinal: false,
                                                   receivedAt: task06Instant(600))))
        await task06Flush()
        clock.advance(toMilliseconds: 950)
        guard case .upsert(let next)? = await iterator.next() else {
            throw Task06CheckFailure(message: "post-pause text did not produce a new caption")
        }
        try task06Require(next.segmentID != paused.segmentID && next.sourceText == "next",
                          "text consumed at a pause must not be appended to the next caption; actual=\(next.sourceText.debugDescription), sameID=\(next.segmentID == paused.segmentID)")
        try task06Require(next.audioRange.start == task06Time(500),
                          "the retained caption must use the first retained span's audio start")
        await segmenter.reset()
        continuation.finish()
    }

    do {
        let clock = Task06Clock()
        let segmenter = CaptionSegmenter(clock: clock)
        let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
        let output = await segmenter.start(input: input)
        var iterator = output.makeAsyncIterator()
        let id = UUID()
        continuation.yield(.transcript(task06Event(utteranceID: id, text: "two", range: task06Range(0, 1_000),
                                                   receivedAt: task06Instant(0))))
        await task06Flush()
        clock.advance(toMilliseconds: 300)
        continuation.yield(.transcript(task06Event(utteranceID: id, revision: 1, text: "two seconds",
                                                   range: task06Range(0, 1_800), receivedAt: task06Instant(300))))
        _ = await iterator.next()
        for (index, time) in [700, 1_100, 1_500, 1_900].enumerated() {
            clock.advance(toMilliseconds: UInt64(time))
            continuation.yield(.transcript(task06Event(utteranceID: id, revision: UInt64(index + 2), text: "two seconds",
                                                       range: task06Range(0, 1_800), receivedAt: task06Instant(UInt64(time)))))
            await task06Flush()
            if time == 700 { _ = await iterator.next() }
        }
        clock.advance(toMilliseconds: 2_000)
        await task06Flush()
        clock.advance(toMilliseconds: 2_100)
        let finalSpans = [
            TranscriptSpan(characterRange: 0..<11, audioRange: task06Range(0, 1_800)),
            TranscriptSpan(characterRange: 11..<16, audioRange: task06Range(1_900, 2_100))
        ]
        continuation.yield(.transcript(task06Event(utteranceID: id, revision: 6, text: "two seconds next",
                                                   range: task06Range(0, 2_100), spans: finalSpans, isFinal: false,
                                                   receivedAt: task06Instant(2_100))))
        await task06Flush()
        clock.advance(toMilliseconds: 2_550)
        guard case .upsert(let next)? = await iterator.next() else {
            throw Task06CheckFailure(message: "preferred-duration boundary did not close the old segment")
        }
        try task06Require(next.sourceText == "next", "two-second candidate did not create a fresh segment for later text; actual=\(next.sourceText.debugDescription)")
        await segmenter.reset()
        continuation.finish()
    }

    do {
        let clock = Task06Clock()
        let segmenter = CaptionSegmenter(clock: clock)
        let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
        let output = await segmenter.start(input: input)
        var iterator = output.makeAsyncIterator()
        let text = String(repeating: "x", count: 81)
        continuation.yield(.transcript(task06Event(text: text, range: task06Range(0, 8_100),
                                                   spans: task06CharacterSpans(text: text, range: task06Range(0, 8_100)),
                                                   receivedAt: task06Instant(0))))
        guard case .upsert(let segment)? = await iterator.next() else {
            throw Task06CheckFailure(message: "eighty-character candidate did not emit")
        }
        try task06Require(segment.sourceText.count == 80, "character-based segmentation must use a bounded short prefix")
        await segmenter.reset()
        continuation.finish()
    }

    do {
        let clock = Task06Clock()
        let segmenter = CaptionSegmenter(clock: clock)
        let buffer = Task06SpeechBuffer()
        let input = AsyncStream<SpeechEvent>(unfolding: { await buffer.next() })
        let output = await segmenter.start(input: input)
        var iterator = output.makeAsyncIterator()
        let id = UUID()
        let updates = [(0, "a"), (400, "b"), (800, "c"), (1_200, "d"), (1_600, "e"), (2_000, "f"), (2_400, "g"), (2_800, "h")]
        for (index, update) in updates.enumerated() {
            clock.advance(toMilliseconds: UInt64(update.0))
            await buffer.push(.transcript(task06Event(utteranceID: id, revision: UInt64(index), text: update.1,
                                                range: task06Range(Int64(update.0), Int64(update.0) + 300),
                                                receivedAt: task06Instant(UInt64(update.0)))))
            try await task06WaitForInput(buffer)
        }
        clock.advance(toMilliseconds: 3_000)
        guard case .upsert(let provisional)? = await iterator.next() else {
            throw Task06CheckFailure(message: "three-second provisional deadline did not emit changing text")
        }
        try task06Require(provisional.sourceText == "h" && provisional.stability == .provisional,
                          "provisional deadline must use current text without inventing final stability; actual=\(provisional.sourceText.debugDescription), stability=\(provisional.stability)")
        await segmenter.reset()
        await buffer.close()
    }
}

private func checkNoNextSpeechCallbackStillEmits() async throws {
    let clock = Task06Clock()
    let segmenter = CaptionSegmenter(clock: clock)
    let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
    let output = await segmenter.start(input: input)
    var iterator = output.makeAsyncIterator()
    continuation.yield(.transcript(task06Event(text: "last callback", range: task06Range(0, 300),
                                               receivedAt: task06Instant(0))))
    await task06Flush()
    clock.advance(toMilliseconds: 450)
    guard case .upsert = await iterator.next() else {
        throw Task06CheckFailure(message: "timer emission incorrectly depended on another speech callback")
    }
    await segmenter.reset()
    clock.advance(toMilliseconds: 10_000)
    await task06Flush()
    let afterReset = await iterator.next()
    try task06Require(afterReset == nil, "reset must cancel delayed captions and finish the output")
    continuation.finish()
}

private func checkNoTextNeverCreatesTimerCaption() async throws {
    let clock = Task06Clock()
    let segmenter = CaptionSegmenter(clock: clock)
    let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
    let output = await segmenter.start(input: input)
    var iterator = output.makeAsyncIterator()
    continuation.yield(.transcript(task06Event(text: "", range: task06Range(0, 300), receivedAt: task06Instant(0))))
    await task06Flush()
    clock.advance(toMilliseconds: 3_000)
    await segmenter.reset()
    let event = await iterator.next()
    try task06Require(event == nil, "timers must not manufacture captions from empty text")
    continuation.finish()
}

private func checkTenMinutesVolatileRemainBounded() async throws {
    var normalizer = TranscriptNormalizer()
    let id = UUID()
    var text = ""
    var spans: [TranscriptSpan] = []
    for second in 0..<600 {
        text += second == 0 ? "word" : " word"
        let wordStart = text.count - 4
        spans.append(TranscriptSpan(characterRange: wordStart..<text.count,
                                    audioRange: task06Range(Int64(second) * 1_000, Int64(second + 1) * 1_000)))
        let event = task06Event(utteranceID: id, revision: UInt64(second), text: text,
                                range: task06Range(0, Int64(second + 1) * 1_000), spans: spans,
                                receivedAt: task06Instant(UInt64(second) * 1_000))
        _ = normalizer.normalize(event)
        let retainedCharacters = normalizer.events.reduce(0) { $0 + $1.text.count }
        try task06Require(retainedCharacters <= 2_000, "volatile transcript characters grew beyond the fixed window")
        if let first = normalizer.events.first, let last = normalizer.events.last {
            let duration = captionSeconds(last.audioRange.end) - captionSeconds(first.audioRange.start)
            try task06Require(duration <= 30, "volatile transcript audio range grew beyond thirty seconds")
        }
    }
    let retainedCharacters = normalizer.events.reduce(0) { $0 + $1.text.count }
    try task06Require(retainedCharacters > 0 && retainedCharacters <= 2_000,
                      "ten-minute volatile input must remain nonempty and within the character bound")
    try task06Require(normalizer.events.first?.audioRange.start == task06Time(570_000),
                      "the ten-minute window must discard audio older than thirty seconds")
}

private func checkFinalCoordinatesClosedProvisional() async throws {
    for finalText in ["hello", "hello."] {
        let clock = Task06Clock()
        let segmenter = CaptionSegmenter(clock: clock)
        let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
        let output = await segmenter.start(input: input)
        var iterator = output.makeAsyncIterator()
        let id = UUID()
        continuation.yield(.transcript(task06Event(utteranceID: id, text: "hello", range: task06Range(0, 400),
                                                   receivedAt: task06Instant(0))))
        await task06Flush()
        clock.advance(toMilliseconds: 450)
        guard case .upsert(let provisional)? = await iterator.next() else {
            throw Task06CheckFailure(message: "provisional fixture did not close at pause")
        }
        clock.advance(toMilliseconds: 500)
        continuation.yield(.transcript(task06Event(utteranceID: id, revision: 1, text: finalText,
                                                   range: task06Range(0, 400), isFinal: true,
                                                   receivedAt: task06Instant(500))))
        guard case .upsert(let final)? = await iterator.next() else {
            throw Task06CheckFailure(message: "final did not coordinate with the closed provisional")
        }
        try task06Require(final.segmentID == provisional.segmentID && final.sourceText == finalText && final.stability == .final,
                          "same-range final must revise the original segment, including punctuation-only additions")
        try task06Require(final.sourceRevision > provisional.sourceRevision, "final coordination must advance sourceRevision")
        await segmenter.reset()
        continuation.finish()
    }
}

private func checkLongFinalIsSplitBelowSourceLimit() async throws {
    let segmenter = CaptionSegmenter(clock: Task06Clock())
    let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
    let output = await segmenter.start(input: input)
    var iterator = output.makeAsyncIterator()
    let text = String(repeating: "x", count: 250)
    continuation.yield(.transcript(task06Event(text: text, range: task06Range(0, 25_000),
                                               spans: task06CharacterSpans(text: text, range: task06Range(0, 25_000)),
                                               isFinal: true, receivedAt: task06Instant(0))))
    var lengths: [Int] = []
    var stabilities: [CaptionStability] = []
    for _ in 0..<3 {
        guard case .upsert(let segment)? = await iterator.next() else {
            throw Task06CheckFailure(message: "250-character final did not split into bounded short segments")
        }
        lengths.append(segment.sourceText.count)
        stabilities.append(segment.stability)
    }
    try task06Require(lengths == [80, 80, 90], "long final should avoid a tiny tail while staying below the source limit")
    try task06Require(lengths.allSatisfy { $0 <= RuntimePolicy.sourceCharacterLimit }, "a segment exceeded the source limit")
    try task06Require(stabilities.allSatisfy { $0 == .final },
                      "every chunk split from a final result must retain final stability")
    await segmenter.reset()
    continuation.finish()
}

private func checkLongFinalAfterClosedProvisionalIsSplitAndConfirmed() async throws {
    let clock = Task06Clock()
    let segmenter = CaptionSegmenter(clock: clock)
    let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
    let output = await segmenter.start(input: input)
    var iterator = output.makeAsyncIterator()
    let id = UUID()
    let text = String(repeating: "x", count: 200)
    let range = task06Range(0, 20_000)
    let spans = task06CharacterSpans(text: text, range: range)

    continuation.yield(.transcript(task06Event(utteranceID: id, text: text, range: range,
                                               spans: spans, receivedAt: task06Instant(0))))
    await task06Flush()
    var provisionalIDs: [UUID] = []
    for _ in 0..<2 {
        guard case .upsert(let provisional)? = await iterator.next(),
              provisional.stability == .provisional else {
            throw Task06CheckFailure(message: "long provisional input did not close two short provisional segments")
        }
        provisionalIDs.append(provisional.segmentID)
    }

    continuation.yield(.transcript(task06Event(utteranceID: id, revision: 1, text: text, range: range,
                                               spans: spans, isFinal: true, receivedAt: task06Instant(100))))
    var finals: [CaptionSegment] = []
    while finals.count < 3 {
        guard let event = await iterator.next() else {
            throw Task06CheckFailure(message: "long final stopped before every chunk was confirmed")
        }
        switch event {
        case .upsert(let segment):
            if segment.stability == .final {
                finals.append(segment)
            }
        case .remove:
            continue
        case .discontinuity:
            throw Task06CheckFailure(message: "long final after a closed provisional requested discontinuity")
        }
    }
    try task06Require(finals.map(\.sourceText.count) == [80, 80, 40],
                      "closed provisional chunks must be replaced by bounded final chunks")
    try task06Require(finals.map(\.sourceText).joined() == text,
                      "splitting a coordinated long final lost or duplicated source text")
    try task06Require(finals.allSatisfy { $0.stability == .final },
                      "coordinated long final left earlier chunks provisional")
    try task06Require(finals[0].segmentID == provisionalIDs[0] && finals[1].segmentID == provisionalIDs[1],
                      "unchanged coordinated chunks must retain their existing segment identities")
    try task06Require(finals[0].sourceRevision > 0 && finals[1].sourceRevision > 0,
                      "coordinated chunks must advance past their provisional revisions")
    await segmenter.reset()
    continuation.finish()
}

private func checkFinalContinuationConfirmsPreviewedSegment() async throws {
    let clock = Task06Clock()
    let segmenter = CaptionSegmenter(clock: clock)
    let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
    let output = await segmenter.start(input: input)
    var iterator = output.makeAsyncIterator()
    let id = UUID()

    continuation.yield(.transcript(task06Event(utteranceID: id, text: "First part",
                                               range: task06Range(0, 1_000), receivedAt: task06Instant(0))))
    await task06Flush()
    clock.advance(toMilliseconds: 450)
    guard case .upsert(let preview)? = await iterator.next(),
          preview.sourceText == "First part", preview.stability == .provisional else {
        throw Task06CheckFailure(message: "pause preview did not emit the first part as provisional")
    }

    clock.advance(toMilliseconds: 500)
    continuation.yield(.transcript(task06Event(utteranceID: id, revision: 1, text: "Second part",
                                               range: task06Range(1_500, 2_500), isFinal: true,
                                               receivedAt: task06Instant(500))))
    guard case .upsert(let firstFinal)? = await iterator.next(),
          firstFinal.sourceText == "First part", firstFinal.stability == .final,
          firstFinal.segmentID == preview.segmentID else {
        throw Task06CheckFailure(message: "final continuation replaced or dropped the previewed first part")
    }
    guard case .upsert(let secondFinal)? = await iterator.next(),
          secondFinal.sourceText == "Second part", secondFinal.stability == .final,
          secondFinal.segmentID != preview.segmentID else {
        throw Task06CheckFailure(message: "final continuation did not emit the later part as a separate final segment")
    }
    await segmenter.reset()
    continuation.finish()
}

private func checkCoarseFinalSpansReuseClosedProvisionalBoundaries() async throws {
    let segmenter = CaptionSegmenter(clock: Task06Clock())
    let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
    let output = await segmenter.start(input: input)
    var iterator = output.makeAsyncIterator()
    let id = UUID()
    let text = String(repeating: "x", count: 160)
    let range = task06Range(0, 16_000)
    let provisionalSpans = [
        TranscriptSpan(characterRange: 0..<80, audioRange: task06Range(0, 8_000)),
        TranscriptSpan(characterRange: 80..<160, audioRange: task06Range(8_000, 16_000))
    ]
    let finalSpans = [
        TranscriptSpan(characterRange: 0..<70, audioRange: task06Range(0, 7_000)),
        TranscriptSpan(characterRange: 70..<160, audioRange: task06Range(7_000, 16_000))
    ]

    continuation.yield(.transcript(task06Event(utteranceID: id, text: text, range: range,
                                               spans: provisionalSpans, receivedAt: task06Instant(0))))
    await task06Flush()
    var provisionalIDs: [UUID] = []
    for _ in 0..<2 {
        guard case .upsert(let provisional)? = await iterator.next(),
              provisional.stability == .provisional else {
            throw Task06CheckFailure(message: "fixture did not emit two provisional chunks")
        }
        provisionalIDs.append(provisional.segmentID)
    }

    continuation.yield(.transcript(task06Event(utteranceID: id, revision: 1, text: text, range: range,
                                               spans: finalSpans, isFinal: true, receivedAt: task06Instant(100))))
    var finals: [CaptionSegment] = []
    for _ in 0..<2 {
        guard case .upsert(let final)? = await iterator.next(), final.stability == .final else {
            throw Task06CheckFailure(message: "coarse final spans discarded or failed to confirm provisional chunks")
        }
        finals.append(final)
    }
    try task06Require(finals.map(\.sourceText).joined() == text,
                      "coarse final spans lost text while confirming provisional chunks")
    try task06Require(finals.map(\.segmentID) == provisionalIDs,
                      "coarse final spans should reuse the known provisional boundaries and identities")
    await segmenter.reset()
    continuation.finish()
}

private func checkFinalContinuationConfirmsClosedProvisionalChunk() async throws {
    let segmenter = CaptionSegmenter(clock: Task06Clock())
    let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
    let output = await segmenter.start(input: input)
    var iterator = output.makeAsyncIterator()
    let id = UUID()
    let firstText = String(repeating: "x", count: 80)
    let fullText = firstText + String(repeating: "y", count: 20)
    let spans = [
        TranscriptSpan(characterRange: 0..<80, audioRange: task06Range(0, 8_000)),
        TranscriptSpan(characterRange: 80..<100, audioRange: task06Range(8_000, 10_000))
    ]

    continuation.yield(.transcript(task06Event(utteranceID: id, text: fullText,
                                               range: task06Range(0, 10_000), spans: spans,
                                               receivedAt: task06Instant(0))))
    await task06Flush()
    guard case .upsert(let provisional)? = await iterator.next(),
          provisional.sourceText == firstText, provisional.stability == .provisional else {
        throw Task06CheckFailure(message: "fixture did not emit the first closed provisional chunk")
    }

    continuation.yield(.transcript(task06Event(utteranceID: id, revision: 1, text: "Tail",
                                               range: task06Range(8_000, 10_000), isFinal: true,
                                               receivedAt: task06Instant(100))))
    guard case .upsert(let firstFinal)? = await iterator.next(),
          firstFinal.sourceText == firstText, firstFinal.stability == .final,
          firstFinal.segmentID == provisional.segmentID else {
        throw Task06CheckFailure(message: "final continuation removed the adjacent closed provisional")
    }
    guard case .upsert(let tailFinal)? = await iterator.next(),
          tailFinal.sourceText == "Tail", tailFinal.stability == .final,
          tailFinal.segmentID != provisional.segmentID else {
        throw Task06CheckFailure(message: "final continuation did not emit its own tail segment")
    }
    await segmenter.reset()
    continuation.finish()
}

private func checkEmptyFinalConfirmsExistingProvisional() async throws {
    let clock = Task06Clock()
    let segmenter = CaptionSegmenter(clock: clock)
    let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
    let output = await segmenter.start(input: input)
    var iterator = output.makeAsyncIterator()
    let id = UUID()

    continuation.yield(.transcript(task06Event(utteranceID: id, text: "First part",
                                               range: task06Range(0, 1_000), receivedAt: task06Instant(0))))
    await task06Flush()
    clock.advance(toMilliseconds: 450)
    guard case .upsert(let provisional)? = await iterator.next(),
          provisional.stability == .provisional else {
        throw Task06CheckFailure(message: "fixture did not emit the provisional before an empty final")
    }

    continuation.yield(.transcript(task06Event(utteranceID: id, revision: 1, text: "",
                                               range: task06Range(0, 1_000), isFinal: true,
                                               receivedAt: task06Instant(500))))
    guard case .upsert(let final)? = await iterator.next(),
          final.sourceText == "First part", final.stability == .final,
          final.segmentID == provisional.segmentID else {
        throw Task06CheckFailure(message: "empty final removed the existing provisional instead of confirming it")
    }
    await segmenter.reset()
    continuation.finish()
}

private func checkUtteranceChangeConfirmsOldProvisional() async throws {
    let clock = Task06Clock()
    let segmenter = CaptionSegmenter(clock: clock)
    let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
    let output = await segmenter.start(input: input)
    var iterator = output.makeAsyncIterator()
    let firstID = UUID()
    let secondID = UUID()

    continuation.yield(.transcript(task06Event(utteranceID: firstID, text: "First part",
                                               range: task06Range(0, 1_000), receivedAt: task06Instant(0))))
    await task06Flush()
    clock.advance(toMilliseconds: 450)
    guard case .upsert(let preview)? = await iterator.next(),
          preview.stability == .provisional else {
        throw Task06CheckFailure(message: "fixture did not emit the old utterance preview")
    }

    continuation.yield(.transcript(task06Event(utteranceID: secondID, text: "Second part",
                                               range: task06Range(2_000, 3_000), receivedAt: task06Instant(500))))
    clock.advance(toMilliseconds: 950)
    await task06Flush()
    guard case .upsert(let firstFinal)? = await iterator.next(),
          firstFinal.sourceText == "First part", firstFinal.stability == .final,
          firstFinal.segmentID == preview.segmentID else {
        throw Task06CheckFailure(message: "utterance change left the old provisional unconfirmed")
    }
    guard case .upsert(let secondDraft)? = await iterator.next(),
          secondDraft.sourceText == "Second part", secondDraft.stability == .provisional,
          secondDraft.segmentID != preview.segmentID else {
        throw Task06CheckFailure(message: "utterance change did not start a separate new draft")
    }
    await segmenter.reset()
    continuation.finish()
}

private func checkLongFinalUsesSafeSpanBoundary() async throws {
    let segmenter = CaptionSegmenter(clock: Task06Clock())
    let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
    let output = await segmenter.start(input: input)
    var iterator = output.makeAsyncIterator()
    let text = String(repeating: "x", count: 160)
    let spans = [
        TranscriptSpan(characterRange: 0..<70, audioRange: task06Range(0, 7_000)),
        TranscriptSpan(characterRange: 70..<160, audioRange: task06Range(7_000, 16_000))
    ]

    continuation.yield(.transcript(task06Event(text: text, range: task06Range(0, 16_000),
                                               spans: spans, isFinal: true, receivedAt: task06Instant(0))))
    var finals: [CaptionSegment] = []
    while finals.count < 2 {
        guard case .upsert(let final)? = await iterator.next(), final.stability == .final else {
            throw Task06CheckFailure(message: "long final with a safe coarse span boundary was not split")
        }
        finals.append(final)
    }
    try task06Require(finals.map(\.sourceText).joined() == text,
                      "safe span-boundary splitting lost or duplicated long final text")
    try task06Require(finals.allSatisfy { $0.sourceText.count <= RuntimePolicy.sourceCharacterLimit },
                      "safe span-boundary splitting exceeded the source limit")
    await segmenter.reset()
    continuation.finish()
}

private func checkCoarseLongFinalTailIsSplitInsteadOfDiscontinued() async throws {
    let segmenter = CaptionSegmenter(clock: Task06Clock())
    let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
    let output = await segmenter.start(input: input)
    var iterator = output.makeAsyncIterator()
    let firstText = String(repeating: "x", count: 80)
    let longText = String(repeating: "x", count: 250)

    continuation.yield(.transcript(task06Event(text: firstText, range: task06Range(0, 8_000),
                                               receivedAt: task06Instant(0))))
    await task06Flush()
    guard case .upsert(let provisional)? = await iterator.next(),
          provisional.stability == .provisional else {
        throw Task06CheckFailure(message: "fixture did not emit the first provisional before an unmappable final")
    }

    continuation.yield(.transcript(task06Event(utteranceID: provisional.utteranceID, revision: 1,
                                               text: longText, range: task06Range(0, 25_000),
                                               spans: [TranscriptSpan(characterRange: 0..<250,
                                                                      audioRange: task06Range(0, 25_000))],
                                               isFinal: true, receivedAt: task06Instant(100))))
    var finals: [CaptionSegment] = []
    for _ in 0..<3 {
        guard case .upsert(let final)? = await iterator.next(),
              final.stability == .final else {
            throw Task06CheckFailure(message: "coarse long final tail requested discontinuity instead of preserving text")
        }
        finals.append(final)
    }
    try task06Require(finals[0].sourceText == firstText && finals[0].segmentID == provisional.segmentID,
                      "the confirmed provisional lost its identity while the tail was split")
    try task06Require(finals.map(\.sourceText).joined() == longText,
                      "splitting the coarse long final tail lost or duplicated text")
    await segmenter.reset()
    continuation.finish()
}

private func checkCoarseLongFinalIsSplitWithoutLoss() async throws {
    let segmenter = CaptionSegmenter(clock: Task06Clock())
    let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
    let output = await segmenter.start(input: input)
    var iterator = output.makeAsyncIterator()
    let text = String(repeating: "x", count: 250)
    let range = task06Range(0, 25_000)

    continuation.yield(.transcript(task06Event(
        text: text,
        range: range,
        spans: [TranscriptSpan(characterRange: 0..<250, audioRange: range)],
        isFinal: true,
        receivedAt: task06Instant(0)
    )))
    var finals: [CaptionSegment] = []
    for _ in 0..<3 {
        guard case .upsert(let final)? = await iterator.next(),
              final.stability == .final else {
            throw Task06CheckFailure(message: "a coarse long final was dropped instead of split")
        }
        finals.append(final)
    }
    try task06Require(finals.map(\.sourceText).joined() == text,
                      "splitting a coarse long final lost or duplicated text")
    try task06Require(finals.allSatisfy { $0.sourceText.count <= RuntimePolicy.sourceCharacterLimit },
                      "a coarse long final chunk exceeded the source limit")
    for pair in zip(finals, finals.dropFirst()) {
        try task06Require(
            captionCompare(pair.0.audioRange.end, pair.1.audioRange.start) != .descending,
            "coarse long final chunks overlapped or reversed source-time order"
        )
    }
    await segmenter.reset()
    continuation.finish()
}

private func checkCoarseLongStreamingKeepsEveryFinalChunk() async throws {
    let clock = Task06Clock()
    let segmenter = CaptionSegmenter(clock: clock)
    let store = CaptionStore()
    let identity = task06Identity()
    await store.begin(identity: identity, display: DisplayPreferences(displayCount: 3, displayStyle: .bilingual))
    let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
    let output = await segmenter.start(input: input)
    var iterator = output.makeAsyncIterator()
    let utteranceID = UUID()
    let text = String(repeating: "y", count: 250)
    let range = task06Range(0, 25_000)
    let spans = [TranscriptSpan(characterRange: 0..<250, audioRange: range)]

    continuation.yield(.transcript(task06Event(
        utteranceID: utteranceID,
        text: text,
        range: range,
        spans: spans,
        receivedAt: task06Instant(0)
    )))
    await task06Flush()
    guard case .upsert(let preview)? = await iterator.next() else {
        throw Task06CheckFailure(message: "coarse long streaming requested discontinuity instead of previewing text")
    }
    try task06Require(!preview.sourceText.isEmpty, "the coarse long streaming preview was empty")
    await store.upsert(preview)

    continuation.yield(.transcript(task06Event(
        utteranceID: utteranceID,
        revision: 1,
        text: text,
        range: range,
        spans: spans,
        isFinal: true,
        receivedAt: task06Instant(100)
    )))
    var finals: [CaptionSegment] = []
    for _ in 0..<3 {
        guard case .upsert(let final)? = await iterator.next(),
              final.stability == .final else {
            throw Task06CheckFailure(message: "coarse long final did not confirm every chunk")
        }
        finals.append(final)
        await store.upsert(final)
    }
    try task06Require(finals.map(\.sourceText).joined() == text,
                      "coarse streaming lost text while confirming the long utterance")
    let snapshot = try await task06Value(store.snapshot(mode: .ai, status: .listening))
    try task06Require(snapshot.segments.map(\.sourceText).joined() == text,
                      "the caption store dropped a coarse long final chunk")
    try task06Require(snapshot.segments.allSatisfy { $0.stability == .final },
                      "the caption store retained an unconfirmed long chunk")
    await segmenter.reset()
    continuation.finish()
}

private func checkStableGrowingPrefixRestartsAge() async throws {
    let clock = Task06Clock()
    let segmenter = CaptionSegmenter(clock: clock)
    let buffer = Task06SpeechBuffer()
    let input = AsyncStream<SpeechEvent>(unfolding: { await buffer.next() })
    let output = await segmenter.start(input: input)
    var iterator = output.makeAsyncIterator()
    let id = UUID()
    for (index, update) in [(0, "abc"), (100, "abcx"), (200, "abcxyz")].enumerated() {
        clock.advance(toMilliseconds: UInt64(update.0))
        await buffer.push(.transcript(task06Event(utteranceID: id, revision: UInt64(index), text: update.1,
                                                  range: task06Range(0, 300), receivedAt: task06Instant(UInt64(update.0)))))
        try await task06WaitForInput(buffer)
    }
    clock.advance(toMilliseconds: 300)
    await task06Flush()
    await segmenter.reset()
    let early = await iterator.next()
    try task06Require(early == nil, "a growing prefix inherited the old candidate age and emitted before its own 300 ms")
    await buffer.close()
}

private func checkStablePrefixPreservesLeadingWhitespace() async throws {
    let clock = Task06Clock()
    let segmenter = CaptionSegmenter(clock: clock)
    let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
    let output = await segmenter.start(input: input)
    var iterator = output.makeAsyncIterator()
    let id = UUID()
    continuation.yield(.transcript(task06Event(utteranceID: id, text: " hello", range: task06Range(0, 400),
                                               receivedAt: task06Instant(0))))
    await task06Flush()
    clock.advance(toMilliseconds: 300)
    continuation.yield(.transcript(task06Event(utteranceID: id, revision: 1, text: " hello world",
                                               range: task06Range(0, 800), receivedAt: task06Instant(300))))
    guard case .upsert(let segment)? = await iterator.next() else {
        throw Task06CheckFailure(message: "leading-whitespace stable prefix did not emit")
    }
    try task06Require(segment.sourceText == " hello", "trimming must not slice the original prefix at the wrong character offset")
    await segmenter.reset()
    continuation.finish()
}

private func checkCoarseCharacterSplitKeepsPreviewWithoutConsuming() async throws {
    let segmenter = CaptionSegmenter(clock: Task06Clock())
    let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
    let output = await segmenter.start(input: input)
    var iterator = output.makeAsyncIterator()
    let text = String(repeating: "x", count: 81)
    continuation.yield(.transcript(task06Event(text: text, range: task06Range(0, 8_100),
                                               spans: [TranscriptSpan(characterRange: 0..<81, audioRange: task06Range(0, 8_100))],
                                               receivedAt: task06Instant(0))))
    guard case .upsert(let preview)? = await iterator.next(),
          preview.stability == .provisional else {
        throw Task06CheckFailure(message: "a character split through a coarse span dropped the preview instead of keeping it revisable")
    }
    try task06Require(preview.sourceText == text,
                      "the coarse-span preview consumed only part of the text")
    await segmenter.reset()
    continuation.finish()
}

private func checkResetDuringBackpressureIsolatesNewGeneration() async throws {
    for _ in 0..<10 {
        let clock = Task06Clock()
        let segmenter = CaptionSegmenter(clock: clock)
        let (oldInput, oldContinuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
        _ = await segmenter.start(input: oldInput)
        for index in 0..<40 {
            oldContinuation.yield(.transcript(task06Event(text: "old", range: task06Range(Int64(index) * 1_000, Int64(index) * 1_000 + 400),
                                                          isFinal: true, receivedAt: task06Instant(UInt64(index)))))
        }
        await task06Flush()
        await segmenter.reset()
        oldContinuation.finish()

        let (newInput, newContinuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
        let newOutput = await segmenter.start(input: newInput)
        var iterator = newOutput.makeAsyncIterator()
        newContinuation.yield(.transcript(task06Event(text: "new", range: task06Range(50_000, 50_400),
                                                      isFinal: true, receivedAt: task06Instant(50_000))))
        guard case .upsert(let segment)? = await iterator.next() else {
            throw Task06CheckFailure(message: "new generation did not emit after backpressured reset")
        }
        try task06Require(segment.sourceText == "new", "an old suspended receiver contaminated the restarted generation")
        await segmenter.reset()
        newContinuation.finish()
    }
}

private func checkNormalizerDiscontinuityClearsClosedSegments() async throws {
    let clock = Task06Clock()
    let segmenter = CaptionSegmenter(clock: clock)
    let (input, continuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
    let output = await segmenter.start(input: input)
    var iterator = output.makeAsyncIterator()
    let id = UUID()
    continuation.yield(.transcript(task06Event(utteranceID: id, text: "hello", range: task06Range(0, 400),
                                               receivedAt: task06Instant(0))))
    await task06Flush()
    clock.advance(toMilliseconds: 450)
    guard case .upsert(let provisional)? = await iterator.next() else {
        throw Task06CheckFailure(message: "provisional fixture did not close before discontinuity")
    }
    continuation.yield(.transcript(task06Event(text: String(repeating: "x", count: 2_001),
                                               range: task06Range(450, 500), spans: [],
                                               receivedAt: task06Instant(500))))
    guard case .discontinuity = await iterator.next() else {
        throw Task06CheckFailure(message: "unmapped window overflow did not request discontinuity")
    }
    clock.advance(toMilliseconds: 600)
    continuation.yield(.transcript(task06Event(utteranceID: id, revision: 1, text: "hello",
                                               range: task06Range(0, 400), isFinal: true,
                                               receivedAt: task06Instant(600))))
    await task06Flush()
    await segmenter.reset()
    let stale = await iterator.next()
    if case .upsert(let segment) = stale {
        try task06Require(segment.segmentID != provisional.segmentID,
                          "a final coordinated a provisional from before the discontinuity")
    }
    continuation.finish()
}

private func checkCheckpointRolloverEmitsEveryFinal() async throws {
    let segmenter = CaptionSegmenter(clock: Task06Clock())
    let pair = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingOldest(32))
    let output = await segmenter.start(input: pair.stream)
    for index in 0..<25 {
        pair.continuation.yield(.transcript(task06Event(text: "Sentence \(index).",
            range: task06Range(Int64(index) * 1_000, Int64(index + 1) * 1_000),
            isFinal: true, receivedAt: task06Instant(UInt64(index) * 1_000))))
    }
    pair.continuation.finish()
    var texts: [String] = []
    for await event in output {
        if case .upsert(let segment) = event { texts.append(segment.sourceText) }
    }
    try task06Require(texts == (0..<25).map { "Sentence \($0)." },
                      "checkpoint rollover lost or duplicated a valid final sentence")
    await segmenter.reset()
}

func runCaptionSegmenterChecks() async throws {
    try await checkCheckpointRolloverEmitsEveryFinal()
    try await checkRevisionReplacesSameSegment()
    try await checkTimedSegmentation()
    try await checkNoNextSpeechCallbackStillEmits()
    try await checkNoTextNeverCreatesTimerCaption()
    try await checkTenMinutesVolatileRemainBounded()
    try await checkFinalCoordinatesClosedProvisional()
    try await checkLongFinalIsSplitBelowSourceLimit()
    try await checkLongFinalAfterClosedProvisionalIsSplitAndConfirmed()
    try await checkFinalContinuationConfirmsPreviewedSegment()
    try await checkCoarseFinalSpansReuseClosedProvisionalBoundaries()
    try await checkFinalContinuationConfirmsClosedProvisionalChunk()
    try await checkEmptyFinalConfirmsExistingProvisional()
    try await checkUtteranceChangeConfirmsOldProvisional()
    try await checkLongFinalUsesSafeSpanBoundary()
    try await checkCoarseLongFinalTailIsSplitInsteadOfDiscontinued()
    try await checkCoarseLongFinalIsSplitWithoutLoss()
    try await checkCoarseLongStreamingKeepsEveryFinalChunk()
    try await checkStableGrowingPrefixRestartsAge()
    try await checkStablePrefixPreservesLeadingWhitespace()
    try await checkCoarseCharacterSplitKeepsPreviewWithoutConsuming()
    try await checkResetDuringBackpressureIsolatesNewGeneration()
    try await checkNormalizerDiscontinuityClearsClosedSegments()
}

#if !TASK06_HOST_CHECK
struct CaptionSegmenterTests {
    @Test func testCheckpointRolloverEmitsEveryFinal() async throws { try await checkCheckpointRolloverEmitsEveryFinal() }
    @Test func testRevisionReplacesSameSegment() async throws { try await checkRevisionReplacesSameSegment() }
    @Test func testTimedSegmentation() async throws { try await checkTimedSegmentation() }
    @Test func testNoNextSpeechCallbackStillEmits() async throws { try await checkNoNextSpeechCallbackStillEmits() }
    @Test func testNoTextNeverCreatesTimerCaption() async throws { try await checkNoTextNeverCreatesTimerCaption() }
    @Test func testTenMinutesVolatileRemainBounded() async throws { try await checkTenMinutesVolatileRemainBounded() }
    @Test func testFinalCoordinatesClosedProvisional() async throws { try await checkFinalCoordinatesClosedProvisional() }
    @Test func testLongFinalIsSplitBelowSourceLimit() async throws { try await checkLongFinalIsSplitBelowSourceLimit() }
    @Test func testLongFinalAfterClosedProvisionalIsSplitAndConfirmed() async throws {
        try await checkLongFinalAfterClosedProvisionalIsSplitAndConfirmed()
    }
    @Test func testFinalContinuationConfirmsPreviewedSegment() async throws {
        try await checkFinalContinuationConfirmsPreviewedSegment()
    }
    @Test func testCoarseFinalSpansReuseClosedProvisionalBoundaries() async throws {
        try await checkCoarseFinalSpansReuseClosedProvisionalBoundaries()
    }
    @Test func testFinalContinuationConfirmsClosedProvisionalChunk() async throws {
        try await checkFinalContinuationConfirmsClosedProvisionalChunk()
    }
    @Test func testEmptyFinalConfirmsExistingProvisional() async throws {
        try await checkEmptyFinalConfirmsExistingProvisional()
    }
    @Test func testUtteranceChangeConfirmsOldProvisional() async throws {
        try await checkUtteranceChangeConfirmsOldProvisional()
    }
    @Test func testLongFinalUsesSafeSpanBoundary() async throws {
        try await checkLongFinalUsesSafeSpanBoundary()
    }
    @Test func testCoarseLongFinalTailIsSplitInsteadOfDiscontinued() async throws {
        try await checkCoarseLongFinalTailIsSplitInsteadOfDiscontinued()
    }
    @Test func testCoarseLongFinalIsSplitWithoutLoss() async throws {
        try await checkCoarseLongFinalIsSplitWithoutLoss()
    }
    @Test func testCoarseLongStreamingKeepsEveryFinalChunk() async throws {
        try await checkCoarseLongStreamingKeepsEveryFinalChunk()
    }
    @Test func testStableGrowingPrefixRestartsAge() async throws { try await checkStableGrowingPrefixRestartsAge() }
    @Test func testStablePrefixPreservesLeadingWhitespace() async throws { try await checkStablePrefixPreservesLeadingWhitespace() }
    @Test func testCoarseCharacterSplitKeepsPreviewWithoutConsuming() async throws {
        try await checkCoarseCharacterSplitKeepsPreviewWithoutConsuming()
    }
    @Test func testResetDuringBackpressureIsolatesNewGeneration() async throws { try await checkResetDuringBackpressureIsolatesNewGeneration() }
    @Test func testNormalizerDiscontinuityClearsClosedSegments() async throws { try await checkNormalizerDiscontinuityClearsClosedSegments() }
}
#endif
