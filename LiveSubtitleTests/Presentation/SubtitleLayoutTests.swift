import CoreGraphics
import CoreMedia
import Foundation
import Synchronization
#if !TASK11_HOST_CHECK
import Testing
@testable import LiveSubtitle
#endif

struct Task11CheckFailure: Error {
    let message: String
}

func task11Require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw Task11CheckFailure(message: message) }
}

private func task11IsMainThread() -> Bool { Thread.isMainThread }

func task11Identity(sessionID: UUID = UUID()) -> SessionIdentity {
    SessionIdentity(sessionID: sessionID, languageEpoch: 1, engineEpoch: 2, cloudConfigRevision: 3)
}

func task11Segment(
    id: UUID = UUID(),
    source: String,
    translation: String?,
    start: Int64 = 0
) -> CaptionSegment {
    let state: CaptionTranslationState
    if let translation {
        state = .translated(text: translation, isFinal: true, provider: .local)
    } else {
        state = .pending
    }
    return CaptionSegment(
        segmentID: id,
        utteranceID: UUID(),
        audioRange: AudioRange(
            start: AudioTimestamp(value: start, timescale: 1_000),
            end: AudioTimestamp(value: start + 1_000, timescale: 1_000)
        ),
        sourceRevision: 0,
        sourceText: source,
        stability: .final,
        translationState: state
    )
}

func task11Snapshot(
    segments: [CaptionSegment],
    displayCount: Int = 3,
    style: DisplayStyle = .bilingual,
    status: SubtitleStatus = .listening,
    identity: SessionIdentity = task11Identity()
) -> SubtitleSnapshot {
    SubtitleSnapshot(
        identity: identity,
        segments: segments,
        displayCount: displayCount,
        displayStyle: style,
        effectiveMode: .local,
        status: status
    )
}

@MainActor
func task11Present(_ renderer: SubtitleRenderer, _ snapshot: SubtitleSnapshot) {
    renderer.activate(sessionID: snapshot.identity.sessionID)
    renderer.present(snapshot)
}

private func checkNewestReadableLinesWin() throws {
    let oldID = UUID()
    let middleID = UUID()
    let newestID = UUID()
    let newestTranslation = "最新译文🧑🏽‍🤝‍🧑🏻"
    let newestSource = "Latest source"
    let snapshot = task11Snapshot(segments: [
        task11Segment(id: oldID, source: "Old source", translation: "旧段不应挤占新段", start: 0),
        task11Segment(
            id: middleID,
            source: "Middle source",
            translation: String(repeating: "中文长句需要按实际宽度换行🧑🏽‍🤝‍🧑🏻", count: 8),
            start: 1_000
        ),
        task11Segment(id: newestID, source: newestSource, translation: newestTranslation, start: 2_000)
    ])

    let layout = SubtitleLayout(snapshot: snapshot, size: CGSize(width: 280, height: 190))
    try task11Require(layout.lines.contains { $0.segmentID == newestID }, "the newest segment was cropped")
    try task11Require(!layout.lines.contains { $0.segmentID == oldID }, "an old segment consumed space needed by newer captions")
    try task11Require(layout.lines.allSatisfy { $0.fontSize >= 10.8 }, "layout shrank text below a readable size")

    let newestTranslationLines = layout.lines.filter { $0.segmentID == newestID && $0.role == .translation }
    let newestSourceLines = layout.lines.filter { $0.segmentID == newestID && $0.role == .source }
    try task11Require(!newestTranslationLines.isEmpty && !newestSourceLines.isEmpty, "bilingual layout lost one language")
    try task11Require(newestTranslationLines.map(\.text).joined() == newestTranslation, "translation text or composed emoji was split")
    try task11Require(newestSourceLines.map(\.text).joined() == newestSource, "source text was changed while wrapping")
    try task11Require(
        newestTranslationLines.allSatisfy { translation in
            newestSourceLines.allSatisfy { source in translation.fontSize > source.fontSize }
        },
        "translation is not visually dominant"
    )

    let translationOnly = SubtitleLayout(
        snapshot: task11Snapshot(segments: snapshot.segments, style: .translationOnly),
        size: CGSize(width: 640, height: 360)
    )
    try task11Require(translationOnly.lines.allSatisfy { $0.role != .source }, "translation-only layout leaked source text")

    let longText = String(repeating: "宽度决定换行🧑🏽‍🤝‍🧑🏻", count: 12)
    let longSnapshot = task11Snapshot(
        segments: [task11Segment(source: "not shown", translation: longText)],
        style: .translationOnly
    )
    let wide = SubtitleLayout(snapshot: longSnapshot, size: CGSize(width: 800, height: 2_000))
    let narrow = SubtitleLayout(snapshot: longSnapshot, size: CGSize(width: 180, height: 2_000))
    try task11Require(narrow.lines.count > wide.lines.count, "line wrapping did not respond to actual width")
    try task11Require(narrow.lines.map(\.text).joined() == longText, "narrow wrapping lost or reordered characters")
}

private func checkLayoutHandlesEmptyNewlinesAndZeroSize() throws {
    let text = "第一行\n第二行🧑🏽‍🤝‍🧑🏻"
    let snapshot = task11Snapshot(
        segments: [task11Segment(source: "", translation: text)],
        style: .translationOnly
    )
    let layout = SubtitleLayout(snapshot: snapshot, size: CGSize(width: 400, height: 300))
    try task11Require(layout.lines.contains { $0.text.contains("第一行") }, "text before a newline disappeared")
    try task11Require(layout.lines.contains { $0.text.contains("第二行") }, "text after a newline disappeared")
    try task11Require(layout.lines.map(\.text).joined().contains("🧑🏽‍🤝‍🧑🏻"), "composed emoji was damaged")
    let baselines = layout.lines.map(\.baseline.y)
    try task11Require(Set(baselines).count == baselines.count, "explicit newline produced overlapping lines")

    let zero = SubtitleLayout(snapshot: snapshot, size: .zero)
    try task11Require(zero.lines.isEmpty, "zero-sized output should not create lines")
    let waiting = SubtitleLayout(
        snapshot: task11Snapshot(segments: [], status: .waitingForAudio),
        size: CGSize(width: 320, height: 180)
    )
    try task11Require(waiting.lines.map(\.text) == ["等待声音"], "empty captions lost their status phrase")
}

