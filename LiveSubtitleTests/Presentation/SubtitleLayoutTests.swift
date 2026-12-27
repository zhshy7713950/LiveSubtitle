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
        task11Segment(id: oldID, source: "Old source", translation: "旧段历史译文", start: 0),
        task11Segment(
            id: middleID,
            source: "Middle source",
            translation: String(repeating: "中文长句需要按实际宽度换行🧑🏽‍🤝‍🧑🏻", count: 8),
            start: 1_000
        ),
        task11Segment(id: newestID, source: newestSource, translation: newestTranslation, start: 2_000)
    ])

    let layout = SubtitleLayout(snapshot: snapshot, size: CGSize(width: 280, height: 190))
    let newestTranslationLines = task11PrimaryLines(layout, segmentID: newestID)
    let newestSourceLines = layout.lines.filter { $0.segmentID == newestID && $0.role == .source }
    try task11Require(!newestTranslationLines.isEmpty, "the newest segment was cropped from the bottom slot")
    try task11Require(!newestTranslationLines.isEmpty && !newestSourceLines.isEmpty, "bilingual layout lost one language")
    try task11Require(newestTranslationLines.map(\.text).joined() == newestTranslation, "translation text or composed emoji was split")
    try task11Require(newestSourceLines.map(\.text).joined() == newestSource, "source text was changed while wrapping")
    try task11Require(
        newestTranslationLines.allSatisfy { $0.gray == 1 && $0.opacity == 1 },
        "the bottom translation is not highlighted white"
    )
    let historyLines = layout.lines.filter {
        $0.role == .historyTranslation || $0.role == .historySource
    }
    try task11Require(!historyLines.isEmpty, "older segments were not kept as history")
    try task11Require(
        historyLines.allSatisfy { line in
            newestTranslationLines.allSatisfy { line.fontSize < $0.fontSize && line.gray < $0.gray }
        },
        "history text is not smaller and grayer than the bottom translation"
    )
    try task11Require(
        historyLines.allSatisfy { line in
            newestTranslationLines.allSatisfy { line.baseline.y > $0.baseline.y }
        },
        "history was not stacked above the bottom translation"
    )
    try task11Require(!task11HistoryLines(layout, segmentID: middleID).isEmpty,
                      "the newest history segment was dropped")
    try task11Require(layout.lines.allSatisfy { $0.fontSize >= 9.5 },
                      "layout shrank text below a readable size")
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
    try task11Require(
        translationOnly.lines.allSatisfy { $0.role != .source && $0.role != .historySource },
        "translation-only layout leaked source text"
    )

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

