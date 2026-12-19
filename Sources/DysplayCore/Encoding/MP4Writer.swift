import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

public enum MP4WriterError: Error, LocalizedError, Sendable {
    case invalidDimensions(width: Int, height: Int)
    case destinationAlreadyExists(URL)
    case unsupportedVideoSettings
    case unsupportedAudioSettings
    case failedToStart(String)
    case finishFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidDimensions(width, height):
            "Invalid recording dimensions: \(width)x\(height)."
        case let .destinationAlreadyExists(url):
            "Destination file already exists: \(url.lastPathComponent)."
        case .unsupportedVideoSettings:
            "Hardware encoder rejected the video output settings."
        case .unsupportedAudioSettings:
            "Audio encoder rejected the AAC output settings."
        case let .failedToStart(message):
            "Failed to start MP4 writer: \(message)"
        case let .finishFailed(message):
            "Failed to finalize MP4 file: \(message)"
        }
    }
}

public struct EncodedDimensions: Equatable, Hashable, Sendable {
    public let width: Int
    public let height: Int

    public static func resolved(
        sourceWidth: Int,
        sourceHeight: Int,
        preset: QualityPreset,
        resolution: OutputResolution = .native
    ) throws -> EncodedDimensions {
        guard sourceWidth >= 2, sourceHeight >= 2 else {
            throw MP4WriterError.invalidDimensions(width: sourceWidth, height: sourceHeight)
        }

        var maxWidth: Double
        var maxHeight: Double
        var maxPixels: Double
        switch preset {
        case .standard:
            maxWidth = 4096
            maxHeight = 2304
            maxPixels = 4096 * 2304
        case .compact:
            maxWidth = 8192
            maxHeight = 4320
            maxPixels = 8192 * 4320
        }

        if let cap = resolution.maxBounds {
            maxWidth = min(maxWidth, cap.width)
            maxHeight = min(maxHeight, cap.height)
            maxPixels = min(maxPixels, cap.width * cap.height)
        }

        let w = Double(sourceWidth)
        let h = Double(sourceHeight)
        let scale = min(
            1.0,
            maxWidth / w,
            maxHeight / h,
            sqrt(maxPixels / (w * h))
        )

        let evenWidth = max(2, Int((w * scale).rounded(.down)) & ~1)
        let evenHeight = max(2, Int((h * scale).rounded(.down)) & ~1)
        return EncodedDimensions(width: evenWidth, height: evenHeight)
    }
}

public struct MP4WriterStats: Equatable, Sendable {
    public var videoFramesWritten: Int = 0
    public var videoFramesDropped: Int = 0
    public var audioBuffersWritten: Int = 0
    public var audioBuffersDropped: Int = 0
}