private func task11PresentationSegment(
    id: UUID,
    source: String,
    translation: String?,
    stability: CaptionStability,
    isFinal: Bool = true,
    provider: TranslationProvider = .local,
    start: Int64
) -> CaptionSegment {
    let state: CaptionTranslationState
    if let translation {
        state = .translated(text: translation, isFinal: isFinal, provider: provider)
    } else {
        state = .pending
    }
    return CaptionSegment(
        segmentID: id,
        utteranceID: UUID(),
        audioRange: AudioRange(
            start: AudioTimestamp(value: start, timescale: 1_000),
            end: AudioTimestamp(value: start + 1_000, timescale: 1_000)
        ),
        sourceRevision: 0,
        sourceText: source,
        stability: stability,
        translationState: state
    )
}

private func task11PrimaryLines(_ layout: SubtitleLayout, segmentID: UUID) -> [SubtitleLayout.Line] {
    layout.lines.filter { $0.role == .translation && $0.segmentID == segmentID }
}

private func checkPrimaryTranslationStaysFixedAcrossDraftsAndStatus() throws {
    let size = CGSize(width: 320, height: 180)
    let identity = task11Identity()
    let settledID = UUID()
    let draftID = UUID()
    let settled = task11PresentationSegment(
        id: settledID,
        source: "The first sentence is settled.",
        translation: "第一句已经定稿。",
        stability: .final,
        start: 0
    )
    let shortDraft = task11PresentationSegment(
        id: draftID,
        source: "The next sentence is still changing.",
        translation: "下一句仍在变化",
        stability: .provisional,
        isFinal: true,
        start: 1_000
    )
    let longDraft = task11PresentationSegment(
        id: draftID,
        source: "The next sentence is still changing and getting much longer.",
        translation: String(repeating: "下一句草稿继续增长并换行", count: 5),
        stability: .provisional,
        isFinal: true,
        start: 1_000
    )
    let snapshots = [
        SubtitleSnapshot(
            identity: identity,
            segments: [settled, shortDraft],
            displayCount: 3,
            displayStyle: .bilingual,
            effectiveMode: .ai,
            status: .listening
        ),
        SubtitleSnapshot(
            identity: identity,
            segments: [settled, longDraft],
            displayCount: 3,
            displayStyle: .bilingual,
            effectiveMode: .ai,
            status: .processingSlowly
        ),
        SubtitleSnapshot(
            identity: identity,
            segments: [settled],
            displayCount: 3,
            displayStyle: .bilingual,
            effectiveMode: .ai,
            status: .localFallback
        )
    ]
    let layouts = snapshots.map { SubtitleLayout(snapshot: $0, size: size) }
    let baselines = layouts.map { layout in
        task11PrimaryLines(layout, segmentID: settledID).map(\.baseline)
    }
    let firstBaselines = try task11Value(baselines.first)
    try task11Require(!firstBaselines.isEmpty, "the settled translation lost its fixed white slot")
    for (index, current) in baselines.enumerated() {
        try task11Require(current == firstBaselines, "draft/status change \(index) moved or cleared the primary translation")
    }
    for layout in layouts {
        try task11Require(
            layout.lines.allSatisfy { !$0.text.contains("更新中") },
            "draft text still exposes the old updating label"
        )
        let primary = try task11Value(task11PrimaryLines(layout, segmentID: settledID).first)
        if let draft = layout.lines.first(where: { $0.segmentID == draftID }) {
            try task11Require(draft.fontSize < primary.fontSize, "draft text is not visually smaller than the settled translation")
            try task11Require(draft.baseline.y < primary.baseline.y, "draft text is not below the settled translation")
        }
    }
    try task11Require(
        layouts[2].lines.allSatisfy { $0.segmentID != draftID },
        "the removed draft remained in the layout"
    )
}

private func checkUnsettledFirstSentenceNeverOccupiesTheWhiteSlot() throws {
    let draftID = UUID()
    let snapshot = SubtitleSnapshot(
        identity: task11Identity(),
        segments: [task11PresentationSegment(
            id: draftID,
            source: "Only a draft exists.",
            translation: "目前只有草稿",
            stability: .provisional,
            isFinal: true,
            start: 0
        )],
        displayCount: 3,
        displayStyle: .bilingual,
        effectiveMode: .ai,
        status: .listening
    )
    let layout = SubtitleLayout(snapshot: snapshot, size: CGSize(width: 320, height: 180))
    try task11Require(
        layout.lines.filter { $0.role == .translation }.isEmpty,
        "an unsettled first sentence occupied the fixed primary slot"
    )
    try task11Require(
        layout.lines.contains { $0.segmentID == draftID },
        "the unsettled first sentence disappeared instead of using the draft area"
    )
}

