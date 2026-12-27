import CoreGraphics
import CoreText
import Foundation

enum SubtitleLineRole: Equatable, Sendable {
    case translation
    case source
    case historyTranslation
    case historySource
    case status
}

struct SubtitleLayoutInput: Equatable, Sendable {
    struct Segment: Equatable, Sendable {
        let segmentID: UUID
        let sourceText: String
        let translationText: String?
    }

    let segments: [Segment]
    let displayCount: Int
    let translationOnly: Bool
    let statusText: String?

    struct PrimarySignature: Equatable, Sendable {
        let segmentID: UUID
        let translationText: String
    }

    struct HistorySignature: Equatable, Sendable {
        let segmentID: UUID
        let translationText: String
        let sourceText: String
    }

    static func displayText(
        for segment: Segment,
        translationOnly: Bool
    ) -> String? {
        if let translation = segment.translationText, !translation.isEmpty {
            return translation
        }
        guard !translationOnly else { return nil }
        return segment.sourceText.isEmpty ? nil : segment.sourceText
    }

    var primarySignature: PrimarySignature? {
        guard let segment = segments.last(where: {
            Self.displayText(for: $0, translationOnly: translationOnly) != nil
        }), let translationText = Self.displayText(for: segment, translationOnly: translationOnly) else {
            return nil
        }
        return PrimarySignature(segmentID: segment.segmentID, translationText: translationText)
    }

