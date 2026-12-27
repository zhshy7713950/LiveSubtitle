import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
#if !TASK11_HOST_CHECK
import AVFoundation
#endif

struct PresentationSystemClock: MonotonicClock {
    func now() -> MonotonicInstant {
        MonotonicInstant(uptimeNanoseconds: DispatchTime.now().uptimeNanoseconds)
    }

    func sleep(until deadline: MonotonicInstant) async throws {
        let current = now().uptimeNanoseconds
        if deadline.uptimeNanoseconds > current {
            let difference = deadline.uptimeNanoseconds - current
            try await Task.sleep(for: .nanoseconds(Int64(min(difference, UInt64(Int64.max)))))
        }
        try Task.checkCancellation()
    }
}

enum SubtitleTimebaseAction {
    case start
    case none
}

struct SubtitleTimebaseState {
    private var needsStart = true

    mutating func nextEnqueueAction() -> SubtitleTimebaseAction {
        guard needsStart else { return .none }
        needsStart = false
        return .start
    }

    mutating func didFlush() {
        needsStart = true
    }
}

struct SubtitleFrame: Sendable {
    let layout: SubtitleLayout
    let pixelSize: CGSize
    let presentationTimeStamp: CMTime
    #if !TASK11_HOST_CHECK
    let sample: CMReadySampleBuffer<CMSampleBuffer.DynamicContent>
    #endif

    init(layout: SubtitleLayout, presentationTimeStamp: CMTime) throws {
        guard layout.size.width.isFinite, layout.size.height.isFinite,
              layout.size.width > 0, layout.size.height > 0 else { throw FailureCode.pipFailed }
        self.layout = layout
        let longSide = max(layout.size.width, layout.size.height)
        // AVKit can report a small window while animating or resizing it. Preserve the
        // layout aspect ratio and draw fresh glyphs into a bounded, higher-density frame.
        let pixelLongSide = min(max(longSide, 960), 1_280)
        pixelSize = CGSize(
            width: max(1, (layout.size.width / longSide * pixelLongSide).rounded()),
            height: max(1, (layout.size.height / longSide * pixelLongSide).rounded())
        )
        self.presentationTimeStamp = presentationTimeStamp
        #if !TASK11_HOST_CHECK
        sample = try Self.makeSample(layout: layout, pixelSize: pixelSize, presentationTimeStamp: presentationTimeStamp)
        #endif
    }

    #if !TASK11_HOST_CHECK
    private nonisolated static func makeSample(
        layout: SubtitleLayout,
        pixelSize: CGSize,
        presentationTimeStamp: CMTime
    ) throws -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent> {
        let width = Int(pixelSize.width)
        let height = Int(pixelSize.height)
        var pixel: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:]
        ]
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &pixel
        ) == kCVReturnSuccess, let pixel else {
            throw FailureCode.pipFailed
        }
        do {
            CVPixelBufferLockBaseAddress(pixel, [])
            defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
            guard let context = CGContext(
                data: CVPixelBufferGetBaseAddress(pixel),
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pixel),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) else {
                throw FailureCode.pipFailed
            }
            context.scaleBy(x: pixelSize.width / layout.size.width, y: pixelSize.height / layout.size.height)
            layout.draw(in: context)
        }
        var description: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixel,
            formatDescriptionOut: &description
        ) == noErr, let description else {
            throw FailureCode.pipFailed
        }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(RuntimePolicy.maximumRenderFPS)),
            presentationTimeStamp: presentationTimeStamp,
            decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixel,
            formatDescription: description,
            sampleTiming: &timing,
            sampleBufferOut: &sample
        ) == noErr, let sample else {
            throw FailureCode.pipFailed
        }
        return CMReadySampleBuffer(unsafeBuffer: sample)
    }
    #endif
}

protocol SubtitleFrameBuilding: Sendable {
    func make(
        input: SubtitleLayoutInput,
        size: CGSize,
        presentationTimeStamp: CMTime
    ) async throws -> SubtitleFrame

    func make(
        input: SubtitleLayoutInput,
        motion: SubtitleLayoutMotion?,
        size: CGSize,
        presentationTimeStamp: CMTime
    ) async throws -> SubtitleFrame
}

