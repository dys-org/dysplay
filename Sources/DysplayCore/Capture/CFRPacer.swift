import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

public final class CFRPacer: @unchecked Sendable {
    public typealias FrameHandler = @Sendable (CVPixelBuffer, CMTime) -> Void

    private let queue = DispatchQueue(label: "com.dysplay.cfrpacer", qos: .userInteractive)
    private let dimensions: EncodedDimensions
    private let frameRate: Int
    private let origin: CMTime
    private let onFrame: FrameHandler

    private var pixelBufferPool: CVPixelBufferPool?
    private var transferSession: VTPixelTransferSession?
    private var timer: DispatchSourceTimer?
    private var latestBuffer: CVPixelBuffer?
    private var nextSlotIndex: Int64 = 0
    private var cutoffTime: CMTime?
    private var isStopped = false

    public init(
        dimensions: EncodedDimensions,
        frameRate: Int,
        origin: CMTime,
        onFrame: @escaping FrameHandler
    ) throws {
        self.dimensions = dimensions
        self.frameRate = max(1, frameRate)
        self.origin = origin
        self.onFrame = onFrame

        let poolAttributes: [String: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey as String: 12,
        ]
        let bufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: dimensions.width,
            kCVPixelBufferHeightKey as String: dimensions.height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]

        var pool: CVPixelBufferPool?
        let poolStatus = CVPixelBufferPoolCreate(
            kCFAllocatorDefault,
            poolAttributes as CFDictionary,
            bufferAttributes as CFDictionary,
            &pool
        )
        guard poolStatus == kCVReturnSuccess, let pool else {
            throw MP4WriterError.failedToStart("Failed to create pixel buffer pool (\(poolStatus)).")
        }
        self.pixelBufferPool = pool

        var session: VTPixelTransferSession?
        let sessionStatus = VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &session)
        guard sessionStatus == noErr, let session else {
            throw MP4WriterError.failedToStart("Failed to create VTPixelTransferSession (\(sessionStatus)).")
        }
        VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Letterbox)
        self.transferSession = session
    }

    public func updateFrame(_ sourceBuffer: CVPixelBuffer) {
        nonisolated(unsafe) let bufferRef = sourceBuffer
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            if let copied = self.copyToPool(bufferRef) {
                self.latestBuffer = copied
            }
        }
    }

    public func start(initialBuffer: CVPixelBuffer?) {
        nonisolated(unsafe) let bufferRef = initialBuffer
        queue.async { [weak self] in
            guard let self, !self.isStopped, self.timer == nil else { return }
            if let bufferRef, let copied = self.copyToPool(bufferRef) {
                self.latestBuffer = copied
            }

            let intervalNs = UInt64(1_000_000_000 / self.frameRate)
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: self.queue)
            timer.schedule(
                deadline: .now(),
                repeating: .nanoseconds(Int(intervalNs)),
                leeway: .milliseconds(2)
            )
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                var target = HostClock.now()
                if let cutoff = self.cutoffTime, CMTimeCompare(target, cutoff) > 0 {
                    target = cutoff
                }
                self.tick(upTo: target)
            }
            self.timer = timer
            timer.resume()
        }
    }

    public func setCutoff(_ endTime: CMTime) {
        queue.sync {
            cutoffTime = endTime
        }
    }

    public func stop(at endTime: CMTime) {
        queue.sync {
            guard !isStopped else { return }
            isStopped = true
            timer?.cancel()
            timer = nil
            let effectiveEnd = cutoffTime ?? endTime
            tick(upTo: effectiveEnd)
            latestBuffer = nil
            if let transferSession {
                VTPixelTransferSessionInvalidate(transferSession)
            }
            transferSession = nil
            pixelBufferPool = nil
        }
    }

    private func tick(upTo targetTime: CMTime) {
        guard let buffer = latestBuffer else { return }

        while true {
            let slotTime = CMTimeAdd(
                origin,
                CMTime(value: nextSlotIndex, timescale: CMTimeScale(frameRate))
            )
            if CMTimeCompare(slotTime, targetTime) > 0 {
                break
            }
            onFrame(buffer, slotTime)
            nextSlotIndex += 1
        }
    }

    private func copyToPool(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        guard let pool = pixelBufferPool, let transferSession else { return nil }
        var destination: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &destination) == kCVReturnSuccess,
              let destination else {
            return nil
        }

        let status = VTPixelTransferSessionTransferImage(transferSession, from: source, to: destination)
        guard status == noErr else { return nil }

        CVBufferSetAttachment(
            destination,
            kCVImageBufferColorPrimariesKey,
            kCVImageBufferColorPrimaries_ITU_R_709_2,
            .shouldPropagate
        )
        CVBufferSetAttachment(
            destination,
            kCVImageBufferTransferFunctionKey,
            kCVImageBufferTransferFunction_sRGB,
            .shouldPropagate
        )
        CVBufferSetAttachment(
            destination,
            kCVImageBufferYCbCrMatrixKey,
            kCVImageBufferYCbCrMatrix_ITU_R_709_2,
            .shouldPropagate
        )
        return destination
    }
}