private func checkNewFinalReplacesPrimaryInPlaceAndLateOldFinalCannotStealIt() throws {
    let size = CGSize(width: 320, height: 180)
    let identity = task11Identity()
    let oldID = UUID()
    let newID = UUID()
    let oldPending = task11PresentationSegment(
        id: oldID,
        source: "Old pending sentence.",
        translation: nil,
        stability: .final,
        start: 0
    )
    let oldFinal = task11PresentationSegment(
        id: oldID,
        source: "Old pending sentence.",
        translation: "旧句迟到定稿",
        stability: .final,
        start: 0
    )
    let newFinal = task11PresentationSegment(
        id: newID,
        source: "New settled sentence.",
        translation: "新句已经定稿",
        stability: .final,
        start: 1_000
    )
    let beforeLateOld = SubtitleLayout(
        snapshot: SubtitleSnapshot(
            identity: identity,
            segments: [oldPending, newFinal],
            displayCount: 3,
            displayStyle: .bilingual,
            effectiveMode: .ai,
            status: .listening
        ),
        size: size
    )
    let afterLateOld = SubtitleLayout(
        snapshot: SubtitleSnapshot(
            identity: identity,
            segments: [oldFinal, newFinal],
            displayCount: 3,
            displayStyle: .bilingual,
            effectiveMode: .ai,
            status: .listening
        ),
        size: size
    )
    let beforePrimary = task11PrimaryLines(beforeLateOld, segmentID: newID)
    let afterPrimary = task11PrimaryLines(afterLateOld, segmentID: newID)
    try task11Require(!beforePrimary.isEmpty, "the newest settled sentence did not take the primary slot")
    try task11Require(
        afterPrimary.map(\.baseline) == beforePrimary.map(\.baseline),
        "a late final for an older sentence moved the primary translation"
    )
    try task11Require(
        task11PrimaryLines(afterLateOld, segmentID: oldID).isEmpty,
        "a late final for an older sentence stole the primary slot"
    )
}

private func checkAIStreamingDraftNeverReplacesSettledPrimary() throws {
    let size = CGSize(width: 400, height: 240)
    let identity = task11Identity()
    let settledID = UUID()
    let streamingID = UUID()
    let settled = task11PresentationSegment(
        id: settledID,
        source: "The previous sentence is settled.",
        translation: "上一句已经定稿",
        stability: .final,
        start: 0
    )
    func streaming(_ text: String, isFinal: Bool) -> CaptionSegment {
        task11PresentationSegment(
            id: streamingID,
            source: "The current sentence is streaming.",
            translation: text,
            stability: .final,
            isFinal: isFinal,
            provider: .ai,
            start: 1_000
        )
    }
    func layout(_ current: CaptionSegment) -> SubtitleLayout {
        SubtitleLayout(
            snapshot: SubtitleSnapshot(
                identity: identity,
                segments: [settled, current],
                displayCount: 3,
                displayStyle: .bilingual,
                effectiveMode: .ai,
                status: .listening
            ),
            size: size
        )
    }
    let firstPartial = layout(streaming("正在生成", isFinal: false))
    let revisedPartial = layout(streaming("正在生成完整译文", isFinal: false))
    let final = layout(streaming("新句完整译文", isFinal: true))

    let settledBaselines = task11PrimaryLines(firstPartial, segmentID: settledID).map(\.baseline)
    try task11Require(!settledBaselines.isEmpty, "the settled primary disappeared while AI streamed")
    try task11Require(
        task11PrimaryLines(revisedPartial, segmentID: settledID).map(\.baseline) == settledBaselines,
        "AI streaming moved the settled primary"
    )
    try task11Require(
        task11PrimaryLines(firstPartial, segmentID: streamingID).isEmpty &&
            task11PrimaryLines(revisedPartial, segmentID: streamingID).isEmpty,
        "a partial AI translation replaced the settled primary"
    )
    let partialDraft = firstPartial.lines.filter { $0.role == .draft && $0.segmentID == streamingID }
    try task11Require(!partialDraft.isEmpty, "AI streaming text was not shown in the draft area")
    try task11Require(partialDraft.allSatisfy { !$0.text.contains("更新中") }, "AI draft used the removed updating label")

    let finalBaselines = task11PrimaryLines(final, segmentID: streamingID).map(\.baseline)
    try task11Require(finalBaselines == settledBaselines, "the new final sentence did not replace the primary in place")
    try task11Require(
        final.lines.filter { $0.role == .draft && $0.segmentID == streamingID }.isEmpty,
        "the finalized sentence remained duplicated in the draft area"
    )
}

private func checkFinalRevisionKeepsPreviousPrimaryAndLocalBadge() throws {
    let size = CGSize(width: 400, height: 240)
    let identity = task11Identity()
    let segmentID = UUID()
    let range = AudioRange(
        start: AudioTimestamp(value: 0, timescale: 1_000),
        end: AudioTimestamp(value: 1_000, timescale: 1_000)
    )
    func snapshot(_ state: CaptionTranslationState, revision: UInt64) -> SubtitleSnapshot {
        let segment = CaptionSegment(
            segmentID: segmentID,
            utteranceID: UUID(),
            audioRange: range,
            sourceRevision: revision,
            sourceText: "A revised final sentence.",
            stability: .final,
            translationState: state
        )
        return SubtitleSnapshot(
            identity: identity,
            segments: [segment],
            displayCount: 3,
            displayStyle: .bilingual,
            effectiveMode: .ai,
            status: .listening
        )
    }
    let updating = SubtitleLayout(
        snapshot: snapshot(.updating(previousText: "旧译文", previousProvider: .ai), revision: 1),
        size: size
    )
    let revised = SubtitleLayout(
        snapshot: snapshot(.translated(text: "修订译文", isFinal: true, provider: .local), revision: 2),
        size: size
    )
    let oldBaselines = task11PrimaryLines(updating, segmentID: segmentID).map(\.baseline)
    let newBaselines = task11PrimaryLines(revised, segmentID: segmentID).map(\.baseline)
    try task11Require(!oldBaselines.isEmpty, "the previous translation disappeared while the final was updating")
    try task11Require(newBaselines == oldBaselines, "a final revision moved the primary translation")
    try task11Require(
        updating.lines.filter { $0.role == .translation }.map(\.text).joined() == "旧译文",
        "updating a final sentence replaced the old primary too early"
    )
    try task11Require(
        revised.lines.filter { $0.role == .translation }.map(\.text).joined() == "本地 · 修订译文",
        "a final local revision lost its local source marker"
    )
}

