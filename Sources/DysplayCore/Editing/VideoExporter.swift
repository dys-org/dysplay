import AVFoundation
import VideoToolbox

public enum VideoExportError: LocalizedError {
    case emptyEdit
    case missingTrack(AVMediaType)
    case invalidDuration
    case durationMismatch(expected: Int64, actual: Int64)
    case missingOrEmptyFile
    case unplayable
    case encodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyEdit: "No playable range remains after editing."
        case .missingTrack(let type): "Missing required \(type.rawValue) track."
        case .invalidDuration: "Invalid video duration."
        case .durationMismatch(let expected, let actual): "Expected \(expected) ms of media, found \(actual) ms."
        case .missingOrEmptyFile: "Exported file is missing or empty."
        case .unplayable: "The exported video cannot be played."
        case .encodingFailed(let message): "Video encoding failed: \(message)"
        }
    }
}

public enum VideoExporter {
    public enum Mode: Sendable {
        case passthrough
        case compatibilityReencode
    }

    public static func validateExportedVideo(
        at url: URL, expectedDurationMs: Int64, expectAudio: Bool, toleranceMs: Int64 = 500
    ) async throws {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? 0) > 0 else {
            throw VideoExportError.missingOrEmptyFile
        }
        let asset = AVURLAsset(url: url)
        guard try await asset.load(.isPlayable) else { throw VideoExportError.unplayable }
        guard try await !asset.loadTracks(withMediaType: .video).isEmpty else {
            throw VideoExportError.missingTrack(.video)
        }
        if expectAudio, try await asset.loadTracks(withMediaType: .audio).isEmpty {
            throw VideoExportError.missingTrack(.audio)
        }
        let duration = try await asset.load(.duration)
        guard duration.isNumeric, duration > .zero, expectedDurationMs > 0 else { throw VideoExportError.invalidDuration }
        let actual = duration.convertScale(1_000, method: .roundHalfAwayFromZero).value
        guard abs(actual - expectedDurationMs) <= toleranceMs else {
            throw VideoExportError.durationMismatch(expected: expectedDurationMs, actual: actual)
        }
    }

    @discardableResult
    public static func export(
        _ edit: EditedComposition, to url: URL, preset: QualityPreset, mode: Mode = .passthrough
    ) async throws -> Mode {
        try Task.checkCancellation()
        guard !FileManager.default.fileExists(atPath: url.path) else { throw MP4WriterError.destinationAlreadyExists(url) }
        let asset = edit.composition
        let audio = try await asset.loadTracks(withMediaType: .audio)
        if mode == .passthrough, audio.count <= 1,
           let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough),
           session.supportedFileTypes.contains(.mp4) {
            session.shouldOptimizeForNetworkUse = true
            let candidate = url.deletingLastPathComponent().appendingPathComponent("\(UUID()).mp4")
            defer { try? FileManager.default.removeItem(at: candidate) }
            do {
                try await session.export(to: candidate, as: .mp4)
                try await validateExportedVideo(
                    at: candidate, expectedDurationMs: edit.expectedDurationMs, expectAudio: edit.hasAudio
                )
                try Task.checkCancellation()
                try FileManager.default.moveItem(at: candidate, to: url)
                return .passthrough
            } catch {
                try Task.checkCancellation()
                if FileManager.default.fileExists(atPath: url.path) { throw error }
            }
        }
        do {
            try await reencode(asset, audio: audio, duration: edit.expectedDuration, to: url, preset: preset)
            try await validateExportedVideo(
                at: url, expectedDurationMs: edit.expectedDurationMs, expectAudio: edit.hasAudio, toleranceMs: 100
            )
            return .compatibilityReencode
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private static func reencode(
        _ asset: AVAsset, audio: [AVAssetTrack], duration: CMTime, to url: URL, preset: QualityPreset
    ) async throws {
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoExportError.missingTrack(.video)
        }
        let size = try await video.load(.naturalSize)
        let dimensions = try EncodedDimensions.resolved(sourceWidth: Int(size.width), sourceHeight: Int(size.height), preset: preset)
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let videoOutput = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        guard let videoSettings = selectVideoSettings(writer: writer, dimensions: dimensions, preset: preset) else {
            throw MP4WriterError.unsupportedVideoSettings
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.transform = try await video.load(.preferredTransform)
        let videoPipe = try Pipe.connect(reader, videoOutput, writer, videoInput)
        var audioPipe: Pipe?
        if !audio.isEmpty {
            let output = AVAssetReaderAudioMixOutput(audioTracks: audio, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: preset.audioSampleRate,
                AVNumberOfChannelsKey: preset.audioChannelCount,
            ])
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: preset.audioSampleRate,
                AVNumberOfChannelsKey: preset.audioChannelCount,
                AVEncoderBitRateKey: preset.audioBitRate,
            ]
            guard writer.canApply(outputSettings: audioSettings, forMediaType: .audio) else {
                throw MP4WriterError.unsupportedAudioSettings
            }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            audioPipe = try Pipe.connect(reader, output, writer, input)
        }
        try reader.start()
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        do {
            async let sound: Void? = audioPipe?.transfer()
            try await videoPipe.transfer()
            try await sound
            try Task.checkCancellation()
            if reader.status == .failed {
                throw VideoExportError.encodingFailed(reader.error?.localizedDescription ?? "Reader failed.")
            }
            writer.endSession(atSourceTime: duration)
            await writer.finishWriting()
            guard writer.status == .completed else {
                throw VideoExportError.encodingFailed(writer.error?.localizedDescription ?? "Writer did not finish.")
            }
        } catch {
            reader.cancelReading()
            writer.cancelWriting()
            throw error
        }
    }

    private static func selectVideoSettings(
        writer: AVAssetWriter, dimensions: EncodedDimensions, preset: QualityPreset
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
        ]
        switch preset {
        case .standard:
            fullCompression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        case .compact:
            fullCompression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main_AutoLevel as String
        }
        let primary: [String: Any] = [
            AVVideoCodecKey: preset.videoCodecType,
            AVVideoWidthKey: dimensions.width,
            AVVideoHeightKey: dimensions.height,
            AVVideoEncoderSpecificationKey: [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String: true],
            AVVideoColorPropertiesKey: colorProperties,
            AVVideoCompressionPropertiesKey: fullCompression,
        ]
        if writer.canApply(outputSettings: primary, forMediaType: .video) { return primary }
        let fallback: [String: Any] = [
            AVVideoCodecKey: preset.videoCodecType,
            AVVideoWidthKey: dimensions.width,
            AVVideoHeightKey: dimensions.height,
            AVVideoColorPropertiesKey: colorProperties,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoMaxKeyFrameIntervalKey: preset.keyFrameIntervalFrames,
                AVVideoAllowFrameReorderingKey: preset.allowFrameReordering,
            ],
        ]
        return writer.canApply(outputSettings: fallback, forMediaType: .video) ? fallback : nil
    }

    private struct Pipe {
        let provider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
        let receiver: AVAssetWriterInput.SampleBufferReceiver

        static func connect(
            _ reader: AVAssetReader, _ output: AVAssetReaderOutput, _ writer: AVAssetWriter, _ input: AVAssetWriterInput
        ) throws -> sending Pipe {
            guard reader.canAdd(output), writer.canAdd(input) else {
                throw VideoExportError.encodingFailed("Cannot connect media tracks.")
            }
            return Pipe(provider: reader.outputProvider(for: output), receiver: writer.inputReceiver(for: input))
        }

        func transfer() async throws {
            defer { receiver.finish() }
            while let sample = try await provider.next() {
                try Task.checkCancellation()
                try await receiver.append(sample)
            }
        }
    }
}
