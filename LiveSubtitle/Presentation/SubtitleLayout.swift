import CoreGraphics
import CoreText
import Foundation

enum SubtitleLineRole: Equatable, Sendable {
    case translation
    case source
    case historyTranslation
    case historySource
    case draft
    case status
}

struct SubtitleLayoutInput: Equatable, Sendable {
    enum SegmentKind: Equatable, Sendable {
        case committed
        case draft
    }

    struct Segment: Equatable, Sendable {
        let segmentID: UUID
        let sourceText: String
        let translationText: String?
        let kind: SegmentKind
    }

    let segments: [Segment]
    let displayCount: Int
    let translationOnly: Bool
    let statusText: String?

    var committedSegmentIDs: [UUID] {
        segments.compactMap { segment in
            guard segment.kind == .committed,
                  let translation = segment.translationText,
                  !translation.isEmpty else {
                return nil
            }
            return segment.segmentID
        }
    }

    struct PrimarySignature: Equatable, Sendable {
        let segmentID: UUID
        let translationText: String
    }

    struct HistorySignature: Equatable, Sendable {
        let segmentID: UUID
        let translationText: String
        let sourceText: String
    }

    var primarySignature: PrimarySignature? {
        guard let segment = segments.last(where: {
            $0.kind == .committed && !($0.translationText ?? "").isEmpty
        }), let translationText = segment.translationText else {
            return nil
        }
        return PrimarySignature(segmentID: segment.segmentID, translationText: translationText)
    }

    var historySignatures: [HistorySignature] {
        guard let primaryIndex = segments.lastIndex(where: {
            $0.kind == .committed && !($0.translationText ?? "").isEmpty
        }) else {
            return []
        }
        return segments[..<primaryIndex].compactMap { segment in
            guard segment.kind == .committed,
                  let translationText = segment.translationText,
                  !translationText.isEmpty else {
                return nil
            }
            return HistorySignature(
                segmentID: segment.segmentID,
                translationText: translationText,
                sourceText: segment.sourceText
            )
        }
    }

    init(waitingForAudio: Void) {
        segments = []
        displayCount = RuntimePolicy.defaultDisplayCount
        translationOnly = false
        statusText = "等待声音"
    }

    init(
        segments: [Segment],
        displayCount: Int,
        translationOnly: Bool,
        statusText: String?
    ) {
        self.segments = segments
        self.displayCount = displayCount
        self.translationOnly = translationOnly
        self.statusText = statusText
    }

    init(snapshot: SubtitleSnapshot) {
        segments = snapshot.segments.map { segment in
            let presentation: (text: String?, kind: SegmentKind)
            switch segment.translationState {
            case .translated(let text, let isFinal, _):
                if segment.stability == .final, isFinal {
                    presentation = (text, .committed)
                } else {
                    presentation = (text, .draft)
                }
            case .updating(let previousText, _):
                if segment.stability == .final, let previousText {
                    presentation = (previousText, .committed)
                } else {
                    presentation = (previousText, .draft)
                }
            case .pending, .failed:
                presentation = (nil, .draft)
            }
            return Segment(
                segmentID: segment.segmentID,
                sourceText: segment.sourceText,
                translationText: presentation.text,
                kind: presentation.kind
            )
        }
        displayCount = snapshot.displayCount
        translationOnly = snapshot.displayStyle == .translationOnly
        switch snapshot.status {
        case .waitingForAudio: statusText = "等待声音"
        case .listening: statusText = nil
        case .processingSlowly: statusText = "处理较慢"
        case .localFallback: statusText = "AI 不可用，已切换本地"
        case .stopping: statusText = "正在停止"
        case .failed: statusText = "字幕已停止"
        }
    }

    func focusing(on segmentID: UUID?) -> SubtitleLayoutInput {
        guard let segmentID,
              let index = segments.lastIndex(where: {
                  $0.segmentID == segmentID && $0.kind == .committed
              }) else {
            return self
        }
        let focusedSegments = segments.enumerated().compactMap { offset, segment in
            offset <= index || segment.kind == .draft ? segment : nil
        }
        return SubtitleLayoutInput(
            segments: focusedSegments,
            displayCount: displayCount,
            translationOnly: translationOnly,
            statusText: statusText
        )
    }

}

