import Foundation
import OSLog

struct SubtitleFrameTiming: Equatable, Sendable {
    let kind: SubtitleMotionKind?
    let buildNanoseconds: UInt64
    let enqueueNanoseconds: UInt64
    let intervalNanoseconds: UInt64?
    let scheduledLagNanoseconds: UInt64
}

protocol SubtitleFrameTimingRecording: Sendable {
    func record(_ timing: SubtitleFrameTiming)
}

struct SubtitleFrameTimingNoOp: SubtitleFrameTimingRecording {
    func record(_ timing: SubtitleFrameTiming) {}
}

struct SubtitleFrameTimingSignposter: SubtitleFrameTimingRecording {
    private let signposter = OSSignposter(
        subsystem: "com.zhshy7713950.LiveSubtitle",
        category: "SubtitleFrameTiming"
    )
    private let consoleEnabled: Bool

    init(
        consoleEnabled: Bool = ProcessInfo.processInfo.arguments.contains("--frame-metrics")
    ) {
        self.consoleEnabled = consoleEnabled
    }

    func record(_ timing: SubtitleFrameTiming) {
        let kind = timing.kind?.timingLabel ?? "static"
        let interval = timing.intervalNanoseconds.map(String.init) ?? "none"
        let signpostID = signposter.makeSignpostID()
        signposter.emitEvent(
            "subtitle_frame",
            id: signpostID,
            "kind=\(kind, privacy: .public) build_us=\(timing.buildNanoseconds / 1_000, privacy: .public) enqueue_us=\(timing.enqueueNanoseconds / 1_000, privacy: .public) interval_us=\(interval, privacy: .public) lag_us=\(timing.scheduledLagNanoseconds / 1_000, privacy: .public)"
        )
        guard consoleEnabled else { return }
        let line = "SUBTITLE_FRAME_METRIC kind=\(kind) build_ns=\(timing.buildNanoseconds) enqueue_ns=\(timing.enqueueNanoseconds) interval_ns=\(interval) lag_ns=\(timing.scheduledLagNanoseconds)\n"
        FileHandle.standardOutput.write(Data(line.utf8))
    }
}

private extension SubtitleMotionKind {
    var timingLabel: String {
        switch self {
        case .confirmation: "confirmation"
        case .revision: "revision"
        case .historyOnly: "historyOnly"
        }
    }
}