private func checkBilingualSourceStaysAbovePrimaryAndTranslationOnlyOmitsIt() throws {
    let size = CGSize(width: 400, height: 240)
    let segment = task11PresentationSegment(
        id: UUID(),
        source: "The source sentence belongs above the main translation.",
        translation: "原文固定在上方，主译文固定在中部。",
        stability: .final,
        start: 0
    )
    func layout(_ style: DisplayStyle) -> SubtitleLayout {
        SubtitleLayout(
            snapshot: SubtitleSnapshot(
                identity: task11Identity(),
                segments: [segment],
                displayCount: 3,
                displayStyle: style,
                effectiveMode: .local,
                status: .listening
            ),
            size: size
        )
    }
    let bilingual = layout(.bilingual)
    let translationOnly = layout(.translationOnly)
    let main = try task11Value(task11PrimaryLines(bilingual, segmentID: segment.segmentID).first)
    let source = try task11Value(bilingual.lines.first { $0.role == .source })
    try task11Require(source.baseline.y > main.baseline.y, "bilingual source was not placed above the primary translation")
    try task11Require(
        task11PrimaryLines(translationOnly, segmentID: segment.segmentID).map(\.baseline) == [main.baseline],
        "switching to translation-only moved the primary translation"
    )
    try task11Require(
        translationOnly.lines.allSatisfy { $0.role != .source && $0.role != .historySource },
        "translation-only mode leaked source text"
    )
}

private func checkDisplayCountPreservesPrimaryAndDraftWithoutScrolling() throws {
    let size = CGSize(width: 400, height: 240)
    let identity = task11Identity()
    var segments: [CaptionSegment] = []
    for index in 0..<5 {
        segments.append(task11PresentationSegment(
            id: UUID(),
            source: "Sentence \(index).",
            translation: "第 \(index) 句定稿",
            stability: .final,
            start: Int64(index) * 1_000
        ))
    }
    let draft = task11PresentationSegment(
        id: UUID(),
        source: "Draft sentence.",
        translation: "下一句草稿",
        stability: .provisional,
        start: 5_000
    )
    func layout(_ count: Int, withDraft: Bool) -> SubtitleLayout {
        SubtitleLayout(
            snapshot: SubtitleSnapshot(
                identity: identity,
                segments: withDraft ? segments + [draft] : segments,
                displayCount: count,
                displayStyle: .translationOnly,
                effectiveMode: .ai,
                status: .listening
            ),
            size: size
        )
    }
    let three = layout(3, withDraft: false)
    let one = layout(1, withDraft: false)
    let oneWithDraft = layout(1, withDraft: true)
    let newestID = try task11Value(segments.last?.segmentID)
    let threePrimary = task11PrimaryLines(three, segmentID: newestID)
    try task11Require(Set(three.lines.compactMap(\.segmentID)).count == 3, "displayCount did not bound visible history")
    try task11Require(
        task11PrimaryLines(one, segmentID: newestID).map(\.baseline) == threePrimary.map(\.baseline),
        "changing displayCount moved the primary translation"
    )
    try task11Require(Set(one.lines.compactMap(\.segmentID)) == [newestID], "displayCount 1 kept older history")
    try task11Require(
        task11PrimaryLines(oneWithDraft, segmentID: newestID).map(\.baseline) == threePrimary.map(\.baseline),
        "showing a draft moved the primary translation"
    )
    try task11Require(
        oneWithDraft.lines.contains { $0.role == .draft && $0.segmentID == draft.segmentID },
        "displayCount 1 dropped the draft instead of prioritizing it with the primary"
    )
}

private func checkLongDraftUsesDraftAreaWithoutOverlappingStatus() throws {
    let size = CGSize(width: 320, height: 180)
    let identity = task11Identity()
    let settled = task11PresentationSegment(
        id: UUID(),
        source: "Settled.",
        translation: "主句定稿",
        stability: .final,
        start: 0
    )
    let draft = task11PresentationSegment(
        id: UUID(),
        source: "A long unsettled sentence.",
        translation: String(repeating: "很长的草稿还会继续修订", count: 8),
        stability: .provisional,
        start: 1_000
    )
    let layout = SubtitleLayout(
        snapshot: SubtitleSnapshot(
            identity: identity,
            segments: [settled, draft],
            displayCount: 3,
            displayStyle: .translationOnly,
            effectiveMode: .ai,
            status: .processingSlowly
        ),
        size: size
    )
    let status = try task11Value(layout.lines.first { $0.role == .status })
    let draftLines = layout.lines.filter { $0.role == .draft }
    try task11Require(!draftLines.isEmpty, "the long draft was dropped instead of entering the draft area")
    try task11Require(
        draftLines.allSatisfy { $0.baseline.y > status.baseline.y },
        "the draft area overlapped the fixed status area"
    )
    try task11Require(
        draftLines.last?.text.hasSuffix("…") == true,
        "an overlong draft was cut without an ellipsis"
    )
}