enum SubtitleMotionKind: Equatable, Sendable {
    case confirmation
    case revision
    case historyOnly
}

struct SubtitleLayoutMotion: Sendable {
    let from: SubtitleLayout
    let kind: SubtitleMotionKind
    let progress: CGFloat
}

struct SubtitleLayout: Equatable, Sendable {
    struct Line: Equatable, Sendable {
        let text: String
        let role: SubtitleLineRole
        let segmentID: UUID?
        let fontSize: CGFloat
        let baseline: CGPoint
        let gray: CGFloat
        let opacity: CGFloat
    }

    private struct FontMetrics: Sendable {
        let ascent: CGFloat
        let descent: CGFloat
        let leading: CGFloat
        let lineHeight: CGFloat
    }

    private struct DraftLine: Sendable {
        let text: String
        let role: SubtitleLineRole
        let segmentID: UUID?
        let fontSize: CGFloat
        let metrics: FontMetrics
    }

    private struct DraftGroup: Sendable {
        var lines: [DraftLine]

        var height: CGFloat {
            lines.reduce(0) { $0 + $1.metrics.lineHeight }
        }
    }

    let size: CGSize
    let lines: [Line]

    init(snapshot: SubtitleSnapshot, size: CGSize) {
        self.init(input: SubtitleLayoutInput(snapshot: snapshot), size: size)
    }

    init(input: SubtitleLayoutInput, size: CGSize) {
        self.init(input: input, motion: nil, size: size)
    }

    init(motion: SubtitleLayoutMotion, target: SubtitleLayout) {
        self.size = target.size
        if motion.progress <= 0 {
            lines = motion.from.lines
        } else if motion.progress >= 1 {
            lines = target.lines
        } else {
            lines = Self.motionLines(
                from: motion.from,
                to: target,
                kind: motion.kind,
                progress: motion.progress
            )
        }
    }