actor SubtitleFrameBuilder: SubtitleFrameBuilding {
    func make(
        input: SubtitleLayoutInput,
        size: CGSize,
        presentationTimeStamp: CMTime
    ) async throws -> SubtitleFrame {
        try SubtitleFrame(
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
        try SubtitleFrame(
            layout: SubtitleLayout(input: input, motion: motion, size: size),
            presentationTimeStamp: presentationTimeStamp
        )
    }
}

@MainActor
protocol SubtitleFrameOutput: AnyObject {
    func enqueue(_ frame: SubtitleFrame) throws
    func flush() async
}

#if !TASK11_HOST_CHECK
@MainActor
final class ReceiverSubtitleFrameOutput: SubtitleFrameOutput {
    private let synchronizer: AVSampleBufferRenderSynchronizer
    private let receiver: AVSampleBufferVideoRenderer.Receiver
    private var timebase = SubtitleTimebaseState()

    init(layer: AVSampleBufferDisplayLayer) {
        synchronizer = AVSampleBufferRenderSynchronizer()
        receiver = synchronizer.sampleBufferReceiver(adding: layer.sampleBufferRenderer)
        synchronizer.setRate(1, time: .zero)
    }

    func enqueue(_ frame: SubtitleFrame) throws {
        if timebase.nextEnqueueAction() == .start {
            synchronizer.setRate(1, time: .zero)
        }
        switch receiver.enqueueImmediately(frame.sample) {
        case .enqueued:
            return
        default:
            throw FailureCode.pipFailed
        }
    }

    func flush() async {
        await receiver.flush(removingDisplayedImage: true)
        synchronizer.setRate(0, time: .zero)
        timebase.didFlush()
    }
}
#endif

@MainActor
final class SubtitleRenderer: SubtitleRendering {
    private struct ActiveMotion {
        let from: SubtitleLayout
        var target: SubtitleLayoutInput
        let kind: SubtitleMotionKind
        let startUptime: UInt64
        let duration: UInt64
    }

    private struct RenderJob {
        let sessionID: UUID
        let input: SubtitleLayoutInput
        let size: CGSize
        let presentationTimeStamp: CMTime
        let motion: SubtitleLayoutMotion?
        let completesMotion: Bool
    }

    #if !TASK11_HOST_CHECK
    let displayLayer: AVSampleBufferDisplayLayer
    #endif

    private let output: any SubtitleFrameOutput
    private let clock: any MonotonicClock
    private let builder: any SubtitleFrameBuilding
    private var renderSize: CGSize
    private var activeSessionID: UUID?
    private var acceptedInput: SubtitleLayoutInput?
    private var renderedInput: SubtitleLayoutInput?
    private var activeMotion: ActiveMotion?
    private var lastEnqueuedLayout: SubtitleLayout?
    private var renderTask: Task<Void, Never>?
    private var clearTask: Task<Void, Never>?
    private var workID: UInt64 = 0
    private var isComputing = false
    private var lastRenderUptime: UInt64?
    private var ptsOrigin: UInt64?
    private var lastPTSTick: Int64?

    var onFailure: ((FailureCode) -> Void)?

    #if !TASK11_HOST_CHECK
    convenience init() {
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        self.init(output: ReceiverSubtitleFrameOutput(layer: layer), clock: PresentationSystemClock(), displayLayer: layer)
    }

    init(
        output: any SubtitleFrameOutput,
        clock: any MonotonicClock,
        builder: any SubtitleFrameBuilding = SubtitleFrameBuilder(),
        displayLayer: AVSampleBufferDisplayLayer = AVSampleBufferDisplayLayer(),
        renderSize: CGSize = CGSize(width: 960, height: 540)
    ) {
        self.output = output
        self.clock = clock
        self.builder = builder
        self.renderSize = renderSize
        self.displayLayer = displayLayer
    }
    #else
    init(
        output: any SubtitleFrameOutput,
        clock: any MonotonicClock,
        builder: any SubtitleFrameBuilding = SubtitleFrameBuilder(),
        renderSize: CGSize = CGSize(width: 960, height: 540)
    ) {
        self.output = output
        self.clock = clock
        self.builder = builder
        self.renderSize = renderSize
    }
    #endif

    func activate(sessionID: UUID) {
        guard activeSessionID != sessionID else { return }
        activeSessionID = sessionID
        clear()
    }

    /// Prime AVKit with a real in-memory frame before it can report PiP readiness.
    func prepareFirstFrame(sessionID: UUID) async throws {
        activate(sessionID: sessionID)
        if renderedInput != nil { return }
        let token = workID
        await clearTask?.value
        let input = SubtitleLayoutInput(waitingForAudio: ())
        let frame = try await builder.make(
            input: input,
            motion: nil,
            size: renderSize,
            presentationTimeStamp: nextPTS(now: clock.now().uptimeNanoseconds)
        )
        try Task.checkCancellation()
        guard activeSessionID == sessionID, workID == token else { throw CancellationError() }
        try output.enqueue(frame)
        acceptedInput = input
        renderedInput = input
        lastEnqueuedLayout = frame.layout
        lastRenderUptime = clock.now().uptimeNanoseconds
        scheduleNext()
    }

    func deactivate(sessionID: UUID) {
        guard activeSessionID == sessionID else { return }
        activeSessionID = nil
        clear()
    }

    func present(_ snapshot: SubtitleSnapshot) {
        guard activeSessionID == snapshot.identity.sessionID else { return }
        let input = SubtitleLayoutInput(snapshot: snapshot)
        guard input != acceptedInput else { return }
        let previousTarget = acceptedInput
        acceptedInput = input
        updateMotion(previousTarget: previousTarget, to: input)
        invalidateInFlightAndSchedule()
    }

    func updateRenderSize(_ size: CGSize) {
        guard size.width > 0, size.height > 0, size != renderSize else { return }
        renderSize = size
        activeMotion = nil
        guard acceptedInput != nil else { return }
        invalidateInFlightAndSchedule()
    }

    func clear() {
        workID &+= 1
        if !isComputing {
            renderTask?.cancel()
            renderTask = nil
        }
        acceptedInput = nil
        renderedInput = nil
        activeMotion = nil
        lastEnqueuedLayout = nil
        lastRenderUptime = nil
        ptsOrigin = nil
        lastPTSTick = nil
        let previousClear = clearTask
        clearTask = Task { [output] in
            await previousClear?.value
            await output.flush()
        }
    }

    func waitForClear() async {
        let clearTask = self.clearTask
        let renderTask = self.renderTask
        await clearTask?.value
        await renderTask?.value
    }

    private func updateMotion(
        previousTarget: SubtitleLayoutInput?,
        to input: SubtitleLayoutInput
    ) {
        if let active = activeMotion {
            if active.target.primarySignature == input.primarySignature {
                activeMotion?.target = input
                return
            }
            if active.startUptime == lastRenderUptime {
                activeMotion = nil
                return
            }
        } else if previousTarget != renderedInput {
            activeMotion = nil
            return
        }
        guard let previousTarget,
              let kind = motionKind(from: previousTarget, to: input),
              let fromLayout = lastEnqueuedLayout,
              fromLayout.size == renderSize else {
            activeMotion = nil
            return
        }
        let now = clock.now().uptimeNanoseconds
        let duration: UInt64 = kind == .historyOnly ? 420_000_000 : 1_500_000_000
        activeMotion = ActiveMotion(
            from: fromLayout,
            target: input,
            kind: kind,
            startUptime: now,
            duration: duration
        )
    }

    private func motionKind(
        from: SubtitleLayoutInput,
        to: SubtitleLayoutInput
    ) -> SubtitleMotionKind? {
        if from.primarySignature == to.primarySignature {
            return from.historySignatures == to.historySignatures ? nil : .historyOnly
        }
        guard let new = to.primarySignature else { return nil }
        guard let old = from.primarySignature else { return .confirmation }
        return old.segmentID == new.segmentID ? .revision : .confirmation
    }

    private func invalidateInFlightAndSchedule() {
        if isComputing {
            workID &+= 1
        } else {
            scheduleNext()
        }
    }

    private var needsStaticRender: Bool {
        guard let acceptedInput else { return false }
        return acceptedInput != renderedInput || lastEnqueuedLayout?.size != renderSize
    }

    private func scheduleNext() {
        guard !isComputing else { return }
        let now = clock.now().uptimeNanoseconds
        let interval = UInt64(1_000_000_000 / max(RuntimePolicy.maximumRenderFPS, 1))
        if activeMotion != nil || needsStaticRender {
            let deadline = lastRenderUptime.map { max(now, $0 &+ interval) } ?? now
            startTask(deadline: deadline)
        } else if renderedInput != nil, let lastRenderUptime {
            startTask(deadline: lastRenderUptime &+ 1_000_000_000)
        } else {
            renderTask?.cancel()
            renderTask = nil
        }
    }

    private func startTask(deadline: UInt64) {
        workID &+= 1
        let expectedWork = workID
        renderTask?.cancel()
        let clearTask = self.clearTask
        renderTask = Task { [clock, weak self] in
            if let clearTask { await clearTask.value }
            guard self?.workID == expectedWork else { return }
            do {
                try await clock.sleep(until: MonotonicInstant(uptimeNanoseconds: deadline))
            } catch {
                return
            }
            guard let self, self.workID == expectedWork, let job = self.makeJob() else { return }
            self.isComputing = true
            do {
                let frame = try await self.builder.make(
                    input: job.input,
                    motion: job.motion,
                    size: job.size,
                    presentationTimeStamp: job.presentationTimeStamp
                )
                self.finish(frame, job: job, workID: expectedWork)
            } catch {
                self.finishBuildFailure(error, workID: expectedWork)
            }
        }
    }

    private func makeJob() -> RenderJob? {
        guard let activeSessionID else { return nil }
        let now = clock.now().uptimeNanoseconds
        if let motion = activeMotion {
            let elapsed = now >= motion.startUptime ? now - motion.startUptime : 0
            let progress = motion.duration == 0
                ? 1
                : min(1, CGFloat(elapsed) / CGFloat(motion.duration))
            return RenderJob(
                sessionID: activeSessionID,
                input: motion.target,
                size: renderSize,
                presentationTimeStamp: nextPTS(now: now),
                motion: SubtitleLayoutMotion(
                    from: motion.from,
                    kind: motion.kind,
                    progress: progress
                ),
                completesMotion: progress >= 1
            )
        }
        guard let input = acceptedInput else { return nil }
        return RenderJob(
            sessionID: activeSessionID,
            input: input,
            size: renderSize,
            presentationTimeStamp: nextPTS(now: now),
            motion: nil,
            completesMotion: false
        )
    }

    private func finish(_ frame: SubtitleFrame, job: RenderJob, workID: UInt64) {
        isComputing = false
        guard self.workID == workID, activeSessionID == job.sessionID else {
            scheduleNext()
            return
        }
        do {
            try output.enqueue(frame)
            lastEnqueuedLayout = frame.layout
            lastRenderUptime = clock.now().uptimeNanoseconds
            if job.motion == nil {
                renderedInput = job.input
            } else if job.completesMotion {
                if activeMotion?.target == job.input {
                    activeMotion = nil
                }
                renderedInput = job.input
            }
            scheduleNext()
        } catch {
            let failure = error as? FailureCode ?? .pipFailed
            clear()
            onFailure?(failure)
        }
    }

    private func finishBuildFailure(_ error: any Error, workID: UInt64) {
        isComputing = false
        guard self.workID == workID else {
            scheduleNext()
            return
        }
        let failure = error as? FailureCode ?? .pipFailed
        clear()
        onFailure?(failure)
    }

    private func nextPTS(now: UInt64) -> CMTime {
        if ptsOrigin == nil { ptsOrigin = now }
        let elapsed = now >= (ptsOrigin ?? now) ? now - (ptsOrigin ?? now) : 0
        let candidate = Int64(clamping: elapsed)
        let next = max(candidate, (lastPTSTick ?? -1) &+ 1)
        lastPTSTick = next
        return CMTime(value: next, timescale: 1_000_000_000)
    }
}