private func checkPiPTextKeepsReadableProportions() throws {
    let snapshot = task11Snapshot(segments: [task11Segment(source: "日本語", translation: "简体中文")])
    let small = SubtitleLayout(snapshot: snapshot, size: CGSize(width: 320, height: 180))
    let large = SubtitleLayout(snapshot: snapshot, size: CGSize(width: 960, height: 540))
    for (smallLine, largeLine) in zip(small.lines, large.lines) {
        let smallRatio = smallLine.fontSize / small.size.height
        let largeRatio = largeLine.fontSize / large.size.height
        try task11Require(abs(smallRatio - largeRatio) < 0.005,
                          "resizing PiP must preserve the text-to-window scale")
    }
    try task11Require(small.lines.count == 2 && large.lines.count == 2,
                      "both languages must fit in the small PiP")
    let translation = try task11Value(small.lines.first { $0.role == .translation })
    let source = try task11Value(small.lines.first { $0.role == .source })
    try task11Require((14.4..<16).contains(translation.fontSize) && (10.8..<12).contains(source.fontSize),
                      "small PiP text should use compact, readable CJK sizes")
    let smallFrame = try SubtitleFrame(layout: small, presentationTimeStamp: .zero)
    let largeFrame = try SubtitleFrame(
        layout: SubtitleLayout(snapshot: snapshot, size: CGSize(width: 1_600, height: 900)),
        presentationTimeStamp: .zero
    )
    try task11Require(smallFrame.pixelSize == CGSize(width: 960, height: 540),
                      "small PiP frames should rasterize above the requested size")
    try task11Require(largeFrame.pixelSize == CGSize(width: 1_280, height: 720),
                      "frame rasterization must keep the aspect ratio within a bounded pixel budget")
}

func runSubtitleLayoutChecks() throws {
    try checkPiPTextKeepsReadableProportions()
    try checkNewestReadableLinesWin()
    try checkLayoutHandlesEmptyNewlinesAndZeroSize()
    try checkPrimaryTranslationStaysFixedAcrossDraftsAndStatus()
    try checkUnsettledFirstSentenceNeverOccupiesTheWhiteSlot()
    try checkNewFinalReplacesPrimaryInPlaceAndLateOldFinalCannotStealIt()
    try checkAIStreamingDraftNeverReplacesSettledPrimary()
    try checkFinalRevisionKeepsPreviousPrimaryAndLocalBadge()
    try checkBilingualSourceStaysAbovePrimaryAndTranslationOnlyOmitsIt()
    try checkDisplayCountPreservesPrimaryAndDraftWithoutScrolling()
    try checkLongDraftUsesDraftAreaWithoutOverlappingStatus()
}

final class Task11Clock: MonotonicClock, Sendable {
    private struct Waiter: Sendable {
        let deadline: UInt64
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State: Sendable {
        var ticks: UInt64 = 0
        var waiters: [UUID: Waiter] = [:]
    }

    private let state = Mutex(State())

    func now() -> MonotonicInstant {
        MonotonicInstant(uptimeNanoseconds: state.withLock { $0.ticks })
    }

    func advance(toMilliseconds milliseconds: UInt64) {
        let resumed = state.withLock { state in
            state.ticks = milliseconds * 1_000_000
            let ready = state.waiters.filter { $0.value.deadline <= state.ticks }
            for id in ready.keys { state.waiters.removeValue(forKey: id) }
            return Array(ready.values.map(\.continuation))
        }
        for continuation in resumed { continuation.resume() }
    }

    func sleep(until deadline: MonotonicInstant) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let resumeImmediately = state.withLock { state -> Bool in
                    if Task.isCancelled || state.ticks >= deadline.uptimeNanoseconds { return true }
                    state.waiters[id] = Waiter(deadline: deadline.uptimeNanoseconds, continuation: continuation)
                    return false
                }
                if resumeImmediately { continuation.resume() }
            }
        } onCancel: {
            let continuation = state.withLock { state in
                state.waiters.removeValue(forKey: id)?.continuation
            }
            continuation?.resume(throwing: CancellationError())
        }
        try Task.checkCancellation()
    }
}

@MainActor
final class Task11FrameOutput: SubtitleFrameOutput {
    private(set) var frames: [SubtitleFrame] = []
    private(set) var visibleFrame: SubtitleFrame?
    private(set) var flushCount = 0
    var failNextEnqueue = false

    func enqueue(_ frame: SubtitleFrame) throws {
        if failNextEnqueue {
            failNextEnqueue = false
            throw FailureCode.pipFailed
        }
        frames.append(frame)
        visibleFrame = frame
    }

    func flush() async {
        flushCount += 1
        visibleFrame = nil
    }
}

func task11Yield() async {
    for _ in 0..<20 { await Task.yield() }
}

@MainActor
func task11WaitUntil(_ predicate: @MainActor () -> Bool) async {
    while !predicate() { await Task.yield() }
}

@MainActor
private func checkDisplayChangesDoNotRestartPipeline() async throws {
    let clock = Task11Clock()
    let output = Task11FrameOutput()
    let renderer = SubtitleRenderer(output: output, clock: clock, renderSize: CGSize(width: 480, height: 270))
    let old = task11Segment(source: "Old source", translation: "旧译文", start: 0)
    let newest = task11Segment(source: "New source", translation: "新译文", start: 1_000)
    let identity = task11Identity()
    task11Present(renderer,task11Snapshot(segments: [old, newest], identity: identity))
    await task11WaitUntil { output.frames.count == 1 }
    try task11Require(output.frames.count == 1, "the first subtitle frame was not generated")
    let initialFlushes = output.flushCount

    task11Present(renderer,task11Snapshot(segments: [old, newest], displayCount: 1, style: .translationOnly, identity: identity))
    renderer.updateRenderSize(CGSize(width: 320, height: 180))
    clock.advance(toMilliseconds: 100)
    await task11WaitUntil { output.frames.count == 2 }

    try task11Require(output.flushCount == initialFlushes, "a display-only change flushed or restarted the renderer")
    try task11Require(output.frames.count == 2, "a display-only change did not redraw the existing snapshot")
    let visible = try task11Value(output.visibleFrame)
    try task11Require(visible.layout.lines.allSatisfy { $0.role != .source }, "style change required a new source layout")
    try task11Require(visible.layout.lines.allSatisfy { $0.segmentID == newest.segmentID }, "displayCount did not limit visible segments")
    try task11Require(visible.layout.size == CGSize(width: 320, height: 180), "render size change did not reuse the current snapshot")
}