    init(input: SubtitleLayoutInput, motion: SubtitleLayoutMotion?, size: CGSize) {
        self.size = size
        guard size.width > 0, size.height > 0 else {
            lines = []
            return
        }
        if let motion {
            let target = SubtitleLayout(input: input, size: size)
            if motion.progress <= 0 {
                lines = motion.from.lines
            } else if motion.progress >= 1 {
                lines = target.lines
            } else {
                lines = Self.motionLines(
                    from: motion.from,
                    to: target,
                    kind: motion.kind,
                    progress: motion.progress
                )
            }
            return
        }

        let inset = max(8, min(28, size.width * 0.035))
        let contentWidth = size.width - inset * 2
        guard contentWidth > 0 else {
            lines = []
            return
        }

        let typographyHeight = min(size.height, size.width * 9 / 16)
        let mainSize = max(14.4, typographyHeight * 0.0828)
        let sourceSize = max(10.8, typographyHeight * 0.0612)
        let draftSize = max(10.8, typographyHeight * 0.0576)
        let historySize = max(11.5, typographyHeight * 0.0684)
        let historySourceSize = max(9.5, typographyHeight * 0.0504)

        let mainMetrics = Self.metrics(for: .translation, size: mainSize)
        let sourceMetrics = Self.metrics(for: .source, size: sourceSize)
        let draftMetrics = Self.metrics(for: .draft, size: draftSize)
        let statusMetrics = Self.metrics(for: .status, size: sourceSize)
        let groupGap = max(4, min(12, size.height * 0.022))

        let displayCount = min(max(input.displayCount, 1), RuntimePolicy.retainedSegmentLimit)
        let committed = input.segments.enumerated().filter {
            $0.element.kind == .committed && Self.hasText($0.element.translationText)
        }
        let primaryEntry = committed.last
        let primaryIndex = primaryEntry?.offset
        let draftEntries = input.segments.compactMap { segment -> (segment: SubtitleLayoutInput.Segment, text: String)? in
            guard segment.kind == .draft else { return nil }
            let text = segment.translationText ?? (input.translationOnly ? nil : segment.sourceText)
            guard let text, !text.isEmpty else { return nil }
            return (segment, text)
        }
        let primary = primaryEntry?.element

        let reservedSegmentCount = (primary == nil ? 0 : 1) + draftEntries.count
        let historyLimit = max(0, displayCount - reservedSegmentCount)
        let historyCandidates = committed
            .filter { $0.offset < (primaryIndex ?? 0) }
            .map(\.element)
        let historySegments = historyLimit == 0 ? [] : Array(historyCandidates.suffix(historyLimit))

        let contentTop = size.height - inset
        let defaultMainTop = size.height * 0.58
        let bottomSafeY = inset + statusMetrics.lineHeight + groupGap
        let maximumFocusHeight = max(0, contentTop - bottomSafeY)
        let minimumFocusSize = max(10.8, mainSize * 0.72)
        let primaryGroup: DraftGroup
        if let primary, let translation = primary.translationText, !translation.isEmpty {
            primaryGroup = Self.fittedPrimaryGroup(
                text: translation,
                segmentID: primary.segmentID,
                width: contentWidth,
                preferredSize: mainSize,
                minimumSize: minimumFocusSize,
                maximumHeight: maximumFocusHeight
            )
        } else {
            primaryGroup = DraftGroup(lines: [])
        }
        let primaryHeight = primaryGroup.lines.isEmpty
            ? CGFloat(2) * mainMetrics.lineHeight
            : primaryGroup.height
        let reservedDraftSlotHeight = draftMetrics.lineHeight + groupGap
        let primaryTop = min(
            contentTop,
            max(
                defaultMainTop,
                bottomSafeY + reservedDraftSlotHeight + primaryHeight
            )
        )
        let primaryBottom = primaryTop - primaryHeight
        let draftTop = primaryBottom - groupGap

        let hasSourceSlot = primary != nil && !input.translationOnly && !(primary?.sourceText.isEmpty ?? true)
        let sourceSlotBottom = primaryTop + groupGap
        let availableSourceHeight = max(0, contentTop - sourceSlotBottom)
        let sourceLineLimit = min(
            2,
            Int((availableSourceHeight / sourceMetrics.lineHeight).rounded(.down))
        )
        let sourceGroup: DraftGroup
        if hasSourceSlot, sourceLineLimit > 0, let primary {
            sourceGroup = DraftGroup(lines: Self.wrap(
                text: primary.sourceText,
                role: .source,
                segmentID: primary.segmentID,
                fontSize: sourceSize,
                width: contentWidth,
                maximumLines: sourceLineLimit
            ))
        } else {
            sourceGroup = DraftGroup(lines: [])
        }
        let sourceSlotTop = sourceSlotBottom + sourceGroup.height
        let historyBottom = (sourceGroup.lines.isEmpty ? primaryTop : sourceSlotTop) + groupGap
        let historyAvailable = max(0, contentTop - historyBottom)

        var positioned: [Line] = []
        var historyGroups: [DraftGroup] = []
        var compactHistoryGroups: [DraftGroup] = []
        for segment in historySegments {
            let group = Self.historyGroup(
                segment,
                translationOnly: input.translationOnly,
                width: contentWidth,
                translationSize: historySize,
                sourceSize: historySourceSize
            )
            guard !group.lines.isEmpty else { continue }
            historyGroups.append(group)
            let compact = DraftGroup(lines: group.lines.filter { $0.role == .historyTranslation })
            if !compact.lines.isEmpty { compactHistoryGroups.append(compact) }
        }
        let fullHistoryHeight = historyGroups.reduce(0) { $0 + $1.height }
        let compactHistoryHeight = compactHistoryGroups.reduce(0) { $0 + $1.height }
        let selectedHistory: [DraftGroup]
        if fullHistoryHeight <= historyAvailable {
            selectedHistory = historyGroups
        } else if compactHistoryHeight <= historyAvailable {
            selectedHistory = compactHistoryGroups
        } else {
            var compactSelection: [DraftGroup] = []
            var compactHeight: CGFloat = 0
            for group in compactHistoryGroups.reversed() {
                guard compactHeight + group.height <= historyAvailable else { break }
                compactSelection.insert(group, at: 0)
                compactHeight += group.height
            }
            selectedHistory = compactSelection
        }
        var historyTopCursor = contentTop
        for group in selectedHistory {
            Self.position(
                group,
                top: &historyTopCursor,
                inset: inset,
                into: &positioned
            )
        }

        if !sourceGroup.lines.isEmpty {
            var sourceTopCursor = sourceSlotBottom + sourceGroup.height
            Self.position(
                sourceGroup,
                top: &sourceTopCursor,
                inset: inset,
                into: &positioned
            )
        }

        if !primaryGroup.lines.isEmpty {
            var primaryTopCursor = primaryTop
            Self.position(
                primaryGroup,
                top: &primaryTopCursor,
                inset: inset,
                into: &positioned
            )
        }

        let availableDraftLines = max(
            0,
            Int(((draftTop - bottomSafeY) / draftMetrics.lineHeight).rounded(.down))
        )
        let visibleDraftEntries = Self.selectVisibleDrafts(
            draftEntries,
            capacity: availableDraftLines
        )
        if !visibleDraftEntries.isEmpty {
            let lineLimits = Self.draftLineLimits(
                count: visibleDraftEntries.count,
                availableLines: availableDraftLines
            )
            var draftTopCursor = draftTop
            for (entry, lineLimit) in zip(visibleDraftEntries, lineLimits) {
                let draftGroup = DraftGroup(lines: Self.wrap(
                    text: entry.text,
                    role: .draft,
                    segmentID: entry.segment.segmentID,
                    fontSize: draftSize,
                    width: contentWidth,
                    maximumLines: lineLimit
                ))
                Self.position(
                    draftGroup,
                    top: &draftTopCursor,
                    inset: inset,
                    into: &positioned
                )
            }
        }

        if let statusText = input.statusText {
            let statusGroup = DraftGroup(lines: Self.wrap(
                text: statusText,
                role: .status,
                segmentID: nil,
                fontSize: sourceSize,
                width: contentWidth,
                maximumLines: 1
            ))
            var statusTopCursor = inset + statusGroup.height
            Self.position(
                statusGroup,
                top: &statusTopCursor,
                inset: inset,
                into: &positioned
            )
        }

        lines = positioned
    }

