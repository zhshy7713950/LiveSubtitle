import CoreGraphics
import CoreText
import Foundation

enum SubtitleLineRole: Sendable {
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

    init(waitingForAudio: Void) {
        segments = []
        displayCount = RuntimePolicy.defaultDisplayCount
        translationOnly = false
        statusText = "等待声音"
    }

    init(snapshot: SubtitleSnapshot) {
        segments = snapshot.segments.map { segment in
            let presentation: (text: String?, kind: SegmentKind)
            switch segment.translationState {
            case .translated(let text, let isFinal, let provider):
                if segment.stability == .final, isFinal {
                    presentation = (
                        Self.marked(text, provider: provider, effectiveMode: snapshot.effectiveMode),
                        .committed
                    )
                } else {
                    presentation = (text, .draft)
                }
            case .updating(let previousText, let previousProvider):
                if segment.stability == .final, let previousText {
                    presentation = (
                        Self.marked(previousText, provider: previousProvider, effectiveMode: snapshot.effectiveMode),
                        .committed
                    )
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

    private static func marked(
        _ text: String,
        provider: TranslationProvider?,
        effectiveMode: EffectiveMode
    ) -> String {
        guard effectiveMode == .ai, provider == .local else { return text }
        return "本地 · " + text
    }
}

struct SubtitleLayout: Sendable {
    struct Line: Sendable {
        let text: String
        let role: SubtitleLineRole
        let segmentID: UUID?
        let fontSize: CGFloat
        let baseline: CGPoint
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
        self.size = size
        guard size.width > 0, size.height > 0 else {
            lines = []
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
        let draftEntry = input.segments.enumerated().reversed().first {
            $0.offset > (primaryIndex ?? -1) && $0.element.kind == .draft
        }
        let primary = primaryEntry?.element
        let draft = draftEntry?.element
        let draftText = draft?.translationText ?? (input.translationOnly ? nil : draft?.sourceText)
        let hasDisplayedDraft = draftText.map { !$0.isEmpty } ?? false

        let reservedSegmentCount = (primary == nil ? 0 : 1) + (hasDisplayedDraft ? 1 : 0)
        let historyLimit = max(0, displayCount - reservedSegmentCount)
        let historyCandidates = committed
            .filter { $0.offset < (primaryIndex ?? 0) }
            .map(\.element)
        let historySegments = historyLimit == 0 ? [] : Array(historyCandidates.suffix(historyLimit))

        let mainSlotTop = size.height * 0.58
        let bottomSafeY = inset + statusMetrics.lineHeight + groupGap
        let preferredMainLines = max(2, Int((size.height * 0.22 / mainMetrics.lineHeight).rounded(.down)))
        let availableMainLines = max(
            1,
            Int(((mainSlotTop - bottomSafeY) / mainMetrics.lineHeight).rounded(.down))
        )
        let mainLineLimit = min(preferredMainLines, availableMainLines)
        let mainSlotHeight = CGFloat(mainLineLimit) * mainMetrics.lineHeight
        let draftTop = mainSlotTop - mainSlotHeight - groupGap

        let hasSourceSlot = primary != nil && !input.translationOnly && !(primary?.sourceText.isEmpty ?? true)
        let sourceLineLimit = 2
        let sourceSlotBottom = mainSlotTop + groupGap
        let sourceSlotTop = sourceSlotBottom + (hasSourceSlot
            ? CGFloat(sourceLineLimit) * sourceMetrics.lineHeight
            : 0)
        let historyBottom = (hasSourceSlot ? sourceSlotTop : mainSlotTop) + groupGap
        let historyTop = size.height - inset
        let historyAvailable = max(0, historyTop - historyBottom)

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
        var historyTopCursor = historyTop
        for group in selectedHistory {
            Self.position(
                group,
                top: &historyTopCursor,
                inset: inset,
                into: &positioned
            )
        }

        if let primary, hasSourceSlot {
            let sourceLines = Self.wrap(
                text: primary.sourceText,
                role: .source,
                segmentID: primary.segmentID,
                fontSize: sourceSize,
                width: contentWidth,
                maximumLines: sourceLineLimit
            )
            let sourceGroup = DraftGroup(lines: sourceLines)
            var sourceTopCursor = sourceSlotBottom + sourceGroup.height
            Self.position(
                sourceGroup,
                top: &sourceTopCursor,
                inset: inset,
                into: &positioned
            )
        }

        if let primary, let translation = primary.translationText, !translation.isEmpty {
            let primaryGroup = DraftGroup(lines: Self.wrap(
                text: translation,
                role: .translation,
                segmentID: primary.segmentID,
                fontSize: mainSize,
                width: contentWidth,
                maximumLines: mainLineLimit
            ))
            var primaryTopCursor = mainSlotTop
            Self.position(
                primaryGroup,
                top: &primaryTopCursor,
                inset: inset,
                into: &positioned
            )
        }

        if let draft, let draftText, !draftText.isEmpty {
            let availableDraftLines = max(
                0,
                Int(((draftTop - bottomSafeY) / draftMetrics.lineHeight).rounded(.down))
            )
            let draftLineLimit = min(3, availableDraftLines)
            if draftLineLimit > 0 {
                let draftGroup = DraftGroup(lines: Self.wrap(
                    text: draftText,
                    role: .draft,
                    segmentID: draft.segmentID,
                    fontSize: draftSize,
                    width: contentWidth,
                    maximumLines: draftLineLimit
                ))
                var draftTopCursor = draftTop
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

    func draw(in context: CGContext) {
        context.setFillColor(CGColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        for line in lines {
            let font = Self.font(for: line.role, size: line.fontSize)
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color(for: line.role)
            ]
            let attributed = NSAttributedString(string: line.text, attributes: attributes)
            let coreTextLine = CTLineCreateWithAttributedString(attributed)
            context.textPosition = line.baseline
            CTLineDraw(coreTextLine, context)
        }
    }

    private func color(for role: SubtitleLineRole) -> CGColor {
        switch role {
        case .translation:
            CGColor(gray: 1, alpha: 1)
        case .source:
            CGColor(gray: 0.78, alpha: 1)
        case .historyTranslation:
            CGColor(gray: 0.68, alpha: 1)
        case .historySource:
            CGColor(gray: 0.54, alpha: 1)
        case .draft:
            CGColor(gray: 0.62, alpha: 1)
        case .status:
            CGColor(gray: 0.82, alpha: 1)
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
            positioned.append(Line(
                text: draft.text,
                role: draft.role,
                segmentID: draft.segmentID,
                fontSize: draft.fontSize,
                baseline: CGPoint(x: inset, y: baselineY)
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