@MainActor
private func checkFrameCoalescingAndPTS() async throws {
    let clock = Task11Clock()
    let output = Task11FrameOutput()
    let renderer = SubtitleRenderer(output: output, clock: clock)
    let first = task11Snapshot(segments: [task11Segment(source: "one", translation: "第一版")])
    task11Present(renderer,first)
    await task11WaitUntil { output.frames.count == 1 }
    let firstPTS = try task11Value(output.frames.first).presentationTimeStamp

    for index in 2...20 {
        task11Present(renderer,task11Snapshot(
            segments: [task11Segment(source: "source \(index)", translation: "版本 \(index)")],
            identity: first.identity
        ))
    }
    clock.advance(toMilliseconds: 99)
    await task11Yield()
    try task11Require(output.frames.count == 1, "frames were emitted above 10 fps")
    clock.advance(toMilliseconds: 100)
    await task11WaitUntil { output.frames.count == 2 }
    try task11Require(output.frames.count == 2, "coalesced snapshots did not produce exactly one frame")
    let latest = try task11Value(output.frames.last)
    try task11Require(latest.layout.lines.filter { $0.role == .translation }.map(\.text).joined() == "版本 20", "an older pending snapshot won")
    try task11Require(CMTimeCompare(latest.presentationTimeStamp, firstPTS) > 0, "video PTS did not increase monotonically")

    for index in 21...40 {
        task11Present(renderer,task11Snapshot(
            segments: [task11Segment(source: "source \(index)", translation: "版本 \(index)")],
            identity: first.identity
        ))
    }
    clock.advance(toMilliseconds: 200)
    await task11WaitUntil { output.frames.count == 3 }
    try task11Require(output.frames.count == 3, "pending frame work grew with every snapshot")
    try task11Require(output.frames.last?.layout.lines.filter { $0.role == .translation }.map(\.text).joined() == "版本 40", "the latest snapshot was not retained")
}

@MainActor
private func checkUnchangedFramesUseBoundedHeartbeat() async throws {
    let clock = Task11Clock()
    let output = Task11FrameOutput()
    let renderer = SubtitleRenderer(output: output, clock: clock)
    task11Present(renderer,task11Snapshot(segments: [task11Segment(source: "source", translation: "译文")]))
    await task11WaitUntil { output.frames.count == 1 }
    clock.advance(toMilliseconds: 999)
    await task11Yield()
    try task11Require(output.frames.count == 1, "unchanged text rendered at the maximum frame rate")
    clock.advance(toMilliseconds: 1_000)
    await task11WaitUntil { output.frames.count == 2 }
    try task11Require(output.frames.count == 2, "unchanged text did not receive its one-second heartbeat")
    clock.advance(toMilliseconds: 2_000)
    await task11WaitUntil { output.frames.count == 3 }
    try task11Require(output.frames.count == 3, "heartbeat was not bounded to one frame per second")
    let pts = output.frames.map(\.presentationTimeStamp)
    try task11Require(CMTimeCompare(pts[0], pts[1]) < 0 && CMTimeCompare(pts[1], pts[2]) < 0,
                      "heartbeat reused an old PTS")
}

@MainActor
private func checkClearRemovesFramesAndCancelsOldWork() async throws {
    let clock = Task11Clock()
    let output = Task11FrameOutput()
    let renderer = SubtitleRenderer(output: output, clock: clock)
    let identity = task11Identity()
    task11Present(renderer,task11Snapshot(segments: [task11Segment(source: "old", translation: "旧文字")], identity: identity))
    await task11WaitUntil { output.frames.count == 1 }
    task11Present(renderer,task11Snapshot(segments: [task11Segment(source: "pending", translation: "待绘旧文字")], identity: identity))
    let flushesBeforeClear = output.flushCount
    renderer.clear()
    await renderer.waitForClear()
    try task11Require(output.visibleFrame == nil && output.flushCount == flushesBeforeClear + 1, "clear did not remove the displayed frame")
    clock.advance(toMilliseconds: 2_000)
    await task11Yield()
    try task11Require(output.frames.count == 1, "clear left a pending frame or heartbeat alive")

    task11Present(renderer,task11Snapshot(segments: [task11Segment(source: "new", translation: "新文字")]))
    await task11WaitUntil { output.visibleFrame != nil }
    try task11Require(output.visibleFrame?.layout.lines.filter { $0.role == .translation }.map(\.text).joined() == "新文字", "new content could not render after clear")
}

@MainActor
private func checkRenderFailureStopsRetries() async throws {
    let clock = Task11Clock()
    let output = Task11FrameOutput()
    let renderer = SubtitleRenderer(output: output, clock: clock)
    var failures: [FailureCode] = []
    renderer.onFailure = { failures.append($0) }
    output.failNextEnqueue = true
    task11Present(renderer,task11Snapshot(segments: [task11Segment(source: "source", translation: "译文")]))
    await task11WaitUntil { failures.count == 1 }
    try task11Require(failures == [.pipFailed], "frame enqueue failure was not surfaced")
    clock.advance(toMilliseconds: 5_000)
    await task11Yield()
    try task11Require(output.frames.isEmpty && failures.count == 1, "a failed frame caused an unbounded retry loop")
}

@MainActor
private func checkRendererReleasesWhenOwnerDrops() async throws {
    let clock = Task11Clock()
    let output = Task11FrameOutput()
    var renderer: SubtitleRenderer? = SubtitleRenderer(output: output, clock: clock)
    weak let weakRenderer = renderer
    let snapshot = task11Snapshot(segments: [task11Segment(source: "source", translation: "译文")])
    renderer?.activate(sessionID: snapshot.identity.sessionID)
    renderer?.present(snapshot)
    renderer = nil
    await task11Yield()
    try task11Require(weakRenderer == nil, "heartbeat task retained the renderer after its owner released it")
}