    private enum MotionFamily: Hashable {
        case translation
        case source
        case status
    }

    private struct MotionKey: Hashable {
        let segmentID: UUID?
        let family: MotionFamily
    }

    private struct MotionBlock {
        let lines: [Line]

        var firstBaseline: CGFloat { lines.first?.baseline.y ?? 0 }
        var fontSize: CGFloat { lines.first?.fontSize ?? 0 }
        var gray: CGFloat { lines.first?.gray ?? 0 }
        var opacity: CGFloat { lines.first?.opacity ?? 0 }
        var role: SubtitleLineRole { lines.first?.role ?? .status }
    }

    private static func motionLines(
        from: SubtitleLayout,
        to: SubtitleLayout,
        kind: SubtitleMotionKind,
        progress: CGFloat
    ) -> [Line] {
        let fromBlocks = motionBlocks(from)
        let toBlocks = motionBlocks(to)
        let fromOrder = motionOrder(from)
        let toOrder = motionOrder(to)
        var orderedKeys = toOrder
        for key in fromOrder where !orderedKeys.contains(key) {
            orderedKeys.append(key)
        }
        let revisionKey: MotionKey? = kind == .revision
            ? from.lines.first { $0.role == .translation }.map(motionKey(for:))
            : nil
        let draftAnchor = fromOrder.compactMap { fromBlocks[$0] }.first { $0.role == .draft }
        let eased = ease(progress)
        var result: [Line] = []

        for key in orderedKeys {
            let fromBlock = fromBlocks[key]
            let toBlock = toBlocks[key]

            if key == revisionKey {
                if let fromBlock {
                    let fade = ease(min(1, max(0, progress / 0.22)))
                    result.append(contentsOf: transformed(
                        fromBlock,
                        firstBaseline: fromBlock.firstBaseline +
                            max(6, to.size.height * 0.06) * fade,
                        fontScale: 1 - 0.02 * fade,
                        gray: fromBlock.gray,
                        opacity: fromBlock.opacity * (1 - fade),
                        role: fromBlock.role
                    ))
                }
                if let toBlock {
                    let startBaseline = draftAnchor?.firstBaseline ??
                        (toBlock.firstBaseline - to.size.height * 0.28)
                    let startScale = draftAnchor.map {
                        clamp($0.fontSize / max(toBlock.fontSize, 0.001), 0.52, 0.82)
                    } ?? 0.78
                    let startGray = draftAnchor?.gray ?? 0.62
                    let startOpacity = draftAnchor.map { min($0.opacity, 0.88) } ?? 0
                    result.append(contentsOf: transformed(
                        toBlock,
                        firstBaseline: lerp(startBaseline, toBlock.firstBaseline, eased),
                        fontScale: lerp(startScale, 1, eased),
                        gray: lerp(startGray, toBlock.gray, eased),
                        opacity: lerp(startOpacity, toBlock.opacity, eased),
                        role: toBlock.role
                    ))
                }
                continue
            }

            switch (fromBlock, toBlock) {
            case let (fromBlock?, toBlock?):
                let movesFocusToHistory =
                    (fromBlock.role == .translation && toBlock.role == .historyTranslation) ||
                    (fromBlock.role == .source && toBlock.role == .historySource)
                if movesFocusToHistory {
                    let endScale = clamp(
                        toBlock.fontSize / max(fromBlock.fontSize, 0.001),
                        0.5,
                        1.2
                    )
                    result.append(contentsOf: transformed(
                        fromBlock,
                        firstBaseline: lerp(fromBlock.firstBaseline, toBlock.firstBaseline, eased),
                        fontScale: lerp(1, endScale, eased),
                        gray: lerp(fromBlock.gray, toBlock.gray, eased),
                        opacity: lerp(fromBlock.opacity, toBlock.opacity, eased),
                        role: fromBlock.role
                    ))
                } else if fromBlock.role == .draft && toBlock.role == .translation {
                    let startScale = clamp(
                        fromBlock.fontSize / max(toBlock.fontSize, 0.001),
                        0.52,
                        0.82
                    )
                    result.append(contentsOf: transformed(
                        toBlock,
                        firstBaseline: lerp(fromBlock.firstBaseline, toBlock.firstBaseline, eased),
                        fontScale: lerp(startScale, 1, eased),
                        gray: lerp(fromBlock.gray, toBlock.gray, eased),
                        opacity: lerp(min(fromBlock.opacity, 0.88), toBlock.opacity, eased),
                        role: toBlock.role
                    ))
                } else {
                    let startScale = clamp(
                        fromBlock.fontSize / max(toBlock.fontSize, 0.001),
                        0.5,
                        1.5
                    )
                    result.append(contentsOf: transformed(
                        toBlock,
                        firstBaseline: lerp(fromBlock.firstBaseline, toBlock.firstBaseline, eased),
                        fontScale: lerp(startScale, 1, eased),
                        gray: lerp(fromBlock.gray, toBlock.gray, eased),
                        opacity: lerp(fromBlock.opacity, toBlock.opacity, eased),
                        role: toBlock.role
                    ))
                }

            case let (fromBlock?, nil):
                let lift: CGFloat
                let endScale: CGFloat
                switch fromBlock.role {
                case .translation:
                    lift = max(6, to.size.height * 0.06)
                    endScale = 0.98
                case .historyTranslation, .historySource:
                    lift = to.size.height * 0.16
                    endScale = 1
                case .draft, .source, .status:
                    lift = 8
                    endScale = 1
                }
                result.append(contentsOf: transformed(
                    fromBlock,
                    firstBaseline: fromBlock.firstBaseline + lift * eased,
                    fontScale: lerp(1, endScale, eased),
                    gray: fromBlock.gray,
                    opacity: fromBlock.opacity * (1 - eased),
                    role: fromBlock.role
                ))

            case let (nil, toBlock?):
                switch toBlock.role {
                case .translation:
                    let startBaseline = draftAnchor?.firstBaseline ??
                        (toBlock.firstBaseline - to.size.height * 0.28)
                    let startScale = draftAnchor.map {
                        clamp($0.fontSize / max(toBlock.fontSize, 0.001), 0.52, 0.82)
                    } ?? 0.78
                    let startGray = draftAnchor?.gray ?? 0.62
                    let startOpacity = draftAnchor.map { min($0.opacity, 0.88) } ?? 0
                    result.append(contentsOf: transformed(
                        toBlock,
                        firstBaseline: lerp(startBaseline, toBlock.firstBaseline, eased),
                        fontScale: lerp(startScale, 1, eased),
                        gray: lerp(startGray, toBlock.gray, eased),
                        opacity: lerp(startOpacity, toBlock.opacity, eased),
                        role: toBlock.role
                    ))
                case .historyTranslation, .historySource:
                    result.append(contentsOf: transformed(
                        toBlock,
                        firstBaseline: lerp(toBlock.firstBaseline - 10, toBlock.firstBaseline, eased),
                        fontScale: 1,
                        gray: toBlock.gray,
                        opacity: eased * toBlock.opacity,
                        role: toBlock.role
                    ))
                case .draft:
                    let delayed = ease(clamp((progress - 0.17) / 0.83, 0, 1))
                    result.append(contentsOf: transformed(
                        toBlock,
                        firstBaseline: lerp(toBlock.firstBaseline - 8, toBlock.firstBaseline, delayed),
                        fontScale: 1,
                        gray: toBlock.gray,
                        opacity: delayed * toBlock.opacity,
                        role: toBlock.role
                    ))
                case .source:
                    result.append(contentsOf: transformed(
                        toBlock,
                        firstBaseline: lerp(toBlock.firstBaseline - 8, toBlock.firstBaseline, eased),
                        fontScale: 1,
                        gray: toBlock.gray,
                        opacity: eased * toBlock.opacity,
                        role: toBlock.role
                    ))
                case .status:
                    result.append(contentsOf: toBlock.lines)
                }

            case (nil, nil):
                break
            }
        }
        return result
    }