public final class MP4Writer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.dysplay.mp4writer", qos: .userInitiated)
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor
    private let audioInput: AVAssetWriterInput
    private let origin: CMTime

    private var sessionStarted = false
    private var isFinished = false
    private var lastVideoPTS: CMTime = .invalid
    private var lastAudioPTS: CMTime = .invalid
    private var stats = MP4WriterStats()

    public let outputURL: URL
    public let dimensions: EncodedDimensions
    public let preset: QualityPreset

    public init(
        outputURL: URL,
        dimensions: EncodedDimensions,
        preset: QualityPreset,
        origin: CMTime
    ) throws {
        self.outputURL = outputURL
        self.dimensions = dimensions
        self.preset = preset
        self.origin = origin

        if FileManager.default.fileExists(atPath: outputURL.path) {
            throw MP4WriterError.destinationAlreadyExists(outputURL)
        }

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        guard let videoSettings = Self.selectVideoSettings(
            writer: writer,
            dimensions: dimensions,
            preset: preset
        ) else {
            throw MP4WriterError.unsupportedVideoSettings
        }

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: preset.audioSampleRate,
            AVNumberOfChannelsKey: preset.audioChannelCount,
            AVEncoderBitRateKey: preset.audioBitRate,
        ]
        guard writer.canApply(outputSettings: audioSettings, forMediaType: .audio) else {
            throw MP4WriterError.unsupportedAudioSettings
        }

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true

        let sourcePixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: dimensions.width,
            kCVPixelBufferHeightKey as String: dimensions.height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: sourcePixelBufferAttributes
        )

        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        audioInput.expectsMediaDataInRealTime = true

        guard writer.canAdd(videoInput), writer.canAdd(audioInput) else {
            throw MP4WriterError.failedToStart("Unable to attach video/audio inputs.")
        }
        writer.add(videoInput)
        writer.add(audioInput)

        guard writer.startWriting() else {
            throw MP4WriterError.failedToStart(writer.error?.localizedDescription ?? "Unknown writer error")
        }

        self.writer = writer
        self.videoInput = videoInput
        self.pixelBufferAdaptor = adaptor
        self.audioInput = audioInput
    }

    public func appendVideo(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        queue.sync {
            guard !isFinished, writer.status == .writing else { return }
            guard presentationTime.isNumeric, CMTimeCompare(presentationTime, origin) >= 0 else { return }
            if lastVideoPTS.isValid, CMTimeCompare(presentationTime, lastVideoPTS) <= 0 {
                stats.videoFramesDropped += 1
                return
            }

            ensureSessionStarted()
            guard videoInput.isReadyForMoreMediaData else {
                stats.videoFramesDropped += 1
                return
            }

            if pixelBufferAdaptor.append(pixelBuffer, withPresentationTime: presentationTime) {
                lastVideoPTS = presentationTime
                stats.videoFramesWritten += 1
            } else {
                stats.videoFramesDropped += 1
            }
        }
    }

    public func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        queue.sync {
            guard !isFinished, writer.status == .writing else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard pts.isNumeric, CMTimeCompare(pts, origin) >= 0 else { return }
            if lastAudioPTS.isValid, CMTimeCompare(pts, lastAudioPTS) <= 0 {
                stats.audioBuffersDropped += 1
                return
            }

            ensureSessionStarted()
            guard audioInput.isReadyForMoreMediaData else {
                stats.audioBuffersDropped += 1
                return
            }

            if audioInput.append(sampleBuffer) {
                lastAudioPTS = pts
                stats.audioBuffersWritten += 1
            } else {
                stats.audioBuffersDropped += 1
            }
        }
    }

    public func finish(endTime: CMTime) async throws -> MP4WriterStats {
        let shouldFinish: Bool = queue.sync {
            if isFinished { return false }
            isFinished = true
            ensureSessionStarted()
            let effectiveEnd = CMTimeCompare(endTime, origin) > 0 ? endTime : origin
            videoInput.markAsFinished()
            audioInput.markAsFinished()
            writer.endSession(atSourceTime: effectiveEnd)
            return true
        }

        if shouldFinish {
            await withCheckedContinuation { continuation in
                writer.finishWriting {
                    continuation.resume()
                }
            }
        }

        if writer.status != .completed {
            throw MP4WriterError.finishFailed(writer.error?.localizedDescription ?? "Writer ended with status \(writer.status.rawValue)")
        }

        return queue.sync { stats }
    }

    private func ensureSessionStarted() {
        guard !sessionStarted else { return }
        writer.startSession(atSourceTime: origin)
        sessionStarted = true
    }

    private static func selectVideoSettings(
        writer: AVAssetWriter,
        dimensions: EncodedDimensions,
        preset: QualityPreset
    ) -> [String: Any]? {
        let colorProperties: [String: Any] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]

        let bitRate = preset.targetBitRate(width: dimensions.width, height: dimensions.height)
        var fullCompression: [String: Any] = [
            AVVideoAverageBitRateKey: bitRate,
            AVVideoMaxKeyFrameIntervalKey: preset.keyFrameIntervalFrames,
            AVVideoMaxKeyFrameIntervalDurationKey: preset.keyFrameIntervalSeconds,
            AVVideoAllowFrameReorderingKey: preset.allowFrameReordering,
            AVVideoExpectedSourceFrameRateKey: preset.frameRate,
            kVTCompressionPropertyKey_RealTime as String: false,
            kVTCompressionPropertyKey_DataRateLimits as String: [Int(Double(bitRate) * 1.5 / 8.0), 1],
        ]

        switch preset {
        case .standard:
            fullCompression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        case .compact:
            fullCompression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main_AutoLevel as String
        }

        let primarySettings: [String: Any] = [
            AVVideoCodecKey: preset.videoCodecType,
            AVVideoWidthKey: dimensions.width,
            AVVideoHeightKey: dimensions.height,
            AVVideoColorPropertiesKey: colorProperties,
            AVVideoCompressionPropertiesKey: fullCompression,
        ]

        if writer.canApply(outputSettings: primarySettings, forMediaType: .video) {
            return primarySettings
        }

        let minimalCompression: [String: Any] = [
            AVVideoAverageBitRateKey: bitRate,
            AVVideoMaxKeyFrameIntervalKey: preset.keyFrameIntervalFrames,
            AVVideoAllowFrameReorderingKey: preset.allowFrameReordering,
        ]
        let fallbackSettings: [String: Any] = [
            AVVideoCodecKey: preset.videoCodecType,
            AVVideoWidthKey: dimensions.width,
            AVVideoHeightKey: dimensions.height,
            AVVideoColorPropertiesKey: colorProperties,
            AVVideoCompressionPropertiesKey: minimalCompression,
        ]
        return writer.canApply(outputSettings: fallbackSettings, forMediaType: .video) ? fallbackSettings : nil
    }
}