private func checkTimebaseStartsOnceUntilFlush() throws {
    var state = SubtitleTimebaseState()
    try task11Require(state.nextEnqueueAction() == .start, "the first frame did not establish a timebase")
    try task11Require(state.nextEnqueueAction() == .none, "a subsequent frame reset the timebase")
    try task11Require(state.nextEnqueueAction() == .none, "repeated frames kept resetting the timebase")
    state.didFlush()
    try task11Require(state.nextEnqueueAction() == .start, "flush did not re-establish the timebase")
    try task11Require(state.nextEnqueueAction() == .none, "timebase recovery became a per-frame reset")
}

@MainActor
private func checkDuplicateSnapshotsUseHeartbeat() async throws {
    let clock = Task11Clock()
    let output = Task11FrameOutput()
    let renderer = SubtitleRenderer(output: output, clock: clock)
    let identity = task11Identity()
    let snapshot = task11Snapshot(
        segments: [task11Segment(source: "same source", translation: "相同译文")],
        identity: identity
    )
    renderer.activate(sessionID: identity.sessionID)
    task11Present(renderer,snapshot)
    await task11WaitUntil { output.frames.count == 1 }
    for _ in 0..<20 { task11Present(renderer,snapshot) }
    clock.advance(toMilliseconds: 1_000)
    await task11WaitUntil { output.frames.count == 2 }
    clock.advance(toMilliseconds: 2_000)
    await task11WaitUntil { output.frames.count == 3 }
    try task11Require(output.frames.count == 3, "identical snapshots rendered at 10 fps instead of the heartbeat")
}

@MainActor
private func checkStaleSnapshotsCannotReplaceActiveSession() async throws {
    let clock = Task11Clock()
    let output = Task11FrameOutput()
    let renderer = SubtitleRenderer(output: output, clock: clock)
    let oldIdentity = task11Identity()
    let newIdentity = task11Identity()
    renderer.activate(sessionID: oldIdentity.sessionID)
    task11Present(renderer,task11Snapshot(
        segments: [task11Segment(source: "old", translation: "旧会话")],
        identity: oldIdentity
    ))
    await task11WaitUntil { output.frames.count == 1 }
    renderer.deactivate(sessionID: oldIdentity.sessionID)
    renderer.present(task11Snapshot(
        segments: [task11Segment(source: "late old", translation: "停止后的旧文字")],
        identity: oldIdentity
    ))
    clock.advance(toMilliseconds: 100)
    await task11Yield()
    try task11Require(output.frames.count == 1, "a stopped session restarted subtitle rendering")

    renderer.activate(sessionID: newIdentity.sessionID)
    task11Present(renderer,task11Snapshot(
        segments: [task11Segment(source: "new", translation: "新会话")],
        identity: newIdentity
    ))
    clock.advance(toMilliseconds: 200)
    await task11WaitUntil { output.frames.count == 2 }
    let flushes = output.flushCount
    renderer.present(task11Snapshot(
        segments: [task11Segment(source: "late old", translation: "迟到旧文字")],
        identity: oldIdentity
    ))
    clock.advance(toMilliseconds: 300)
    await task11Yield()
    try task11Require(output.frames.count == 2 && output.flushCount == flushes,
                      "an old session flushed or replaced the new session")
    try task11Require(output.visibleFrame?.layout.lines.filter { $0.role == .translation }.map(\.text).joined() == "新会话",
                      "an old session replaced the visible translation")
}

actor Task11FrameBuilder: SubtitleFrameBuilding {
    private(set) var calls = 0
    private(set) var maximumActive = 0
    private(set) var wasMainThread = false
    private var active = 0
    private var suspendNext = false
    private var continuation: CheckedContinuation<Void, Never>?

    func suspendNextBuild() { suspendNext = true }

    func releaseBuild() {
        continuation?.resume()
        continuation = nil
    }

    func make(
        input: SubtitleLayoutInput,
        size: CGSize,
        presentationTimeStamp: CMTime
    ) async throws -> SubtitleFrame {
        calls += 1
        active += 1
        maximumActive = max(maximumActive, active)
        wasMainThread = task11IsMainThread()
        defer { active -= 1 }
        if suspendNext {
            suspendNext = false
            await withCheckedContinuation { continuation = $0 }
        }
        return try SubtitleFrame(
            layout: SubtitleLayout(input: input, size: size),
            presentationTimeStamp: presentationTimeStamp
        )
    }
}

@MainActor
private func checkFrameBuildingUsesSingleSerializedWorker() async throws {
    let clock = Task11Clock()
    let output = Task11FrameOutput()
    let builder = Task11FrameBuilder()
    let renderer = SubtitleRenderer(output: output, clock: clock, builder: builder)
    let identity = task11Identity()
    renderer.activate(sessionID: identity.sessionID)
    await builder.suspendNextBuild()
    task11Present(renderer,task11Snapshot(
        segments: [task11Segment(source: "first", translation: "第一版")],
        identity: identity
    ))
    for _ in 0..<100 {
        if await builder.calls == 1 { break }
        await Task.yield()
    }
    for index in 2...20 {
        task11Present(renderer,task11Snapshot(
            segments: [task11Segment(source: "source \(index)", translation: "版本 \(index)")],
            identity: identity
        ))
    }
    let callsDuringBurst = await builder.calls
    try task11Require(callsDuringBurst == 1, "snapshot bursts started unbounded frame builders")
    await builder.releaseBuild()
    clock.advance(toMilliseconds: 100)
    await task11WaitUntil { output.visibleFrame?.layout.lines.filter { $0.role == .translation }.map(\.text).joined() == "版本 20" }
    let maximumActive = await builder.maximumActive
    let calls = await builder.calls
    let wasMainThread = await builder.wasMainThread
    try task11Require(maximumActive == 1, "frame builders ran concurrently")
    try task11Require(calls <= 2, "stale frame work was not coalesced")
    try task11Require(!wasMainThread, "frame building remained on the main thread")
}