    private static func motionBlocks(_ layout: SubtitleLayout) -> [MotionKey: MotionBlock] {
        var grouped: [MotionKey: [Line]] = [:]
        for line in layout.lines {
            grouped[motionKey(for: line), default: []].append(line)
        }
        var blocks: [MotionKey: MotionBlock] = [:]
        for (key, lines) in grouped {
            blocks[key] = MotionBlock(lines: lines.sorted { $0.baseline.y > $1.baseline.y })
        }
        return blocks
    }

    private static func motionOrder(_ layout: SubtitleLayout) -> [MotionKey] {
        var keys: [MotionKey] = []
        for line in layout.lines {
            let key = motionKey(for: line)
            if !keys.contains(key) { keys.append(key) }
        }
        return keys
    }

    private static func motionKey(for line: Line) -> MotionKey {
        let family: MotionFamily
        switch line.role {
        case .translation, .historyTranslation, .draft:
            family = .translation
        case .source, .historySource:
            family = .source
        case .status:
            family = .status
        }
        return MotionKey(segmentID: line.segmentID, family: family)
    }

    private static func transformed(
        _ block: MotionBlock,
        firstBaseline: CGFloat,
        fontScale: CGFloat,
        gray: CGFloat,
        opacity: CGFloat,
        role: SubtitleLineRole
    ) -> [Line] {
        guard opacity > 0.001, fontScale > 0 else { return [] }
        return block.lines.map { line in
            Line(
                text: line.text,
                role: role,
                segmentID: line.segmentID,
                fontSize: max(1, line.fontSize * fontScale),
                baseline: CGPoint(
                    x: line.baseline.x,
                    y: firstBaseline + (line.baseline.y - block.firstBaseline) * fontScale
                ),
                gray: gray,
                opacity: opacity
            )
        }
    }