private func task11HistoryLines(
    _ layout: SubtitleLayout,
    segmentID: UUID
) -> [SubtitleLayout.Line] {
    layout.lines.filter {
        $0.segmentID == segmentID &&
            ($0.role == .historyTranslation || $0.role == .historySource)
    }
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

private func checkCurrentStaysBottomAnchoredAcrossTextAndStatus() throws {
    let size = CGSize(width: 320, height: 180)
    let identity = task11Identity()
    let earlierID = UUID()
    let currentID = UUID()
    let earlier = task11PresentationSegment(
        id: earlierID,
        source: "The first sentence is done.",
        translation: "第一句已经是历史",
        stability: .final,
        start: 0
    )
    let shortCurrent = task11PresentationSegment(
        id: currentID,
        source: "The current sentence is still changing.",
        translation: "当前句仍在变化",
        stability: .provisional,
        isFinal: true,
        start: 1_000
    )
    let longCurrent = task11PresentationSegment(
        id: currentID,
        source: "The current sentence is still changing and getting much longer.",
        translation: String(repeating: "当前句继续增长并换行", count: 5),
        stability: .provisional,
        isFinal: true,
        start: 1_000
    )
    func layout(_ segments: [CaptionSegment], _ status: SubtitleStatus) -> SubtitleLayout {
        SubtitleLayout(
            snapshot: SubtitleSnapshot(
                identity: identity,
                segments: segments,
                displayCount: 3,
                displayStyle: .bilingual,
                effectiveMode: .ai,
                status: status
            ),
            size: size
        )
    }
    let short = layout([earlier, shortCurrent], .listening)
    let long = layout([earlier, longCurrent], .processingSlowly)
    let withStatus = layout([earlier, shortCurrent], .localFallback)
    let earlierOnly = layout([earlier], .listening)

    let shortLines = task11PrimaryLines(short, segmentID: currentID)
    let longLines = task11PrimaryLines(long, segmentID: currentID)
    let statusLines = task11PrimaryLines(withStatus, segmentID: currentID)
    try task11Require(!shortLines.isEmpty && !longLines.isEmpty, "the newest segment lost the bottom slot")
    try task11Require(
        shortLines.last?.baseline.y == longLines.last?.baseline.y,
        "growing text moved the bottom line of the current translation"
    )
    try task11Require(
        shortLines.last?.baseline.y == statusLines.last?.baseline.y,
        "a status change moved the bottom translation"
    )
    for currentLayout in [short, long, withStatus] {
        let current = task11PrimaryLines(currentLayout, segmentID: currentID)
        let history = task11HistoryLines(currentLayout, segmentID: earlierID)
        try task11Require(
            currentLayout.lines.allSatisfy { !$0.text.contains("更新中") },
            "the removed updating label is still shown"
        )
        try task11Require(!history.isEmpty, "the earlier sentence was not kept above the current translation")
        try task11Require(
            history.allSatisfy { line in current.allSatisfy { line.baseline.y > $0.baseline.y } },
            "history was not stacked above the current translation"
        )
        try task11Require(
            currentLayout.lines.contains { $0.segmentID == currentID && $0.role == .source },
            "bilingual current source disappeared"
        )
    }
    let statusLine = try task11Value(withStatus.lines.first { $0.role == .status })
    try task11Require(
        statusLines.allSatisfy { $0.baseline.y > statusLine.baseline.y },
        "the status line overlapped the bottom translation"
    )
    try task11Require(
        !task11PrimaryLines(earlierOnly, segmentID: earlierID).isEmpty,
        "the remaining segment did not become the bottom translation"
    )
    try task11Require(
        earlierOnly.lines.allSatisfy { $0.role != .historyTranslation && $0.role != .historySource },
        "a lone segment was duplicated into history"
    )
}

private func checkUnsettledCurrentOccupiesBottomSlot() throws {
    let draftID = UUID()
    let snapshot = SubtitleSnapshot(
        identity: task11Identity(),
        segments: [task11PresentationSegment(
            id: draftID,
            source: "Only a draft exists.",
            translation: "目前只有待确认译文",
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
    let current = task11PrimaryLines(layout, segmentID: draftID)
    try task11Require(!current.isEmpty, "an unsettled first sentence did not occupy the bottom slot")
    try task11Require(current.map(\.text).joined() == "目前只有待确认译文",
                      "the unsettled translation was truncated")
    try task11Require(
        current.allSatisfy { $0.gray == 1 && $0.opacity == 1 },
        "the unsettled translation is not highlighted white"
    )
    try task11Require(
        layout.lines.allSatisfy { $0.role != .historyTranslation && $0.role != .historySource },
        "a lone unsettled sentence was duplicated into history"
    )
    let source = try task11Value(layout.lines.first { $0.role == .source && $0.segmentID == draftID })
    try task11Require(
        source.baseline.y > (current.first?.baseline.y ?? -.infinity),
        "the bilingual source was not placed above the bottom translation"
    )
    try task11Require(source.fontSize < (current.first?.fontSize ?? .infinity), "source text is not smaller")
}

private func checkLateOldFinalUpdatesHistoryWithoutMovingCurrent() throws {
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
    func layout(_ segments: [CaptionSegment], _ style: DisplayStyle) -> SubtitleLayout {
        SubtitleLayout(
            snapshot: SubtitleSnapshot(
                identity: identity,
                segments: segments,
                displayCount: 3,
                displayStyle: style,
                effectiveMode: .ai,
                status: .listening
            ),
            size: size
        )
    }
    let beforeLateOld = layout([oldPending, newFinal], .translationOnly)
    let afterLateOld = layout([oldFinal, newFinal], .translationOnly)
    let beforeCurrent = task11PrimaryLines(beforeLateOld, segmentID: newID)
    let afterCurrent = task11PrimaryLines(afterLateOld, segmentID: newID)
    try task11Require(!beforeCurrent.isEmpty && !afterCurrent.isEmpty, "the newest sentence lost the bottom slot")
    try task11Require(
        afterCurrent.map(\.baseline) == beforeCurrent.map(\.baseline),
        "a late final for an older sentence moved the bottom translation"
    )
    try task11Require(
        task11PrimaryLines(afterLateOld, segmentID: oldID).isEmpty,
        "a late final for an older sentence stole the bottom slot"
    )
    let lateHistory = task11HistoryLines(afterLateOld, segmentID: oldID)
    try task11Require(
        lateHistory.contains { $0.role == .historyTranslation && $0.text == "旧句迟到定稿" },
        "the late old final did not appear in history"
    )
    try task11Require(
        lateHistory.allSatisfy { line in
            afterCurrent.allSatisfy { line.baseline.y > $0.baseline.y && line.fontSize < $0.fontSize }
        },
        "the late old final was not placed as smaller history above the bottom translation"
    )

    let bilingualBefore = layout([oldPending, newFinal], .bilingual)
    let bilingualAfter = layout([oldFinal, newFinal], .bilingual)
    try task11Require(
        task11PrimaryLines(bilingualBefore, segmentID: newID).map(\.baseline) ==
            task11PrimaryLines(bilingualAfter, segmentID: newID).map(\.baseline),
        "a late old final moved the bilingual bottom translation"
    )
    try task11Require(
        task11PrimaryLines(bilingualAfter, segmentID: oldID).isEmpty,
        "a late old final stole the bilingual bottom slot"
    )
    try task11Require(
        task11HistoryLines(bilingualAfter, segmentID: oldID).contains { $0.text == "旧句迟到定稿" },
        "the late old final was missing from bilingual history"
    )
}

private func checkAIStreamingCurrentUpdatesAtBottom() throws {
    let size = CGSize(width: 400, height: 240)
    let identity = task11Identity()
    let earlierID = UUID()
    let streamingID = UUID()
    let earlier = task11PresentationSegment(
        id: earlierID,
        source: "The previous sentence is done.",
        translation: "上一句已经结束",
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
                segments: [earlier, current],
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

    let firstCurrent = task11PrimaryLines(firstPartial, segmentID: streamingID)
    let revisedCurrent = task11PrimaryLines(revisedPartial, segmentID: streamingID)
    let finalCurrent = task11PrimaryLines(final, segmentID: streamingID)
    try task11Require(firstCurrent.map(\.text).joined() == "正在生成",
                      "the streaming translation was not shown at the bottom")
    try task11Require(revisedCurrent.map(\.text).joined() == "正在生成完整译文",
                      "the revised streaming translation was not shown")
    try task11Require(finalCurrent.map(\.text).joined() == "新句完整译文",
                      "the final AI translation did not replace the streaming text")
    try task11Require(
        firstCurrent.map(\.baseline) == revisedCurrent.map(\.baseline) &&
            revisedCurrent.map(\.baseline) == finalCurrent.map(\.baseline),
        "streaming updates moved the bottom translation"
    )
    try task11Require(
        firstPartial.lines.allSatisfy { !$0.text.contains("更新中") },
        "AI streaming used the removed updating label"
    )
    for currentLayout in [firstPartial, revisedPartial, final] {
        let current = task11PrimaryLines(currentLayout, segmentID: streamingID)
        let history = task11HistoryLines(currentLayout, segmentID: earlierID)
        try task11Require(!history.isEmpty, "the earlier sentence disappeared from history while AI streamed")
        try task11Require(
            history.allSatisfy { line in current.allSatisfy { line.baseline.y > $0.baseline.y } },
            "history moved below the streaming translation"
        )
        try task11Require(
            currentLayout.lines.filter {
                $0.segmentID == streamingID && $0.role == .historyTranslation
            }.isEmpty,
            "the streaming sentence was duplicated into history"
        )
    }
}

private func checkUpdatingFinalShowsPreviousThenRevisedTranslation() throws {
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
    let aiFinal = SubtitleLayout(
        snapshot: snapshot(.translated(text: "修订译文", isFinal: true, provider: .ai), revision: 3),
        size: size
    )
    let oldCurrent = task11PrimaryLines(updating, segmentID: segmentID)
    let newCurrent = task11PrimaryLines(revised, segmentID: segmentID)
    try task11Require(oldCurrent.map(\.text).joined() == "旧译文",
                      "the previous translation disappeared while the final was updating")
    try task11Require(newCurrent.map(\.text).joined() == "修订译文",
                      "the final revision did not replace the bottom translation")
    try task11Require(newCurrent.map(\.baseline) == oldCurrent.map(\.baseline),
                      "a final revision moved the bottom translation")
    try task11Require(
        revised.lines.allSatisfy { !$0.text.contains("本地") } &&
            aiFinal.lines.allSatisfy { !$0.text.contains("本地") },
        "a translation provider prefix leaked into the visible subtitle"
    )
    try task11Require(
        revised.lines.allSatisfy { $0.role != .historyTranslation && $0.role != .historySource },
        "a same-segment revision was duplicated into history"
    )
}

private func checkBilingualSourceStaysAbovePrimaryAndTranslationOnlyOmitsIt() throws {
    let size = CGSize(width: 400, height: 240)
    let segment = task11PresentationSegment(
        id: UUID(),
        source: "The source sentence belongs above the main translation.",
        translation: "原文在译文上方，译文固定在底部。",
        stability: .final,
        start: 1_000
    )
    let earlier = task11PresentationSegment(
        id: UUID(),
        source: "Older source sentence.",
        translation: "更早的历史译文",
        stability: .final,
        start: 0
    )
    func layout(_ style: DisplayStyle) -> SubtitleLayout {
        SubtitleLayout(
            snapshot: SubtitleSnapshot(
                identity: task11Identity(),
                segments: [earlier, segment],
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
    let source = try task11Value(bilingual.lines.first {
        $0.role == .source && $0.segmentID == segment.segmentID
    })
    try task11Require(source.baseline.y > main.baseline.y,
                      "bilingual source was not placed above the bottom translation")
    try task11Require(source.fontSize < main.fontSize, "bilingual source was not smaller than the translation")
    try task11Require(
        task11PrimaryLines(translationOnly, segmentID: segment.segmentID).map(\.baseline) == [main.baseline],
        "switching to translation-only moved the bottom translation"
    )
    try task11Require(
        translationOnly.lines.allSatisfy { $0.role != .source && $0.role != .historySource },
        "translation-only mode leaked source text"
    )
    try task11Require(
        bilingual.lines.contains { $0.role == .historySource && $0.segmentID == earlier.segmentID },
        "bilingual history lost its source line"
    )
}

private func checkDisplayCountBoundsVisibleHistory() throws {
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
    let threeWithDraft = layout(3, withDraft: true)
    let oneWithDraft = layout(1, withDraft: true)
    let newestID = try task11Value(segments.last?.segmentID)
    let threeCurrent = task11PrimaryLines(three, segmentID: newestID)
    try task11Require(!threeCurrent.isEmpty, "displayCount 3 lost the newest bottom translation")
    try task11Require(Set(three.lines.compactMap(\.segmentID)).count == 3,
                      "displayCount did not bound visible segments")
    try task11Require(
        task11PrimaryLines(one, segmentID: newestID).map(\.baseline) == threeCurrent.map(\.baseline),
        "changing displayCount moved the bottom translation"
    )
    try task11Require(Set(one.lines.compactMap(\.segmentID)) == [newestID], "displayCount 1 kept older history")
    let draftCurrent = task11PrimaryLines(oneWithDraft, segmentID: draft.segmentID)
    try task11Require(!draftCurrent.isEmpty, "displayCount 1 dropped the newest draft")
    try task11Require(
        Set(oneWithDraft.lines.compactMap(\.segmentID)) == [draft.segmentID],
        "displayCount 1 kept history next to the newest draft"
    )
    try task11Require(
        draftCurrent.map(\.baseline) ==
            task11PrimaryLines(threeWithDraft, segmentID: draft.segmentID).map(\.baseline),
        "showing older history moved the newest draft"
    )
    let threeHistory = threeWithDraft.lines.filter { $0.role == .historyTranslation }
    try task11Require(
        threeHistory.contains { $0.segmentID == segments[4].segmentID } &&
            threeHistory.contains { $0.segmentID == segments[3].segmentID },
        "displayCount 3 did not keep the two newest history segments"
    )
    try task11Require(
        threeWithDraft.lines.allSatisfy {
            $0.segmentID != segments[0].segmentID && $0.segmentID != segments[1].segmentID
        },
        "displayCount 3 kept too-old history"
    )
}

private func checkLongCurrentWrapsFullyWithoutOverlappingStatus() throws {
    let size = CGSize(width: 320, height: 180)
    let identity = task11Identity()
    let settled = task11PresentationSegment(
        id: UUID(),
        source: "Settled.",
        translation: "历史定稿",
        stability: .final,
        start: 0
    )
    let currentText = String(repeating: "很长的当前译文还会继续修订", count: 5)
    let current = task11PresentationSegment(
        id: UUID(),
        source: "A long current sentence.",
        translation: currentText,
        stability: .provisional,
        start: 1_000
    )
    let layout = SubtitleLayout(
        snapshot: SubtitleSnapshot(
            identity: identity,
            segments: [settled, current],
            displayCount: 3,
            displayStyle: .translationOnly,
            effectiveMode: .ai,
            status: .processingSlowly
        ),
        size: size
    )
    let status = try task11Value(layout.lines.first { $0.role == .status })
    let currentLines = task11PrimaryLines(layout, segmentID: current.segmentID)
    try task11Require(currentLines.count >= 3, "the long current translation was limited to two lines")
    try task11Require(currentLines.map(\.text).joined() == currentText,
                      "the long current translation lost text while wrapping")
    try task11Require(currentLines.allSatisfy { !$0.text.hasSuffix("…") },
                      "the current translation was truncated with an ellipsis")
    try task11Require(
        currentLines.allSatisfy { $0.baseline.y > status.baseline.y },
        "the wrapped translation overlapped the status line"
    )
    for pair in zip(currentLines, currentLines.dropFirst()) {
        try task11Require(pair.0.baseline.y > pair.1.baseline.y,
                          "wrapped current lines overlapped or reversed order")
    }
    let history = task11HistoryLines(layout, segmentID: settled.segmentID)
    try task11Require(!history.isEmpty, "history disappeared while the current translation was long")
    try task11Require(
        history.allSatisfy { line in currentLines.allSatisfy { line.baseline.y > $0.baseline.y } },
        "history overlapped the wrapped current translation"
    )
}

private func checkPendingSegmentsFlowFromBottomToHistory() throws {
    let size = CGSize(width: 320, height: 180)
    let identity = task11Identity()
    let focusID = UUID()
    let firstPendingID = UUID()
    let secondPendingID = UUID()
    let focus = task11PresentationSegment(
        id: focusID,
        source: "Earlier sentence.",
        translation: "较早的译文",
        stability: .final,
        start: 0
    )
    let firstPending = task11PresentationSegment(
        id: firstPendingID,
        source: "First pending part.",
        translation: "第一段待确认",
        stability: .provisional,
        isFinal: true,
        start: 1_000
    )
    let secondPending = task11PresentationSegment(
        id: secondPendingID,
        source: "Second pending part.",
        translation: "第二段待确认",
        stability: .provisional,
        isFinal: true,
        start: 2_000
    )
    func layout(_ segments: [CaptionSegment]) -> SubtitleLayout {
        SubtitleLayout(
            snapshot: SubtitleSnapshot(
                identity: identity,
                segments: segments,
                displayCount: 3,
                displayStyle: .translationOnly,
                effectiveMode: .ai,
                status: .listening
            ),
            size: size
        )
    }
    let pendingLayout = layout([focus, firstPending, secondPending])
    let currentLines = task11PrimaryLines(pendingLayout, segmentID: secondPendingID)
    let firstHistory = task11HistoryLines(pendingLayout, segmentID: firstPendingID)
    let focusHistory = task11HistoryLines(pendingLayout, segmentID: focusID)
    try task11Require(!currentLines.isEmpty, "the newest pending translation did not take the bottom slot")
    try task11Require(
        currentLines.allSatisfy { $0.gray == 1 && $0.opacity == 1 },
        "the pending current is not highlighted white"
    )
    try task11Require(!firstHistory.isEmpty, "the earlier pending segment disappeared when a later one arrived")
    try task11Require(!focusHistory.isEmpty, "the confirmed earlier segment disappeared from history")
    try task11Require(
        firstHistory.allSatisfy { line in
            currentLines.allSatisfy { line.fontSize < $0.fontSize && line.gray < $0.gray }
        },
        "pending history is not smaller and grayer than the bottom translation"
    )
    let firstBaseline = try task11Value(firstHistory.first?.baseline.y)
    let focusBaseline = try task11Value(focusHistory.first?.baseline.y)
    let currentBaseline = try task11Value(currentLines.first?.baseline.y)
    try task11Require(
        focusBaseline > firstBaseline && firstBaseline > currentBaseline,
        "history did not keep source-time order above the bottom translation"
    )

    let firstConfirmed = task11PresentationSegment(
        id: firstPendingID,
        source: "First pending part.",
        translation: "第一段待确认",
        stability: .final,
        start: 1_000
    )
    let afterFirstConfirmation = layout([focus, firstConfirmed, secondPending])
    try task11Require(
        task11PrimaryLines(afterFirstConfirmation, segmentID: secondPendingID).map(\.baseline) ==
            currentLines.map(\.baseline),
        "confirming an older segment moved the bottom translation"
    )
    try task11Require(
        task11HistoryLines(afterFirstConfirmation, segmentID: firstPendingID).count == firstHistory.count,
        "confirming an older segment duplicated it or changed its history block"
    )
    try task11Require(
        task11PrimaryLines(afterFirstConfirmation, segmentID: firstPendingID).isEmpty,
        "an older confirmed segment stole the bottom slot"
    )

    let olderPendingID = UUID()
    let newerFocusID = UUID()
    let olderPending = task11PresentationSegment(
        id: olderPendingID,
        source: "Older pending sentence.",
        translation: nil,
        stability: .final,
        start: 0
    )
    let newerFocus = task11PresentationSegment(
        id: newerFocusID,
        source: "Newer settled sentence.",
        translation: "新句已经确认",
        stability: .final,
        start: 1_000
    )
    let olderPendingLayout = SubtitleLayout(
        snapshot: SubtitleSnapshot(
            identity: identity,
            segments: [olderPending, newerFocus],
            displayCount: 3,
            displayStyle: .bilingual,
            effectiveMode: .ai,
            status: .listening
        ),
        size: size
    )
    try task11Require(
        task11HistoryLines(olderPendingLayout, segmentID: olderPendingID).contains {
            $0.text == "Older pending sentence."
        },
        "an older pending source disappeared after a newer sentence became current"
    )
    try task11Require(
        !task11PrimaryLines(olderPendingLayout, segmentID: newerFocusID).isEmpty,
        "the newer settled sentence did not take the bottom slot"
    )
}

private func checkSmallCurrentWrapsWithoutEllipsis() throws {
    let size = CGSize(width: 320, height: 180)
    let identity = task11Identity()
    let earlierID = UUID()
    let currentID = UUID()
    let currentText = String(repeating: "当前译文完整显示", count: 10)
    let earlier = task11PresentationSegment(
        id: earlierID,
        source: "An earlier sentence.",
        translation: "较早的历史译文",
        stability: .final,
        start: 0
    )
    let current = task11PresentationSegment(
        id: currentID,
        source: "A long settled sentence.",
        translation: currentText,
        stability: .final,
        start: 1_000
    )
    let layout = SubtitleLayout(
        snapshot: SubtitleSnapshot(
            identity: identity,
            segments: [earlier, current],
            displayCount: 3,
            displayStyle: .translationOnly,
            effectiveMode: .local,
            status: .processingSlowly
        ),
        size: size
    )
    let currentLines = task11PrimaryLines(layout, segmentID: currentID)
    let status = try task11Value(layout.lines.first { $0.role == .status })

    try task11Require(currentLines.count >= 3, "a small PiP kept the current translation in only two lines")
    try task11Require(
        currentLines.map(\.text).joined() == currentText,
        "a small PiP lost current translation text while wrapping"
    )
    try task11Require(
        currentLines.allSatisfy { !$0.text.hasSuffix("…") },
        "current translation was truncated with an ellipsis instead of wrapping"
    )
    try task11Require(
        currentLines.allSatisfy { $0.fontSize >= 10.8 },
        "wrapping shrank the current translation below a readable size"
    )
    try task11Require(
        currentLines.last?.baseline.y ?? -.infinity > status.baseline.y,
        "wrapped current translation overlapped the status line"
    )
    for pair in zip(currentLines, currentLines.dropFirst()) {
        try task11Require(
            pair.0.baseline.y > pair.1.baseline.y,
            "wrapped current lines overlapped or reversed order"
        )
    }
    let history = task11HistoryLines(layout, segmentID: earlierID)
    try task11Require(!history.isEmpty, "history disappeared when the current translation wrapped")
    try task11Require(
        history.allSatisfy { line in currentLines.allSatisfy { line.baseline.y > $0.baseline.y } },
        "history overlapped the wrapped current translation"
    )
}

private func checkLargeWindowUsesAvailableHistorySpace() throws {
    let size = CGSize(width: 960, height: 540)
    let identity = task11Identity()
    let historyID = UUID()
    let currentID = UUID()
    let historyText = String(repeating: "大窗历史译文应完整换行显示", count: 6)
    let historySource = String(
        repeating: "The history source sentence should also use the available space. ",
        count: 3
    )
    let history = task11PresentationSegment(
        id: historyID,
        source: historySource,
        translation: historyText,
        stability: .final,
        start: 0
    )
    let current = task11PresentationSegment(
        id: currentID,
        source: "Current sentence.",
        translation: "当前译文",
        stability: .final,
        start: 1_000
    )
    let layout = SubtitleLayout(
        snapshot: SubtitleSnapshot(
            identity: identity,
            segments: [history, current],
            displayCount: 3,
            displayStyle: .bilingual,
            effectiveMode: .ai,
            status: .listening
        ),
        size: size
    )
    let translationLines = layout.lines.filter {
        $0.segmentID == historyID && $0.role == .historyTranslation
    }
    let sourceLines = layout.lines.filter {
        $0.segmentID == historyID && $0.role == .historySource
    }
    try task11Require(translationLines.count > 2,
                      "a large PiP still limited history translations to two lines")
    try task11Require(translationLines.map(\.text).joined() == historyText,
                      "a large PiP truncated history translation instead of using its height")
    try task11Require(translationLines.allSatisfy { !$0.text.hasSuffix("…") },
                      "a large PiP left an ellipsis on complete history translation")
    try task11Require(sourceLines.count > 1,
                      "a large PiP still limited history source to one line")
    try task11Require(sourceLines.map(\.text).joined() == historySource,
                      "a large PiP lost history source text while wrapping")
    try task11Require(
        !task11PrimaryLines(layout, segmentID: currentID).isEmpty,
        "using more history space dropped the current translation"
    )
}

private func checkCompactWindowKeepsCurrentAndRecentHistory() throws {
    let size = CGSize(width: 240, height: 135)
    let identity = task11Identity()
    let olderID = UUID()
    let recentID = UUID()
    let currentID = UUID()
    let currentText = String(repeating: "紧凑浮窗应缩小字号保留当前和最近历史", count: 6)
    let older = task11PresentationSegment(
        id: olderID,
        source: "Older.",
        translation: "更早历史",
        stability: .final,
        start: 0
    )
    let recent = task11PresentationSegment(
        id: recentID,
        source: "Recent.",
        translation: "最近历史译文",
        stability: .final,
        start: 1_000
    )
    let current = task11PresentationSegment(
        id: currentID,
        source: "Current.",
        translation: currentText,
        stability: .final,
        start: 2_000
    )
    let layout = SubtitleLayout(
        snapshot: SubtitleSnapshot(
            identity: identity,
            segments: [older, recent, current],
            displayCount: 3,
            displayStyle: .translationOnly,
            effectiveMode: .ai,
            status: .processingSlowly
        ),
        size: size
    )
    let currentLines = task11PrimaryLines(layout, segmentID: currentID)
    let recentHistory = task11HistoryLines(layout, segmentID: recentID)
    let status = try task11Value(layout.lines.first { $0.role == .status })
    try task11Require(currentLines.map(\.text).joined() == currentText,
                      "a compact PiP lost current translation text")
    try task11Require(currentLines.allSatisfy { !$0.text.hasSuffix("…") },
                      "a compact PiP truncated the current translation")
    try task11Require(!recentHistory.isEmpty,
                      "a compact PiP dropped the most recent history")
    try task11Require(
        recentHistory.allSatisfy { historyLine in
            currentLines.allSatisfy { currentLine in historyLine.baseline.y > currentLine.baseline.y }
        },
        "a compact PiP overlapped history with the current translation"
    )
    try task11Require(
        currentLines.allSatisfy { $0.baseline.y > status.baseline.y },
        "a compact PiP overlapped the current translation with status"
    )
    let currentSize = try task11Value(currentLines.first?.fontSize)
    try task11Require(currentSize < 14.4,
                      "a compact PiP did not shrink the current font to keep recent history")
    try task11Require(currentSize >= 8.5,
                      "a compact PiP shrank the current translation below a readable size")
    try task11Require(layout.lines.allSatisfy { $0.fontSize >= 7.0 },
                      "a compact PiP shrank secondary text below a readable size")
}

private func task11TranslatedLines(
    _ layout: SubtitleLayout,
    segmentID: UUID
) -> [SubtitleLayout.Line] {
    layout.lines.filter {
        $0.segmentID == segmentID &&
            ($0.role == .translation || $0.role == .historyTranslation)
    }
}

private func checkTinyWindowClampsOverflowingCurrentTranslation() throws {
    let size = CGSize(width: 240, height: 135)
    let identity = task11Identity()
    let currentID = UUID()
    let longText = String(repeating: "极长译文在最小字号下也必须留在窗口内", count: 30)
    let snapshot = SubtitleSnapshot(
        identity: identity,
        segments: [
            task11PresentationSegment(
                id: UUID(),
                source: "History.",
                translation: "最近历史",
                stability: .final,
                start: 0
            ),
            task11PresentationSegment(
                id: currentID,
                source: "Current.",
                translation: longText,
                stability: .final,
                start: 1_000
            )
        ],
        displayCount: 3,
        displayStyle: .translationOnly,
        effectiveMode: .ai,
        status: .processingSlowly
    )
    let layout = SubtitleLayout(snapshot: snapshot, size: size)
    let currentLines = task11PrimaryLines(layout, segmentID: currentID)
    let status = try task11Value(layout.lines.first { $0.role == .status })
    try task11Require(!currentLines.isEmpty, "an overflowing current translation was dropped")
    try task11Require(
        currentLines.last?.text.hasSuffix("…") == true,
        "an overflowing current translation was not clamped at the last visible line"
    )
    try task11Require(
        currentLines.allSatisfy { $0.baseline.y > status.baseline.y },
        "an overflowing current translation overlapped the status line"
    )
    let contentTop = size.height - max(8, min(28, size.width * 0.035))
    try task11Require(
        currentLines.allSatisfy { $0.baseline.y <= contentTop },
        "an overflowing current translation escaped above the window"
    )
    let visiblePrefix = currentLines.map(\.text).joined().dropLast()
    try task11Require(
        longText.hasPrefix(visiblePrefix),
        "clamping an overflowing translation changed or reordered visible text"
    )
}

private func checkConfirmationMotionScrollsHistoryUpAndRaisesCurrent() throws {
    let size = CGSize(width: 400, height: 240)
    let identity = task11Identity()
    let historyID = UUID()
    let currentID = UUID()
    let nextID = UUID()
    let history = task11PresentationSegment(
        id: historyID,
        source: "Older history.",
        translation: "更早的历史译文",
        stability: .final,
        start: 0
    )
    let current = task11PresentationSegment(
        id: currentID,
        source: "Current sentence.",
        translation: "当前句译文",
        stability: .final,
        start: 1_000
    )
    let next = task11PresentationSegment(
        id: nextID,
        source: "Next sentence.",
        translation: "下一句译文",
        stability: .final,
        start: 2_000
    )
    func input(_ segments: [CaptionSegment]) -> SubtitleLayoutInput {
        SubtitleLayoutInput(snapshot: SubtitleSnapshot(
            identity: identity,
            segments: segments,
            displayCount: 4,
            displayStyle: .translationOnly,
            effectiveMode: .ai,
            status: .listening
        ))
    }
    let fromInput = input([history, current])
    let toInput = input([history, current, next])
    let from = SubtitleLayout(input: fromInput, size: size)
    let to = SubtitleLayout(input: toInput, size: size)
    let samples = [CGFloat(0), 0.25, 0.5, 0.75, 1].map { progress in
        SubtitleLayout(
            input: toInput,
            motion: SubtitleLayoutMotion(from: from, kind: .confirmation, progress: progress),
            size: size
        )
    }

    try task11Require(samples[0].lines.map(\.text) == from.lines.map(\.text),
                      "confirmation motion did not start from the visible layout")
    try task11Require(samples[4].lines.map(\.text) == to.lines.map(\.text),
                      "confirmation motion did not finish at the target layout")

    let fromCurrent = try task11Value(task11TranslatedLines(from, segmentID: currentID).first)
    let toCurrentHistory = try task11Value(
        task11TranslatedLines(to, segmentID: currentID).first { $0.role == .historyTranslation }
    )
    let toNextCurrent = try task11Value(
        task11TranslatedLines(to, segmentID: nextID).first { $0.role == .translation }
    )
    let fromHistory = try task11Value(task11TranslatedLines(from, segmentID: historyID).first)
    let toHistory = try task11Value(
        task11TranslatedLines(to, segmentID: historyID).first { $0.role == .historyTranslation }
    )

    var previousOldCurrentBaseline = fromCurrent.baseline.y
    var previousNewCurrentBaseline = toNextCurrent.baseline.y - size.height * 0.3
    var previousHistoryBaseline = fromHistory.baseline.y
    for sample in samples.dropFirst() {
        let oldCurrent = try task11Value(task11TranslatedLines(sample, segmentID: currentID).first)
        let newCurrent = try task11Value(task11TranslatedLines(sample, segmentID: nextID).first)
        let shiftedHistory = try task11Value(task11TranslatedLines(sample, segmentID: historyID).first)
        try task11Require(oldCurrent.baseline.y >= previousOldCurrentBaseline,
                          "the old current moved downward while scrolling into history")
        try task11Require(newCurrent.baseline.y >= previousNewCurrentBaseline,
                          "the new current moved downward instead of rising from below")
        try task11Require(shiftedHistory.baseline.y >= previousHistoryBaseline,
                          "older history did not continue moving upward")
        previousOldCurrentBaseline = oldCurrent.baseline.y
        previousNewCurrentBaseline = newCurrent.baseline.y
        previousHistoryBaseline = shiftedHistory.baseline.y
    }

    let midpoint = samples[2]
    let movingOldCurrent = try task11Value(task11TranslatedLines(midpoint, segmentID: currentID).first)
    let movingNewCurrent = try task11Value(task11TranslatedLines(midpoint, segmentID: nextID).first)
    let movingHistory = try task11Value(task11TranslatedLines(midpoint, segmentID: historyID).first)
    try task11Require(movingOldCurrent.baseline.y > fromCurrent.baseline.y &&
                        movingOldCurrent.baseline.y < toCurrentHistory.baseline.y,
                      "the old current jumped instead of scrolling into history")
    try task11Require(movingNewCurrent.baseline.y < toNextCurrent.baseline.y &&
                        movingNewCurrent.baseline.y > toNextCurrent.baseline.y - size.height * 0.3,
                      "the new current did not rise from below")
    try task11Require(movingHistory.baseline.y > fromHistory.baseline.y &&
                        movingHistory.baseline.y < toHistory.baseline.y,
                      "older history jumped instead of scrolling up")
    try task11Require(movingOldCurrent.fontSize < fromCurrent.fontSize &&
                        movingOldCurrent.fontSize > toCurrentHistory.fontSize,
                      "the old current did not shrink smoothly into history")
    try task11Require(movingOldCurrent.gray > toCurrentHistory.gray &&
                        movingOldCurrent.gray < fromCurrent.gray,
                      "the old current color did not transition to gray")
    try task11Require(movingNewCurrent.gray > 0 && movingNewCurrent.gray < 1,
                      "the new current did not fade in from gray to white")
    try task11Require(movingNewCurrent.opacity > 0 && movingNewCurrent.opacity < 1,
                      "the new current appeared abruptly instead of rising in")
    try task11Require(
        Set([historyID, currentID, nextID]).allSatisfy { id in
            task11TranslatedLines(midpoint, segmentID: id).count == 1
        },
        "confirmation motion duplicated a moving translation"
    )
}

private func checkRevisionMotionFadesUpWithoutDuplicatingHistory() throws {
    let size = CGSize(width: 360, height: 220)
    let identity = task11Identity()
    let segmentID = UUID()
    func segment(_ translation: String) -> CaptionSegment {
        task11PresentationSegment(
            id: segmentID,
            source: "A revised sentence.",
            translation: translation,
            stability: .final,
            start: 0
        )
    }
    func input(_ translation: String) -> SubtitleLayoutInput {
        SubtitleLayoutInput(snapshot: SubtitleSnapshot(
            identity: identity,
            segments: [segment(translation)],
            displayCount: 3,
            displayStyle: .translationOnly,
            effectiveMode: .local,
            status: .listening
        ))
    }
    let fromInput = input("旧版译文")
    let toInput = input("新版译文")
    let from = SubtitleLayout(input: fromInput, size: size)
    let to = SubtitleLayout(input: toInput, size: size)
    let early = SubtitleLayout(
        input: toInput,
        motion: SubtitleLayoutMotion(from: from, kind: .revision, progress: 0.1),
        size: size
    )
    let midpoint = SubtitleLayout(
        input: toInput,
        motion: SubtitleLayoutMotion(from: from, kind: .revision, progress: 0.5),
        size: size
    )
    let oldLine = try task11Value(early.lines.first { $0.text == "旧版译文" })
    let newLine = try task11Value(midpoint.lines.first { $0.text == "新版译文" })
    let targetLine = try task11Value(to.lines.first { $0.text == "新版译文" })
    let initialLine = try task11Value(from.lines.first { $0.text == "旧版译文" })
    try task11Require(oldLine.opacity > 0 && oldLine.opacity < 1,
                      "the previous revision did not fade out gradually")
    try task11Require(oldLine.baseline.y > initialLine.baseline.y,
                      "the previous revision did not move upward while fading")
    try task11Require(newLine.opacity > 0 && newLine.opacity < 1,
                      "the revised translation appeared abruptly")
    try task11Require(newLine.baseline.y < targetLine.baseline.y,
                      "the revised translation did not rise from below")
    try task11Require(to.lines.allSatisfy { $0.role != .historyTranslation },
                      "a same-segment revision was duplicated into history")
    try task11Require(
        midpoint.lines.filter { $0.segmentID == segmentID && $0.role == .historyTranslation }.isEmpty,
        "mid-revision motion inserted the old version into history"
    )
}

private func checkLateOldTranslationUpdatesHistoryWithoutMovingCurrent() throws {
    let size = CGSize(width: 360, height: 220)
    let identity = task11Identity()
    let oldID = UUID()
    let currentID = UUID()
    let oldDraft = task11PresentationSegment(
        id: oldID,
        source: "Late old sentence.",
        translation: "旧句草稿译文",
        stability: .provisional,
        isFinal: true,
        start: 0
    )
    let oldFinal = task11PresentationSegment(
        id: oldID,
        source: "Late old sentence.",
        translation: "旧句最终译文",
        stability: .final,
        start: 0
    )
    let current = task11PresentationSegment(
        id: currentID,
        source: "Current sentence.",
        translation: "当前句译文",
        stability: .final,
        start: 1_000
    )
    func input(_ old: CaptionSegment) -> SubtitleLayoutInput {
        SubtitleLayoutInput(snapshot: SubtitleSnapshot(
            identity: identity,
            segments: [old, current],
            displayCount: 3,
            displayStyle: .translationOnly,
            effectiveMode: .ai,
            status: .listening
        ))
    }
    let fromInput = input(oldDraft)
    let toInput = input(oldFinal)
    let from = SubtitleLayout(input: fromInput, size: size)
    let to = SubtitleLayout(input: toInput, size: size)
    let midpoint = SubtitleLayout(
        input: toInput,
        motion: SubtitleLayoutMotion(from: from, kind: .historyOnly, progress: 0.5),
        size: size
    )
    let fromCurrent = try task11Value(from.lines.first { $0.role == .translation })
    let targetCurrent = try task11Value(to.lines.first { $0.role == .translation })
    let movingCurrent = try task11Value(midpoint.lines.first { $0.role == .translation })
    try task11Require(movingCurrent.baseline == fromCurrent.baseline &&
                        movingCurrent.baseline == targetCurrent.baseline,
                      "a late old translation moved the bottom current")
    try task11Require(
        midpoint.lines.contains { $0.segmentID == oldID && $0.role == .historyTranslation },
        "the late old translation disappeared from history"
    )
    try task11Require(
        to.lines.contains {
            $0.segmentID == oldID && $0.role == .historyTranslation && $0.text == "旧句最终译文"
        },
        "the late old final text did not replace the history draft"
    )
    try task11Require(
        task11PrimaryLines(to, segmentID: oldID).isEmpty,
        "a late old final stole the bottom slot"
    )
}

private func checkNewHistorySegmentFadesInAboveFixedCurrent() throws {
    let size = CGSize(width: 360, height: 220)
    let identity = task11Identity()
    let oldID = UUID()
    let currentID = UUID()
    let oldPending = task11PresentationSegment(
        id: oldID,
        source: "Late old sentence.",
        translation: nil,
        stability: .final,
        start: 0
    )
    let oldFinal = task11PresentationSegment(
        id: oldID,
        source: "Late old sentence.",
        translation: "旧句最终译文",
        stability: .final,
        start: 0
    )
    let current = task11PresentationSegment(
        id: currentID,
        source: "Current sentence.",
        translation: "当前句译文",
        stability: .final,
        start: 1_000
    )
    func input(_ old: CaptionSegment) -> SubtitleLayoutInput {
        SubtitleLayoutInput(snapshot: SubtitleSnapshot(
            identity: identity,
            segments: [old, current],
            displayCount: 3,
            displayStyle: .translationOnly,
            effectiveMode: .ai,
            status: .listening
        ))
    }
    let fromInput = input(oldPending)
    let toInput = input(oldFinal)
    let from = SubtitleLayout(input: fromInput, size: size)
    let to = SubtitleLayout(input: toInput, size: size)
    let midpoint = SubtitleLayout(
        input: toInput,
        motion: SubtitleLayoutMotion(from: from, kind: .confirmation, progress: 0.5),
        size: size
    )
    let fromCurrent = try task11Value(from.lines.first { $0.role == .translation })
    let targetCurrent = try task11Value(to.lines.first { $0.role == .translation })
    let movingCurrent = try task11Value(midpoint.lines.first { $0.role == .translation })
    try task11Require(movingCurrent.baseline == fromCurrent.baseline &&
                        movingCurrent.baseline == targetCurrent.baseline,
                      "a late old segment appearing in history moved the bottom current")
    let history = try task11Value(
        midpoint.lines.first { $0.segmentID == oldID && $0.role == .historyTranslation }
    )
    try task11Require(history.opacity > 0 && history.opacity < 1,
                      "the late old history block appeared abruptly")
    let targetHistory = try task11Value(
        to.lines.first { $0.segmentID == oldID && $0.role == .historyTranslation }
    )
    try task11Require(history.baseline.y < targetHistory.baseline.y,
                      "the late old history block did not rise into place")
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
    try checkCurrentStaysBottomAnchoredAcrossTextAndStatus()
    try checkUnsettledCurrentOccupiesBottomSlot()
    try checkLateOldFinalUpdatesHistoryWithoutMovingCurrent()
    try checkAIStreamingCurrentUpdatesAtBottom()
    try checkUpdatingFinalShowsPreviousThenRevisedTranslation()
    try checkBilingualSourceStaysAbovePrimaryAndTranslationOnlyOmitsIt()
    try checkDisplayCountBoundsVisibleHistory()
    try checkLongCurrentWrapsFullyWithoutOverlappingStatus()
    try checkPendingSegmentsFlowFromBottomToHistory()
    try checkSmallCurrentWrapsWithoutEllipsis()
    try checkLargeWindowUsesAvailableHistorySpace()
    try checkCompactWindowKeepsCurrentAndRecentHistory()
    try checkTinyWindowClampsOverflowingCurrentTranslation()
    try checkConfirmationMotionScrollsHistoryUpAndRaisesCurrent()
    try checkRevisionMotionFadesUpWithoutDuplicatingHistory()
    try checkLateOldTranslationUpdatesHistoryWithoutMovingCurrent()
    try checkNewHistorySegmentFadesInAboveFixedCurrent()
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
        advance(toNanoseconds: milliseconds * 1_000_000)
    }

    func advance(toNanoseconds nanoseconds: UInt64) {
        let resumed = state.withLock { state in
            state.ticks = nanoseconds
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

final class Task11TimingRecorder: SubtitleFrameTimingRecording, Sendable {
    private let state = Mutex<[SubtitleFrameTiming]>([])

    func record(_ timing: SubtitleFrameTiming) {
        state.withLock { $0.append(timing) }
    }

    func snapshot() -> [SubtitleFrameTiming] {
        state.withLock { $0 }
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
func task11WaitUntilOrTimeout(
    _ predicate: @MainActor () -> Bool,
    iterations: Int = 1_000
) async -> Bool {
    for _ in 0..<iterations {
        if predicate() { return true }
        await Task.yield()
    }
    return predicate()
}

@MainActor
private func task11AdvanceMotionFrame(
    clock: Task11Clock,
    output: Task11FrameOutput,
    step: UInt64,
    expectedFrames: Int
) async throws {
    let fps = UInt64(max(RuntimePolicy.maximumAnimationRenderFPS, 1))
    let interval = (1_000_000_000 + fps - 1) / fps
    let nanoseconds = step * interval
    clock.advance(toNanoseconds: nanoseconds)
    let reached = await task11WaitUntilOrTimeout {
        output.frames.count >= expectedFrames
    }
    try task11Require(
        reached,
        "an animation frame did not arrive at step \(step)"
    )
    await task11Yield()
    try task11Require(
        output.frames.count == expectedFrames,
        "animation step \(step) produced \(output.frames.count) frames instead of \(expectedFrames)"
    )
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
private func checkResizeKeepsCurrentAndRecentHistory() async throws {
    let clock = Task11Clock()
    let output = Task11FrameOutput()
    let renderer = SubtitleRenderer(
        output: output,
        clock: clock,
        renderSize: CGSize(width: 960, height: 540)
    )
    let identity = task11Identity()
    let historyID = UUID()
    let currentID = UUID()
    let currentText = String(repeating: "缩窗后当前译文和历史仍应可见", count: 6)
    let snapshot = SubtitleSnapshot(
        identity: identity,
        segments: [
            task11PresentationSegment(
                id: historyID,
                source: "History.",
                translation: "最近历史译文",
                stability: .final,
                start: 0
            ),
            task11PresentationSegment(
                id: currentID,
                source: "Current.",
                translation: currentText,
                stability: .final,
                start: 1_000
            )
        ],
        displayCount: 3,
        displayStyle: .translationOnly,
        effectiveMode: .ai,
        status: .processingSlowly
    )
    task11Present(renderer, snapshot)
    await task11WaitUntil { output.frames.count == 1 }
    let initialFlushes = output.flushCount

    renderer.updateRenderSize(CGSize(width: 240, height: 135))
    clock.advance(toMilliseconds: 100)
    await task11WaitUntil { output.frames.count == 2 }
    await task11Yield()

    try task11Require(output.frames.count == 2,
                      "a resize produced more than one static relayout frame")
    try task11Require(output.flushCount == initialFlushes,
                      "a resize flushed or restarted the subtitle pipeline")
    let frame = try task11Value(output.visibleFrame)
    try task11Require(frame.frameRate == RuntimePolicy.maximumRenderFPS,
                      "a resize restarted a 30 fps motion instead of relaying out statically")
    try task11Require(frame.layout.size == CGSize(width: 240, height: 135),
                      "the resized frame kept the old dimensions")
    let current = frame.layout.lines.filter {
        $0.segmentID == currentID && $0.role == .translation
    }
    let history = frame.layout.lines.filter {
        $0.segmentID == historyID && $0.role == .historyTranslation
    }
    try task11Require(current.map(\.text).joined() == currentText,
                      "shrinking the PiP lost current translation text")
    try task11Require(!history.isEmpty,
                      "shrinking the PiP dropped the most recent history")
}

@MainActor
private func checkFrameCoalescingAndPTS() async throws {
    let clock = Task11Clock()
    let output = Task11FrameOutput()
    let renderer = SubtitleRenderer(output: output, clock: clock)
    let segmentID = UUID()
    let identity = task11Identity()
    func snapshot(_ version: Int) -> SubtitleSnapshot {
        task11Snapshot(
            segments: [task11Segment(id: segmentID, source: "source", translation: "版本 \(version)")],
            identity: identity
        )
    }
    let first = snapshot(1)
    task11Present(renderer,first)
    await task11WaitUntil { output.frames.count == 1 }
    let firstPTS = try task11Value(output.frames.first).presentationTimeStamp

    for index in 2...20 {
        task11Present(renderer, snapshot(index))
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
        task11Present(renderer, snapshot(index))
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

    func make(
        input: SubtitleLayoutInput,
        motion: SubtitleLayoutMotion?,
        size: CGSize,
        presentationTimeStamp: CMTime
    ) async throws -> SubtitleFrame {
        try await make(
            input: input,
            size: size,
            presentationTimeStamp: presentationTimeStamp
        )
    }
}

actor Task11DelayedFrameBuilder: SubtitleFrameBuilding {
    private let clock: Task11Clock
    private let delayMilliseconds: UInt64

    init(clock: Task11Clock, delayMilliseconds: UInt64) {
        self.clock = clock
        self.delayMilliseconds = delayMilliseconds
    }

    func make(
        input: SubtitleLayoutInput,
        size: CGSize,
        presentationTimeStamp: CMTime
    ) async throws -> SubtitleFrame {
        try await make(
            input: input,
            motion: nil,
            size: size,
            presentationTimeStamp: presentationTimeStamp
        )
    }

    func make(
        input: SubtitleLayoutInput,
        motion: SubtitleLayoutMotion?,
        size: CGSize,
        presentationTimeStamp: CMTime
    ) async throws -> SubtitleFrame {
        let now = clock.now().uptimeNanoseconds
        clock.advance(toNanoseconds: now + delayMilliseconds * 1_000_000)
        return try SubtitleFrame(
            layout: SubtitleLayout(input: input, motion: motion, size: size),
            presentationTimeStamp: presentationTimeStamp,
            frameRate: motion == nil
                ? RuntimePolicy.maximumRenderFPS
                : RuntimePolicy.maximumAnimationRenderFPS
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

@MainActor
private func checkMotionCadenceSurvivesBuildTime() async throws {
    let clock = Task11Clock()
    let output = Task11FrameOutput()
    let builder = Task11DelayedFrameBuilder(clock: clock, delayMilliseconds: 10)
    let size = CGSize(width: 480, height: 270)
    let renderer = SubtitleRenderer(
        output: output,
        clock: clock,
        builder: builder,
        renderSize: size
    )
    let identity = task11Identity()
    let first = task11PresentationSegment(
        id: UUID(),
        source: "First.",
        translation: "第一句",
        stability: .final,
        start: 0
    )
    let second = task11PresentationSegment(
        id: UUID(),
        source: "Second.",
        translation: "第二句",
        stability: .final,
        start: 1_000
    )
    task11Present(renderer, task11Snapshot(segments: [first], identity: identity))
    await task11WaitUntil { output.frames.count == 1 }
    task11Present(renderer, task11Snapshot(segments: [first, second], identity: identity))

    clock.advance(toMilliseconds: 33)
    await task11Yield()
    try task11Require(output.frames.count == 1, "animation exceeded the 30 fps limit")

    clock.advance(toMilliseconds: 34)
    let renderedAt34 = await task11WaitUntilOrTimeout { output.frames.count == 2 }
    try task11Require(
        renderedAt34,
        "frame-build time delayed the next animation frame past the 30 fps cadence"
    )

    clock.advance(toMilliseconds: 67)
    let renderedAt67 = await task11WaitUntilOrTimeout { output.frames.count == 3 }
    try task11Require(
        renderedAt67,
        "slow frame builds accumulated into a lower-than-30-fps animation cadence"
    )
    await task11Yield()
    try task11Require(output.frames.count == 3, "animation produced catch-up frames at one clock step")
}

@MainActor
private func checkFrameTimingRecordsBuildEnqueueAndCadence() async throws {
    let clock = Task11Clock()
    let output = Task11FrameOutput()
    let timing = Task11TimingRecorder()
    let builder = Task11DelayedFrameBuilder(clock: clock, delayMilliseconds: 12)
    let renderer = SubtitleRenderer(
        output: output,
        clock: clock,
        builder: builder,
        timingRecorder: timing
    )
    let identity = task11Identity()
    let first = task11PresentationSegment(
        id: UUID(),
        source: "First.",
        translation: "第一句",
        stability: .final,
        start: 0
    )
    let second = task11PresentationSegment(
        id: UUID(),
        source: "Second.",
        translation: "第二句",
        stability: .final,
        start: 1_000
    )
    task11Present(renderer, task11Snapshot(segments: [first], identity: identity))
    await task11WaitUntil { output.frames.count == 1 }
    task11Present(renderer, task11Snapshot(segments: [first, second], identity: identity))
    try await task11AdvanceMotionFrame(
        clock: clock,
        output: output,
        step: 1,
        expectedFrames: 2
    )
    try await task11AdvanceMotionFrame(
        clock: clock,
        output: output,
        step: 2,
        expectedFrames: 3
    )

    let samples = timing.snapshot()
    let animationSamples = samples.filter { $0.kind == .confirmation }
    try task11Require(samples.count == 3, "frame timing did not record every emitted frame")
    try task11Require(samples[0].kind == nil, "the static priming frame was mislabeled as motion")
    try task11Require(animationSamples.count == 2, "animation frames did not carry their motion kind")
    try task11Require(
        samples.allSatisfy { $0.buildNanoseconds >= 12_000_000 },
        "frame timing did not include rasterization build time"
    )
    try task11Require(
        animationSamples.allSatisfy {
            guard let interval = $0.intervalNanoseconds else { return false }
            return (30_000_000...40_000_000).contains(interval)
        },
        "frame timing did not report the 30 fps animation interval"
    )
    try task11Require(
        animationSamples.allSatisfy { $0.scheduledLagNanoseconds < 5_000_000 },
        "frame timing reported unexpected scheduling lag"
    )
    try task11Require(output.frames[0].frameRate == RuntimePolicy.maximumRenderFPS,
                      "static frame metadata did not retain the 10 fps cap")
    try task11Require(
        output.frames.dropFirst().allSatisfy {
            $0.frameRate == RuntimePolicy.maximumAnimationRenderFPS
        },
        "animation frame metadata did not use the 30 fps cadence"
    )
}

@MainActor
private func checkConfirmationUsesSlowBoundedMotion() async throws {
    let clock = Task11Clock()
    let output = Task11FrameOutput()
    let size = CGSize(width: 480, height: 270)
    let renderer = SubtitleRenderer(output: output, clock: clock, renderSize: size)
    let identity = task11Identity()
    let history = task11PresentationSegment(
        id: UUID(),
        source: "History.",
        translation: "较早历史",
        stability: .final,
        start: 0
    )
    let currentID = UUID()
    let current = task11PresentationSegment(
        id: currentID,
        source: "Current.",
        translation: "当前译文",
        stability: .final,
        start: 1_000
    )
    let nextID = UUID()
    let next = task11PresentationSegment(
        id: nextID,
        source: "Next.",
        translation: "下一句译文",
        stability: .final,
        start: 2_000
    )
    let fromSnapshot = SubtitleSnapshot(
        identity: identity,
        segments: [history, current],
        displayCount: 4,
        displayStyle: .translationOnly,
        effectiveMode: .ai,
        status: .listening
    )
    let toSnapshot = SubtitleSnapshot(
        identity: identity,
        segments: [history, current, next],
        displayCount: 4,
        displayStyle: .translationOnly,
        effectiveMode: .ai,
        status: .listening
    )
    let fromLayout = SubtitleLayout(
        input: SubtitleLayoutInput(snapshot: fromSnapshot),
        size: size
    )
    let targetLayout = SubtitleLayout(
        input: SubtitleLayoutInput(snapshot: toSnapshot),
        size: size
    )
    let fromCurrent = try task11Value(
        task11TranslatedLines(fromLayout, segmentID: currentID).first
    )
    let targetCurrentHistory = try task11Value(
        task11TranslatedLines(targetLayout, segmentID: currentID).first {
            $0.role == .historyTranslation
        }
    )
    let targetNext = try task11Value(
        task11TranslatedLines(targetLayout, segmentID: nextID).first { $0.role == .translation }
    )

    task11Present(renderer, fromSnapshot)
    await task11WaitUntil { output.frames.count == 1 }
    task11Present(renderer, toSnapshot)
    clock.advance(toMilliseconds: 33)
    await task11Yield()
    try task11Require(output.frames.count == 1, "motion frames exceeded the 30 fps limit")

    var expectedFrameCount = 1
    var oldCurrentBaselines: [CGFloat] = [fromCurrent.baseline.y]
    var newCurrentBaselines: [CGFloat] = [targetNext.baseline.y - size.height * 0.16]
    for step in 1...30 {
        expectedFrameCount += 1
        try await task11AdvanceMotionFrame(
            clock: clock,
            output: output,
            step: UInt64(step),
            expectedFrames: expectedFrameCount
        )
        let moving = try task11Value(output.visibleFrame).layout
        let oldCurrent = try task11Value(
            task11TranslatedLines(moving, segmentID: currentID).first
        )
        let newCurrent = try task11Value(
            task11TranslatedLines(moving, segmentID: nextID).first
        )
        oldCurrentBaselines.append(oldCurrent.baseline.y)
        newCurrentBaselines.append(newCurrent.baseline.y)
        if step == 18 {
            try task11Require(oldCurrent.baseline.y > fromCurrent.baseline.y &&
                                oldCurrent.baseline.y < targetCurrentHistory.baseline.y,
                              "the slow confirmation finished too early or jumped")
            try task11Require(newCurrent.baseline.y > targetNext.baseline.y - size.height * 0.16 &&
                                newCurrent.baseline.y < targetNext.baseline.y,
                              "the new current did not rise smoothly from below")
        }
    }
    let travel = abs(targetCurrentHistory.baseline.y - fromCurrent.baseline.y)
    let largestStep = zip(oldCurrentBaselines, oldCurrentBaselines.dropFirst())
        .map { abs($1 - $0) }
        .max() ?? 0
    try task11Require(
        travel > 0 && largestStep <= travel * 0.07,
        "one 34 ms animation frame moved too far and made the scroll visibly jump"
    )
    let largestNewStep = zip(newCurrentBaselines, newCurrentBaselines.dropFirst())
        .map { abs($1 - $0) }
        .max() ?? 0
    try task11Require(
        largestNewStep <= travel * 0.07,
        "the new current jumped instead of rising smoothly"
    )
    try task11Require(output.frames.count <= 33,
                      "one confirmation produced an unbounded number of frames")
    let final = try task11Value(output.visibleFrame).layout
    let finalNext = try task11Value(
        task11TranslatedLines(final, segmentID: nextID).first { $0.role == .translation }
    )
    let finalCurrentHistory = try task11Value(
        task11TranslatedLines(final, segmentID: currentID).first { $0.role == .historyTranslation }
    )
    try task11Require(finalNext.baseline == targetNext.baseline,
                      "the 1000 ms confirmation did not settle the newest translation at the bottom")
    try task11Require(finalCurrentHistory.baseline == targetCurrentHistory.baseline,
                      "the previous current did not settle into history")
    let pts = output.frames.map(\.presentationTimeStamp)
    for pair in zip(pts, pts.dropFirst()) {
        try task11Require(CMTimeCompare(pair.0, pair.1) < 0,
                          "animated frames reused a presentation timestamp")
    }

    clock.advance(toMilliseconds: 2_000)
    await task11Yield()
    try task11Require(output.frames.count == expectedFrameCount,
                      "motion continued after reaching its target")
    clock.advance(toMilliseconds: 2_001)
    await task11WaitUntil { output.frames.count == expectedFrameCount + 1 }
}

@MainActor
private func checkCurrentTextRevisionDoesNotStartMotion() async throws {
    let clock = Task11Clock()
    let output = Task11FrameOutput()
    let renderer = SubtitleRenderer(output: output, clock: clock)
    let identity = task11Identity()
    let earlier = task11PresentationSegment(
        id: UUID(),
        source: "Earlier.",
        translation: "较早的译文",
        stability: .final,
        start: 0
    )
    let currentID = UUID()
    let current = task11PresentationSegment(
        id: currentID,
        source: "Current.",
        translation: "当前译文第一版",
        stability: .provisional,
        isFinal: true,
        start: 1_000
    )
    let revised = task11PresentationSegment(
        id: currentID,
        source: "Current.",
        translation: "当前译文继续修订",
        stability: .provisional,
        isFinal: true,
        start: 1_000
    )
    func snapshot(_ current: CaptionSegment) -> SubtitleSnapshot {
        SubtitleSnapshot(
            identity: identity,
            segments: [earlier, current],
            displayCount: 3,
            displayStyle: .bilingual,
            effectiveMode: .ai,
            status: .listening
        )
    }
    task11Present(renderer, snapshot(current))
    await task11WaitUntil { output.frames.count == 1 }
    let initialCurrent = try task11Value(
        output.visibleFrame?.layout.lines.first {
            $0.role == .translation && $0.segmentID == currentID
        }
    )
    task11Present(renderer, snapshot(revised))
    clock.advance(toMilliseconds: 100)
    await task11WaitUntil { output.frames.count == 2 }
    let revisedCurrent = try task11Value(
        output.visibleFrame?.layout.lines.first {
            $0.role == .translation && $0.segmentID == currentID
        }
    )
    try task11Require(revisedCurrent.baseline == initialCurrent.baseline &&
                        revisedCurrent.fontSize == initialCurrent.fontSize,
                      "a text revision moved the bottom translation")
    try task11Require(output.frames[1].frameRate == RuntimePolicy.maximumRenderFPS,
                      "a text revision started an animation cadence")
    clock.advance(toMilliseconds: 900)
    await task11Yield()
    try task11Require(output.frames.count == 2,
                      "a text revision started a multi-frame scroll animation")
    try task11Require(
        output.visibleFrame?.layout.lines.contains { $0.text == "当前译文继续修订" } == true,
        "the revised current translation was not rendered"
    )
}

@MainActor
private func checkFinalReplacementDoesNotDuplicateOrAnimate() async throws {
    let clock = Task11Clock()
    let output = Task11FrameOutput()
    let size = CGSize(width: 480, height: 270)
    let renderer = SubtitleRenderer(output: output, clock: clock, renderSize: size)
    let identity = task11Identity()
    let earlier = task11PresentationSegment(
        id: UUID(),
        source: "Earlier.",
        translation: "较早历史",
        stability: .final,
        start: 0
    )
    let currentID = UUID()
    let draft = task11PresentationSegment(
        id: currentID,
        source: "Current.",
        translation: "本地草稿",
        stability: .provisional,
        isFinal: true,
        provider: .local,
        start: 1_000
    )
    let final = task11PresentationSegment(
        id: currentID,
        source: "Current.",
        translation: "AI 定稿",
        stability: .final,
        isFinal: true,
        provider: .ai,
        start: 1_000
    )
    func snapshot(_ current: CaptionSegment) -> SubtitleSnapshot {
        SubtitleSnapshot(
            identity: identity,
            segments: [earlier, current],
            displayCount: 3,
            displayStyle: .translationOnly,
            effectiveMode: .ai,
            status: .listening
        )
    }
    task11Present(renderer, snapshot(draft))
    await task11WaitUntil { output.frames.count == 1 }
    task11Present(renderer, snapshot(final))
    clock.advance(toMilliseconds: 33)
    await task11Yield()
    try task11Require(output.frames.count == 1,
                      "a same-segment AI final started a scrolling animation")
    clock.advance(toMilliseconds: 100)
    await task11WaitUntil { output.frames.count == 2 }
    let frame = try task11Value(output.visibleFrame)
    try task11Require(frame.frameRate == RuntimePolicy.maximumRenderFPS,
                      "a same-segment AI final rendered at animation cadence")
    let current = frame.layout.lines.filter {
        $0.segmentID == currentID && $0.role == .translation
    }
    let duplicateHistory = frame.layout.lines.filter {
        $0.segmentID == currentID && $0.role == .historyTranslation
    }
    try task11Require(current.map(\.text).joined() == "AI 定稿",
                      "the AI final did not replace the local draft in place")
    try task11Require(duplicateHistory.isEmpty,
                      "the replaced draft was duplicated into history")
}

@MainActor
private func checkMidMotionConfirmationRetargetsToNewestCurrent() async throws {
    let clock = Task11Clock()
    let output = Task11FrameOutput()
    let size = CGSize(width: 480, height: 270)
    let renderer = SubtitleRenderer(output: output, clock: clock, renderSize: size)
    let identity = task11Identity()
    let first = task11PresentationSegment(
        id: UUID(),
        source: "First.",
        translation: "第一句",
        stability: .final,
        start: 0
    )
    let secondID = UUID()
    let second = task11PresentationSegment(
        id: secondID,
        source: "Second.",
        translation: "第二句",
        stability: .final,
        start: 1_000
    )
    let thirdID = UUID()
    let third = task11PresentationSegment(
        id: thirdID,
        source: "Third.",
        translation: "第三句",
        stability: .final,
        start: 2_000
    )
    func snapshot(_ segments: [CaptionSegment]) -> SubtitleSnapshot {
        SubtitleSnapshot(
            identity: identity,
            segments: segments,
            displayCount: 4,
            displayStyle: .translationOnly,
            effectiveMode: .local,
            status: .listening
        )
    }
    let target = SubtitleLayout(
        input: SubtitleLayoutInput(snapshot: snapshot([first, second, third])),
        size: size
    )
    let targetThird = try task11Value(
        target.lines.first { $0.segmentID == thirdID && $0.role == .translation }
    )

    task11Present(renderer, snapshot([first]))
    await task11WaitUntil { output.frames.count == 1 }
    task11Present(renderer, snapshot([first, second]))
    var expectedFrames = 1
    var previousBaselines: [UUID: CGFloat] = [:]
    for step in 1...10 {
        expectedFrames += 1
        try await task11AdvanceMotionFrame(
            clock: clock,
            output: output,
            step: UInt64(step),
            expectedFrames: expectedFrames
        )
        let layout = try task11Value(output.visibleFrame).layout
        for id in [first.segmentID, secondID] {
            let y = try task11Value(layout.lines.first { $0.segmentID == id }?.baseline.y)
            if let previous = previousBaselines[id] {
                try task11Require(y >= previous,
                                  "a segment moved downward during the first confirmation")
            }
            previousBaselines[id] = y
        }
    }
    let beforeRetarget = try task11Value(output.visibleFrame).layout
    let beforeFirst = try task11Value(
        beforeRetarget.lines.first { $0.segmentID == first.segmentID }?.baseline.y
    )
    let beforeSecond = try task11Value(
        beforeRetarget.lines.first { $0.segmentID == secondID }?.baseline.y
    )

    task11Present(renderer, snapshot([first, second, third]))
    expectedFrames += 1
    try await task11AdvanceMotionFrame(
        clock: clock,
        output: output,
        step: 11,
        expectedFrames: expectedFrames
    )
    let continued = try task11Value(output.visibleFrame).layout
    let continuedFirst = try task11Value(
        continued.lines.first { $0.segmentID == first.segmentID }?.baseline.y
    )
    let continuedSecond = try task11Value(
        continued.lines.first { $0.segmentID == secondID }?.baseline.y
    )
    try task11Require(
        abs(continuedFirst - beforeFirst) < 1.5 && abs(continuedSecond - beforeSecond) < 1.5,
        "the retargeted confirmation jumped instead of continuing from the visible frame"
    )
    var lastBaselines: [UUID: CGFloat] = [
        first.segmentID: continuedFirst,
        secondID: continuedSecond
    ]
    for step in 12...40 {
        expectedFrames += 1
        try await task11AdvanceMotionFrame(
            clock: clock,
            output: output,
            step: UInt64(step),
            expectedFrames: expectedFrames
        )
        let layout = try task11Value(output.visibleFrame).layout
        for id in [first.segmentID, secondID, thirdID] {
            guard let line = layout.lines.first(where: { $0.segmentID == id }) else { continue }
            if let previous = lastBaselines[id] {
                try task11Require(line.baseline.y >= previous,
                                  "a segment moved downward during the retargeted confirmation")
            }
            lastBaselines[id] = line.baseline.y
        }
        if step == 20 {
            let secondLine = try task11Value(layout.lines.first { $0.segmentID == secondID })
            let thirdLine = try task11Value(
                layout.lines.first { $0.segmentID == thirdID && $0.role == .translation }
            )
            try task11Require(secondLine.role == .translation,
                              "the in-flight sentence vanished before it could finish scrolling")
            try task11Require(thirdLine.baseline.y < targetThird.baseline.y,
                              "the newest sentence did not rise in after the retarget")
        }
    }
    try task11Require(output.frames.count <= 43,
                      "a retargeted confirmation produced an unbounded number of frames")
    let final = try task11Value(output.visibleFrame).layout
    let finalThird = try task11Value(
        final.lines.first { $0.segmentID == thirdID && $0.role == .translation }
    )
    let finalSecond = try task11Value(final.lines.first { $0.segmentID == secondID })
    let finalFirst = try task11Value(final.lines.first { $0.segmentID == first.segmentID })
    try task11Require(finalThird.baseline == targetThird.baseline,
                      "the retargeted confirmation did not settle the newest sentence at the bottom")
    try task11Require(finalSecond.role == .historyTranslation && finalFirst.role == .historyTranslation,
                      "the retargeted history did not settle into history")
    try task11Require(
        finalFirst.baseline.y > finalSecond.baseline.y && finalSecond.baseline.y > finalThird.baseline.y,
        "the retargeted history was not ordered by source time"
    )
}

@MainActor
private func checkBurstConfirmationsSettleWithNewestAtBottom() async throws {
    let clock = Task11Clock()
    let output = Task11FrameOutput()
    let size = CGSize(width: 480, height: 270)
    let renderer = SubtitleRenderer(output: output, clock: clock, renderSize: size)
    let identity = task11Identity()
    let first = task11PresentationSegment(
        id: UUID(),
        source: "First.",
        translation: "第一句",
        stability: .final,
        start: 0
    )
    let secondID = UUID()
    let second = task11PresentationSegment(
        id: secondID,
        source: "Second.",
        translation: "第二句",
        stability: .final,
        start: 1_000
    )
    let thirdID = UUID()
    let third = task11PresentationSegment(
        id: thirdID,
        source: "Third.",
        translation: "第三句",
        stability: .final,
        start: 2_000
    )
    func snapshot(_ segments: [CaptionSegment]) -> SubtitleSnapshot {
        SubtitleSnapshot(
            identity: identity,
            segments: segments,
            displayCount: 4,
            displayStyle: .translationOnly,
            effectiveMode: .local,
            status: .listening
        )
    }
    let target = SubtitleLayout(
        input: SubtitleLayoutInput(snapshot: snapshot([first, second, third])),
        size: size
    )
    let targetThird = try task11Value(
        target.lines.first { $0.segmentID == thirdID && $0.role == .translation }
    )
    task11Present(renderer, snapshot([first]))
    await task11WaitUntil { output.frames.count == 1 }
    task11Present(renderer, snapshot([first, second, third]))

    var expectedFrames = 1
    for step in 1...30 {
        expectedFrames += 1
        try await task11AdvanceMotionFrame(
            clock: clock,
            output: output,
            step: UInt64(step),
            expectedFrames: expectedFrames
        )
        if step == 18 {
            let layout = try task11Value(output.visibleFrame).layout
            let thirdLine = try task11Value(
                layout.lines.first { $0.segmentID == thirdID && $0.role == .translation }
            )
            try task11Require(thirdLine.baseline.y < targetThird.baseline.y,
                              "a burst of final segments placed the newest sentence immediately instead of scrolling in")
            let secondLine = try task11Value(
                layout.lines.first { $0.segmentID == secondID && $0.role == .historyTranslation }
            )
            try task11Require(secondLine.opacity > 0 && secondLine.opacity < 1,
                              "a burst history block appeared abruptly")
        }
    }
    try task11Require(output.frames.count <= 33,
                      "a burst of confirmations produced an unbounded number of frames")
    let final = try task11Value(output.visibleFrame).layout
    let finalThird = try task11Value(
        final.lines.first { $0.segmentID == thirdID && $0.role == .translation }
    )
    let finalSecond = try task11Value(final.lines.first { $0.segmentID == secondID })
    let finalFirst = try task11Value(final.lines.first { $0.segmentID == first.segmentID })
    try task11Require(finalThird.baseline == targetThird.baseline,
                      "the newest burst confirmation did not settle at the bottom")
    try task11Require(finalSecond.role == .historyTranslation && finalFirst.role == .historyTranslation,
                      "burst history segments did not stay in history")
    try task11Require(
        finalFirst.baseline.y > finalSecond.baseline.y && finalSecond.baseline.y > finalThird.baseline.y,
        "burst history was not ordered by source time"
    )
}

@MainActor
private func checkClearCancelsActiveMotion() async throws {
    let clock = Task11Clock()
    let output = Task11FrameOutput()
    let renderer = SubtitleRenderer(output: output, clock: clock)
    let identity = task11Identity()
    let first = task11PresentationSegment(
        id: UUID(),
        source: "First.",
        translation: "第一句",
        stability: .final,
        start: 0
    )
    let second = task11PresentationSegment(
        id: UUID(),
        source: "Second.",
        translation: "第二句",
        stability: .final,
        start: 1_000
    )
    task11Present(renderer, task11Snapshot(segments: [first], identity: identity))
    await task11WaitUntil { output.frames.count == 1 }
    task11Present(renderer, task11Snapshot(segments: [first, second], identity: identity))
    var expectedFrames = 1
    for step in 1...3 {
        expectedFrames += 1
        try await task11AdvanceMotionFrame(
            clock: clock,
            output: output,
            step: UInt64(step),
            expectedFrames: expectedFrames
        )
    }
    let framesBeforeClear = output.frames.count
    renderer.clear()
    await renderer.waitForClear()
    clock.advance(toMilliseconds: 5_000)
    await task11Yield()
    try task11Require(output.frames.count == framesBeforeClear && output.visibleFrame == nil,
                      "clear left an active motion frame or heartbeat alive")
}

func runSubtitleRendererChecks() async throws {
    try checkTimebaseStartsOnceUntilFlush()
    try await checkDisplayChangesDoNotRestartPipeline()
    try await checkResizeKeepsCurrentAndRecentHistory()
    try await checkFrameCoalescingAndPTS()
    try await checkFrameTimingRecordsBuildEnqueueAndCadence()
    try await checkUnchangedFramesUseBoundedHeartbeat()
    try await checkClearRemovesFramesAndCancelsOldWork()
    try await checkRenderFailureStopsRetries()
    try await checkRendererReleasesWhenOwnerDrops()
    try await checkDuplicateSnapshotsUseHeartbeat()
    try await checkStaleSnapshotsCannotReplaceActiveSession()
    try await checkFrameBuildingUsesSingleSerializedWorker()
    try await checkMotionCadenceSurvivesBuildTime()
    try await checkConfirmationUsesSlowBoundedMotion()
    try await checkCurrentTextRevisionDoesNotStartMotion()
    try await checkFinalReplacementDoesNotDuplicateOrAnimate()
    try await checkMidMotionConfirmationRetargetsToNewestCurrent()
    try await checkBurstConfirmationsSettleWithNewestAtBottom()
    try await checkClearCancelsActiveMotion()
}

func task11Value<T>(_ value: T?, file: StaticString = #fileID, line: UInt = #line) throws -> T {
    guard let value else {
        throw Task11CheckFailure(message: "missing required value at \(file):\(line)")
    }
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
    @Test func testProviderDoesNotAddVisiblePrefix() {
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
        #expect(label(.final, .local) == "甲")
        #expect(label(.final, .ai) == "甲")
    }

    @Test func testPiPTextKeepsReadableProportions() throws { try checkPiPTextKeepsReadableProportions() }
    @Test func testNewestReadableLinesWin() throws { try checkNewestReadableLinesWin() }
    @Test func testLayoutHandlesEmptyNewlinesAndZeroSize() throws { try checkLayoutHandlesEmptyNewlinesAndZeroSize() }
    @Test func testCurrentStaysBottomAnchoredAcrossTextAndStatus() throws {
        try checkCurrentStaysBottomAnchoredAcrossTextAndStatus()
    }
    @Test func testUnsettledCurrentOccupiesBottomSlot() throws {
        try checkUnsettledCurrentOccupiesBottomSlot()
    }
    @Test func testLateOldFinalUpdatesHistoryWithoutMovingCurrent() throws {
        try checkLateOldFinalUpdatesHistoryWithoutMovingCurrent()
    }
    @Test func testAIStreamingCurrentUpdatesAtBottom() throws {
        try checkAIStreamingCurrentUpdatesAtBottom()
    }
    @Test func testUpdatingFinalShowsPreviousThenRevisedTranslation() throws {
        try checkUpdatingFinalShowsPreviousThenRevisedTranslation()
    }
    @Test func testBilingualSourceStaysAbovePrimaryAndTranslationOnlyOmitsIt() throws {
        try checkBilingualSourceStaysAbovePrimaryAndTranslationOnlyOmitsIt()
    }
    @Test func testDisplayCountBoundsVisibleHistory() throws {
        try checkDisplayCountBoundsVisibleHistory()
    }
    @Test func testLongCurrentWrapsFullyWithoutOverlappingStatus() throws {
        try checkLongCurrentWrapsFullyWithoutOverlappingStatus()
    }
    @Test func testPendingSegmentsFlowFromBottomToHistory() throws {
        try checkPendingSegmentsFlowFromBottomToHistory()
    }
    @Test func testSmallCurrentWrapsWithoutEllipsis() throws {
        try checkSmallCurrentWrapsWithoutEllipsis()
    }
    @Test func testLargeWindowUsesAvailableHistorySpace() throws {
        try checkLargeWindowUsesAvailableHistorySpace()
    }
    @Test func testCompactWindowKeepsCurrentAndRecentHistory() throws {
        try checkCompactWindowKeepsCurrentAndRecentHistory()
    }
    @Test func testTinyWindowClampsOverflowingCurrentTranslation() throws {
        try checkTinyWindowClampsOverflowingCurrentTranslation()
    }
    @Test func testConfirmationMotionScrollsHistoryUpAndRaisesCurrent() throws {
        try checkConfirmationMotionScrollsHistoryUpAndRaisesCurrent()
    }
    @Test func testRevisionMotionFadesUpWithoutDuplicatingHistory() throws {
        try checkRevisionMotionFadesUpWithoutDuplicatingHistory()
    }
    @Test func testLateOldTranslationUpdatesHistoryWithoutMovingCurrent() throws {
        try checkLateOldTranslationUpdatesHistoryWithoutMovingCurrent()
    }
    @Test func testNewHistorySegmentFadesInAboveFixedCurrent() throws {
        try checkNewHistorySegmentFadesInAboveFixedCurrent()
    }
    @Test @MainActor func testDisplayChangesDoNotRestartPipeline() async throws {
        try await checkDisplayChangesDoNotRestartPipeline()
    }
    @Test @MainActor func testResizeKeepsCurrentAndRecentHistory() async throws {
        try await checkResizeKeepsCurrentAndRecentHistory()
    }
    @Test @MainActor func testFrameCoalescingAndPTS() async throws { try await checkFrameCoalescingAndPTS() }
    @Test @MainActor func testFrameTimingRecordsBuildEnqueueAndCadence() async throws {
        try await checkFrameTimingRecordsBuildEnqueueAndCadence()
    }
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
    @Test @MainActor func testMotionCadenceSurvivesBuildTime() async throws {
        try await checkMotionCadenceSurvivesBuildTime()
    }
    @Test @MainActor func testConfirmationUsesSlowBoundedMotion() async throws {
        try await checkConfirmationUsesSlowBoundedMotion()
    }
    @Test @MainActor func testCurrentTextRevisionDoesNotStartMotion() async throws {
        try await checkCurrentTextRevisionDoesNotStartMotion()
    }
    @Test @MainActor func testFinalReplacementDoesNotDuplicateOrAnimate() async throws {
        try await checkFinalReplacementDoesNotDuplicateOrAnimate()
    }
    @Test @MainActor func testMidMotionConfirmationRetargetsToNewestCurrent() async throws {
        try await checkMidMotionConfirmationRetargetsToNewestCurrent()
    }
    @Test @MainActor func testBurstConfirmationsSettleWithNewestAtBottom() async throws {
        try await checkBurstConfirmationsSettleWithNewestAtBottom()
    }
    @Test @MainActor func testClearCancelsActiveMotion() async throws {
        try await checkClearCancelsActiveMotion()
    }
}
#endif