func runSubtitleRendererChecks() async throws {
    try checkTimebaseStartsOnceUntilFlush()
    try await checkDisplayChangesDoNotRestartPipeline()
    try await checkFrameCoalescingAndPTS()
    try await checkUnchangedFramesUseBoundedHeartbeat()
    try await checkClearRemovesFramesAndCancelsOldWork()
    try await checkRenderFailureStopsRetries()
    try await checkRendererReleasesWhenOwnerDrops()
    try await checkDuplicateSnapshotsUseHeartbeat()
    try await checkStaleSnapshotsCannotReplaceActiveSession()
    try await checkFrameBuildingUsesSingleSerializedWorker()
}

func task11Value<T>(_ value: T?) throws -> T {
    guard let value else { throw Task11CheckFailure(message: "missing required value") }
    return value
}

#if TASK11_HOST_CHECK
@main
private struct Task11HostChecks {
    static func main() async throws {
        try runSubtitleLayoutChecks()
        try await runSubtitleRendererChecks()
        try await runPiPCoordinatorChecks()
        print("TASK-11 host checks passed; no SDK/device behavior tested.")
    }
}
#else
struct SubtitleLayoutTests {
    @Test func testLocalBadgeOnlyWhenFinalTextIsLocal() {
        let base = task11Segment(source: "A", translation: nil)
        func label(_ stability: CaptionStability, _ provider: TranslationProvider) -> String? {
            let segment = CaptionSegment(segmentID: base.segmentID, utteranceID: base.utteranceID,
                audioRange: base.audioRange, sourceRevision: 1, sourceText: "A", stability: stability,
                translationState: .translated(text: "甲", isFinal: true, provider: provider))
            let snapshot = SubtitleSnapshot(identity: task11Identity(), segments: [segment], displayCount: 1,
                displayStyle: .bilingual, effectiveMode: .ai, status: .listening)
            return SubtitleLayoutInput(snapshot: snapshot).segments.first?.translationText
        }
        #expect(label(.provisional, .local) == "甲")
        #expect(label(.final, .local) == "本地 · 甲")
        #expect(label(.final, .ai) == "甲")
    }

    @Test func testPiPTextKeepsReadableProportions() throws { try checkPiPTextKeepsReadableProportions() }
    @Test func testNewestReadableLinesWin() throws { try checkNewestReadableLinesWin() }
    @Test func testLayoutHandlesEmptyNewlinesAndZeroSize() throws { try checkLayoutHandlesEmptyNewlinesAndZeroSize() }
    @Test func testPrimaryTranslationStaysFixedAcrossDraftsAndStatus() throws {
        try checkPrimaryTranslationStaysFixedAcrossDraftsAndStatus()
    }
    @Test func testUnsettledFirstSentenceNeverOccupiesTheWhiteSlot() throws {
        try checkUnsettledFirstSentenceNeverOccupiesTheWhiteSlot()
    }
    @Test func testNewFinalReplacesPrimaryInPlaceAndLateOldFinalCannotStealIt() throws {
        try checkNewFinalReplacesPrimaryInPlaceAndLateOldFinalCannotStealIt()
    }
    @Test func testAIStreamingDraftNeverReplacesSettledPrimary() throws {
        try checkAIStreamingDraftNeverReplacesSettledPrimary()
    }
    @Test func testFinalRevisionKeepsPreviousPrimaryAndLocalBadge() throws {
        try checkFinalRevisionKeepsPreviousPrimaryAndLocalBadge()
    }
    @Test func testBilingualSourceStaysAbovePrimaryAndTranslationOnlyOmitsIt() throws {
        try checkBilingualSourceStaysAbovePrimaryAndTranslationOnlyOmitsIt()
    }
    @Test func testDisplayCountPreservesPrimaryAndDraftWithoutScrolling() throws {
        try checkDisplayCountPreservesPrimaryAndDraftWithoutScrolling()
    }
    @Test func testLongDraftUsesDraftAreaWithoutOverlappingStatus() throws {
        try checkLongDraftUsesDraftAreaWithoutOverlappingStatus()
    }
    @Test @MainActor func testDisplayChangesDoNotRestartPipeline() async throws {
        try await checkDisplayChangesDoNotRestartPipeline()
    }
    @Test @MainActor func testFrameCoalescingAndPTS() async throws { try await checkFrameCoalescingAndPTS() }
    @Test @MainActor func testUnchangedFramesUseBoundedHeartbeat() async throws {
        try await checkUnchangedFramesUseBoundedHeartbeat()
    }
    @Test @MainActor func testClearRemovesFramesAndCancelsOldWork() async throws {
        try await checkClearRemovesFramesAndCancelsOldWork()
    }
    @Test @MainActor func testRenderFailureStopsRetries() async throws { try await checkRenderFailureStopsRetries() }
    @Test @MainActor func testRendererReleasesWhenOwnerDrops() async throws {
        try await checkRendererReleasesWhenOwnerDrops()
    }
    @Test func testTimebaseStartsOnceUntilFlush() throws { try checkTimebaseStartsOnceUntilFlush() }
    @Test @MainActor func testDuplicateSnapshotsUseHeartbeat() async throws {
        try await checkDuplicateSnapshotsUseHeartbeat()
    }
    @Test @MainActor func testStaleSnapshotsCannotReplaceActiveSession() async throws {
        try await checkStaleSnapshotsCannotReplaceActiveSession()
    }
    @Test @MainActor func testFrameBuildingUsesSingleSerializedWorker() async throws {
        try await checkFrameBuildingUsesSingleSerializedWorker()
    }
}
#endif