    var historySignatures: [HistorySignature] {
        guard let primaryIndex = segments.lastIndex(where: {
            Self.displayText(for: $0, translationOnly: translationOnly) != nil
        }) else {
            return []
        }
        return segments[..<primaryIndex].compactMap { segment in
            guard let translationText = Self.displayText(
                for: segment,
                translationOnly: translationOnly
            ) else {
                return nil
            }
            return HistorySignature(
                segmentID: segment.segmentID,
                translationText: translationText,
                sourceText: translationOnly ? "" : segment.sourceText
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
            let text: String?
            switch segment.translationState {
            case .translated(let translated, _, _):
                text = translated
            case .updating(let previousText, _):
                text = previousText
            case .pending, .failed:
                text = nil
            }
            return Segment(
                segmentID: segment.segmentID,
                sourceText: segment.sourceText,
                translationText: text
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
        let preferredMainSize = max(14.4, typographyHeight * 0.0828)
        let preferredSourceSize = max(10.8, typographyHeight * 0.0612)
        let preferredHistorySize = max(11.5, typographyHeight * 0.0684)
        let preferredHistorySourceSize = max(9.5, typographyHeight * 0.0504)

        struct Typography {
            let main: CGFloat
            let source: CGFloat
            let history: CGFloat
            let historySource: CGFloat
        }

        func typography(scale: CGFloat) -> Typography {
            Typography(
                main: max(8.5, preferredMainSize * scale),
                source: max(7.2, preferredSourceSize * scale),
                history: max(7.2, preferredHistorySize * scale),
                historySource: max(7.0, preferredHistorySourceSize * scale)
            )
        }

        let groupGap = max(4, min(12, size.height * 0.022))
        let historyBlockGap = max(2, min(6, size.height * 0.014))

        let displayCount = min(max(input.displayCount, 1), RuntimePolicy.retainedSegmentLimit)
        let entries = input.segments.compactMap { segment -> (segment: SubtitleLayoutInput.Segment, text: String)? in
            guard let text = SubtitleLayoutInput.displayText(
                for: segment,
                translationOnly: input.translationOnly
            ), !text.isEmpty else { return nil }
            return (segment, text)
        }
        let currentEntry = entries.last
        let historyLimit = currentEntry == nil ? 0 : max(0, displayCount - 1)
        let historyEntries = historyLimit == 0
            ? []
            : Array(entries.dropLast().suffix(historyLimit))
        let hasHistory = !historyEntries.isEmpty

        let contentTop = size.height - inset
        func requiredContentFits(_ typo: Typography) -> Bool {
            let mainMetrics = Self.metrics(for: .translation, size: typo.main)
            let sourceMetrics = Self.metrics(for: .source, size: typo.source)
            let statusMetrics = Self.metrics(for: .status, size: typo.source)
            let historyMetrics = Self.metrics(for: .historyTranslation, size: typo.history)
            let available = contentTop - (inset + statusMetrics.lineHeight + groupGap)
            guard available > 0 else { return false }
            guard let currentEntry else { return true }
            let currentLines = Self.wrap(
                text: currentEntry.text,
                role: .translation,
                segmentID: currentEntry.segment.segmentID,
                fontSize: typo.main,
                width: contentWidth,
                maximumLines: .max
            )
            var required = CGFloat(currentLines.count) * mainMetrics.lineHeight
            if !input.translationOnly,
               !currentEntry.segment.sourceText.isEmpty,
               currentEntry.segment.sourceText != currentEntry.text {
                required += max(2, groupGap * 0.5) + sourceMetrics.lineHeight
            }
            if hasHistory {
                required += groupGap + historyMetrics.lineHeight
            }
            return required <= available
        }

        let minimumScale: CGFloat = 0.5
        var scale: CGFloat = 1
        if !requiredContentFits(typography(scale: 1)) {
            if requiredContentFits(typography(scale: minimumScale)) {
                var low = minimumScale
                var high: CGFloat = 1
                for _ in 0..<12 {
                    let mid = (low + high) / 2
                    if requiredContentFits(typography(scale: mid)) {
                        low = mid
                    } else {
                        high = mid
                    }
                }
                scale = low
            } else {
                scale = minimumScale
            }
        }
        let typo = typography(scale: scale)
        let mainMetrics = Self.metrics(for: .translation, size: typo.main)
        let sourceMetrics = Self.metrics(for: .source, size: typo.source)
        let statusMetrics = Self.metrics(for: .status, size: typo.source)
        let historyMetrics = Self.metrics(for: .historyTranslation, size: typo.history)
        let historySourceMetrics = Self.metrics(for: .historySource, size: typo.historySource)
        let bottomSafeY = inset + statusMetrics.lineHeight + groupGap

        let currentGroup: DraftGroup
        if let currentEntry {
            let currentMaxLines = max(
                1,
                Int((max(0, contentTop - bottomSafeY) / mainMetrics.lineHeight).rounded(.down))
            )
            currentGroup = DraftGroup(lines: Self.wrap(
                text: currentEntry.text,
                role: .translation,
                segmentID: currentEntry.segment.segmentID,
                fontSize: typo.main,
                width: contentWidth,
                maximumLines: currentMaxLines
            ))
        } else {
            currentGroup = DraftGroup(lines: [])
        }
        let currentHeight = currentGroup.height
        let currentTop = bottomSafeY + currentHeight

        let needsCurrentSource: Bool
        if let currentEntry,
           !input.translationOnly,
           !currentEntry.segment.sourceText.isEmpty,
           currentEntry.segment.sourceText != currentEntry.text {
            needsCurrentSource = true
        } else {
            needsCurrentSource = false
        }
        let currentSourceGap = needsCurrentSource ? max(2, groupGap * 0.5) : 0
        let currentSourceGroup: DraftGroup
        if needsCurrentSource, let currentEntry {
            var sourceBudget = contentTop - (currentTop + currentSourceGap)
            if hasHistory {
                sourceBudget -= groupGap + historyMetrics.lineHeight
            }
            let sourceLineLimit = max(
                0,
                Int((max(0, sourceBudget) / sourceMetrics.lineHeight).rounded(.down))
            )
            if sourceLineLimit > 0 {
                currentSourceGroup = DraftGroup(lines: Self.wrap(
                    text: currentEntry.segment.sourceText,
                    role: .source,
                    segmentID: currentEntry.segment.segmentID,
                    fontSize: typo.source,
                    width: contentWidth,
                    maximumLines: sourceLineLimit
                ))
            } else {
                currentSourceGroup = DraftGroup(lines: [])
            }
        } else {
            currentSourceGroup = DraftGroup(lines: [])
        }
        let effectiveSourceGap = currentSourceGroup.lines.isEmpty ? 0 : currentSourceGap
        let currentSourceTop = currentTop + effectiveSourceGap + currentSourceGroup.height
        let historyBottom = currentSourceTop + groupGap
        let historyAvailable = max(0, contentTop - historyBottom)

        var selectedHistoryNewestFirst: [DraftGroup] = []
        var historyRemaining = historyAvailable
        for entry in historyEntries.reversed() {
            let gapNeeded = selectedHistoryNewestFirst.isEmpty ? 0 : historyBlockGap
            let availableForEntry = historyRemaining - gapNeeded
            guard availableForEntry >= historyMetrics.lineHeight else { break }
            let translationLines = Self.wrap(
                text: entry.text,
                role: .historyTranslation,
                segmentID: entry.segment.segmentID,
                fontSize: typo.history,
                width: contentWidth,
                maximumLines: .max
            )
            guard !translationLines.isEmpty else { continue }
            let needsHistorySource = !input.translationOnly
                && !entry.segment.sourceText.isEmpty
                && entry.segment.sourceText != entry.text
            let sourceLines = needsHistorySource
                ? Self.wrap(
                    text: entry.segment.sourceText,
                    role: .historySource,
                    segmentID: entry.segment.segmentID,
                    fontSize: typo.historySource,
                    width: contentWidth,
                    maximumLines: .max
                )
                : []
            let translationHeight = CGFloat(translationLines.count) * historyMetrics.lineHeight
            let sourceHeight = CGFloat(sourceLines.count) * historySourceMetrics.lineHeight
            let fullHeight = translationHeight + sourceHeight
            if fullHeight <= availableForEntry {
                selectedHistoryNewestFirst.append(DraftGroup(lines: translationLines + sourceLines))
                historyRemaining -= gapNeeded + fullHeight
            } else if translationHeight <= availableForEntry {
                selectedHistoryNewestFirst.append(DraftGroup(lines: translationLines))
                historyRemaining -= gapNeeded + translationHeight
            } else {
                let maxLines = Int((availableForEntry / historyMetrics.lineHeight).rounded(.down))
                if maxLines >= 1 {
                    let truncated = Self.wrap(
                        text: entry.text,
                        role: .historyTranslation,
                        segmentID: entry.segment.segmentID,
                        fontSize: typo.history,
                        width: contentWidth,
                        maximumLines: maxLines
                    )
                    if !truncated.isEmpty {
                        selectedHistoryNewestFirst.append(DraftGroup(lines: truncated))
                    }
                }
                break
            }
        }

        var positioned: [Line] = []
        var historyCursor = historyBottom
        for group in selectedHistoryNewestFirst {
            var top = historyCursor + group.height
            Self.position(
                group,
                top: &top,
                inset: inset,
                into: &positioned
            )
            historyCursor += group.height + historyBlockGap
        }

        if !currentSourceGroup.lines.isEmpty {
            var sourceTopCursor = currentSourceTop
            Self.position(
                currentSourceGroup,
                top: &sourceTopCursor,
                inset: inset,
                into: &positioned
            )
        }

        if !currentGroup.lines.isEmpty {
            var currentTopCursor = currentTop
            Self.position(
                currentGroup,
                top: &currentTopCursor,
                inset: inset,
                into: &positioned
            )
        }

        if let statusText = input.statusText {
            let statusGroup = DraftGroup(lines: Self.wrap(
                text: statusText,
                role: .status,
                segmentID: nil,
                fontSize: typo.source,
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
        let eased = ease(progress)
        let entryRise = max(10, to.size.height * 0.16)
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
                    result.append(contentsOf: transformed(
                        toBlock,
                        firstBaseline: lerp(
                            toBlock.firstBaseline - entryRise,
                            toBlock.firstBaseline,
                            eased
                        ),
                        fontScale: lerp(0.92, 1, eased),
                        gray: lerp(0.72, toBlock.gray, eased),
                        opacity: lerp(0, toBlock.opacity, eased),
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
                    if fromBlock.lines.map(\.text) == toBlock.lines.map(\.text) {
                        result.append(contentsOf: transformed(
                            fromBlock,
                            firstBaseline: lerp(fromBlock.firstBaseline, toBlock.firstBaseline, eased),
                            fontScale: lerp(1, endScale, eased),
                            gray: lerp(fromBlock.gray, toBlock.gray, eased),
                            opacity: lerp(fromBlock.opacity, toBlock.opacity, eased),
                            role: fromBlock.role
                        ))
                    } else {
                        result.append(contentsOf: transformed(
                            fromBlock,
                            firstBaseline: lerp(fromBlock.firstBaseline, toBlock.firstBaseline, eased),
                            fontScale: lerp(1, endScale, eased),
                            gray: lerp(fromBlock.gray, toBlock.gray, eased),
                            opacity: fromBlock.opacity * (1 - eased),
                            role: fromBlock.role
                        ))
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
                            opacity: toBlock.opacity * eased,
                            role: toBlock.role
                        ))
                    }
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
                case .source, .status:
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
                    result.append(contentsOf: transformed(
                        toBlock,
                        firstBaseline: lerp(
                            toBlock.firstBaseline - entryRise,
                            toBlock.firstBaseline,
                            eased
                        ),
                        fontScale: lerp(0.92, 1, eased),
                        gray: lerp(0.72, toBlock.gray, eased),
                        opacity: lerp(0, toBlock.opacity, eased),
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
        case .translation, .historyTranslation:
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