    private static func lerp(_ start: CGFloat, _ end: CGFloat, _ progress: CGFloat) -> CGFloat {
        start + (end - start) * progress
    }

    private static func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        min(max(value, lower), upper)
    }

    private static func ease(_ progress: CGFloat) -> CGFloat {
        let target = clamp(progress, 0, 1)
        var low: CGFloat = 0
        var high: CGFloat = 1
        for _ in 0..<12 {
            let mid = (low + high) / 2
            if cubic(mid, 0.37, 0.63) < target {
                low = mid
            } else {
                high = mid
            }
        }
        return cubic((low + high) / 2, 0, 1)
    }

    private static func cubic(_ value: CGFloat, _ first: CGFloat, _ second: CGFloat) -> CGFloat {
        let inverse = 1 - value
        return 3 * inverse * inverse * value * first +
            3 * inverse * value * value * second +
            value * value * value
    }

    func draw(in context: CGContext) {
        context.setFillColor(CGColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        for line in lines {
            guard line.opacity > 0.001 else { continue }
            let font = Self.font(for: line.role, size: line.fontSize)
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                    CGColor(gray: line.gray, alpha: line.opacity)
            ]
            let attributed = NSAttributedString(string: line.text, attributes: attributes)
            let coreTextLine = CTLineCreateWithAttributedString(attributed)
            context.textPosition = line.baseline
            CTLineDraw(coreTextLine, context)
        }
    }

    private static func color(for role: SubtitleLineRole) -> (gray: CGFloat, opacity: CGFloat) {
        switch role {
        case .translation:
            (1, 1)
        case .source:
            (0.78, 1)
        case .historyTranslation:
            (0.68, 1)
        case .historySource:
            (0.54, 1)
        case .draft:
            (0.62, 1)
        case .status:
            (0.82, 1)
        }
    }

    private static func font(for role: SubtitleLineRole, size: CGFloat) -> CTFont {
        let style: CTFontUIFontType = role == .translation ? .emphasizedSystem : .system
        return CTFontCreateUIFontForLanguage(style, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
    }

    private static func metrics(for role: SubtitleLineRole, size: CGFloat) -> FontMetrics {
        let font = font(for: role, size: size)
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        let leading = CTFontGetLeading(font)
        return FontMetrics(
            ascent: ascent,
            descent: descent,
            leading: leading,
            lineHeight: ceil(ascent + descent + leading) + 4
        )
    }

    private static func fittedPrimaryGroup(
        text: String,
        segmentID: UUID,
        width: CGFloat,
        preferredSize: CGFloat,
        minimumSize: CGFloat,
        maximumHeight: CGFloat
    ) -> DraftGroup {
        var fontSize = preferredSize
        var group = DraftGroup(lines: wrap(
            text: text,
            role: .translation,
            segmentID: segmentID,
            fontSize: fontSize,
            width: width,
            maximumLines: .max
        ))
        while group.height > maximumHeight, fontSize > minimumSize + 0.01 {
            fontSize = max(minimumSize, fontSize - 0.5)
            group = DraftGroup(lines: wrap(
                text: text,
                role: .translation,
                segmentID: segmentID,
                fontSize: fontSize,
                width: width,
                maximumLines: .max
            ))
        }
        return group
    }

    private static func selectVisibleDrafts(
        _ drafts: [(segment: SubtitleLayoutInput.Segment, text: String)],
        capacity: Int
    ) -> [(segment: SubtitleLayoutInput.Segment, text: String)] {
        guard capacity > 0, !drafts.isEmpty else { return [] }
        guard drafts.count > capacity else { return drafts }
        if capacity == 1 { return [drafts[0]] }

        var indices: [Int] = [0, drafts.count - 1]
        var cursor = drafts.count - 2
        while indices.count < capacity, cursor > 0 {
            indices.append(cursor)
            cursor -= 1
        }
        return indices.sorted().map { drafts[$0] }
    }

    private static func draftLineLimits(count: Int, availableLines: Int) -> [Int] {
        guard count > 0, availableLines >= count else { return [] }
        var limits = [Int](repeating: 1, count: count)
        var remaining = availableLines - count
        for index in stride(from: count - 1, through: 0, by: -1) where remaining > 0 {
            let additional = min(remaining, 2)
            limits[index] += additional
            remaining -= additional
        }
        return limits
    }

    private static func historyGroup(
        _ segment: SubtitleLayoutInput.Segment,
        translationOnly: Bool,
        width: CGFloat,
        translationSize: CGFloat,
        sourceSize: CGFloat
    ) -> DraftGroup {
        var drafts: [DraftLine] = []
        if let translation = segment.translationText, !translation.isEmpty {
            drafts.append(contentsOf: wrap(
                text: translation,
                role: .historyTranslation,
                segmentID: segment.segmentID,
                fontSize: translationSize,
                width: width,
                maximumLines: 2
            ))
            if !translationOnly, !segment.sourceText.isEmpty {
                drafts.append(contentsOf: wrap(
                    text: segment.sourceText,
                    role: .historySource,
                    segmentID: segment.segmentID,
                    fontSize: sourceSize,
                    width: width,
                    maximumLines: 1
                ))
            }
        }
        return DraftGroup(lines: drafts)
    }

    private static func position(
        _ group: DraftGroup,
        top: inout CGFloat,
        inset: CGFloat,
        into positioned: inout [Line]
    ) {
        for draft in group.lines {
            let baselineY = top - draft.metrics.ascent
            let color = color(for: draft.role)
            positioned.append(Line(
                text: draft.text,
                role: draft.role,
                segmentID: draft.segmentID,
                fontSize: draft.fontSize,
                baseline: CGPoint(x: inset, y: baselineY),
                gray: color.gray,
                opacity: color.opacity
            ))
            top -= draft.metrics.lineHeight
        }
    }

    private static func hasText(_ text: String?) -> Bool {
        guard let text else { return false }
        return !text.isEmpty
    }

    private static func wrap(
        text: String,
        role: SubtitleLineRole,
        segmentID: UUID?,
        fontSize: CGFloat,
        width: CGFloat,
        maximumLines: Int
    ) -> [DraftLine] {
        guard !text.isEmpty, width > 0, maximumLines > 0 else { return [] }
        let font = Self.font(for: role, size: fontSize)
        let fontMetrics = metrics(for: role, size: fontSize)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ]
        var wrappedText: [String] = []
        for paragraph in text.components(separatedBy: .newlines) where !paragraph.isEmpty {
            let attributed = NSAttributedString(string: paragraph, attributes: attributes)
            let typesetter = CTTypesetterCreateWithAttributedString(attributed)
            let nsText = paragraph as NSString
            var start = 0
            while start < nsText.length {
                var count = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
                if count <= 0 {
                    let index = String.Index(utf16Offset: start, in: paragraph)
                    let range = paragraph.rangeOfComposedCharacterSequence(at: index)
                    count = range.upperBound.utf16Offset(in: paragraph) - start
                }
                guard count > 0 else { break }
                wrappedText.append(nsText.substring(with: NSRange(location: start, length: count)))
                start += count
            }
        }
        if wrappedText.count > maximumLines {
            wrappedText = Array(wrappedText.prefix(maximumLines))
            if let last = wrappedText.last {
                wrappedText[wrappedText.count - 1] = truncatedLine(last, font: font, width: width)
            }
        }
        return wrappedText.map {
            DraftLine(
                text: $0,
                role: role,
                segmentID: segmentID,
                fontSize: fontSize,
                metrics: fontMetrics
            )
        }
    }

    private static func truncatedLine(_ text: String, font: CTFont, width: CGFloat) -> String {
        let ellipsis = "…"
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font
        ]
        func fits(_ candidate: String) -> Bool {
            let attributed = NSAttributedString(string: candidate, attributes: attributes)
            let line = CTLineCreateWithAttributedString(attributed)
            return CTLineGetTypographicBounds(line, nil, nil, nil) <= Double(width)
        }
        if fits(text + ellipsis) { return text + ellipsis }
        var result = ellipsis
        for index in text.indices {
            let candidate = String(text[...index]) + ellipsis
            if fits(candidate) {
                result = candidate
            } else {
                break
            }
        }
        return result
    }
}
