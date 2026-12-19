import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import ScreenCaptureKit

public struct CaptureConfiguration: @unchecked Sendable {
    public let target: SelectedCaptureTarget
    public let outputDirectory: URL
    public let baseName: String
    public let preset: QualityPreset
    public let resolution: OutputResolution
    public let microphoneDeviceID: String?
    public let includesSystemAudio: Bool
    public let locale: Locale
    public let store: AppSupportStore
    public let overlayGeometry: OverlayGeometry?
    public let frameProcessorFactory: (@Sendable (EncodedDimensions) throws -> (@Sendable (CVPixelBuffer, CMTime) -> CVPixelBuffer))?
    public let onMicLevel: AudioMixer.MicLevelHandler?

    public init(
        target: SelectedCaptureTarget,
        outputDirectory: URL,
        baseName: String = OutputPaths.defaultBaseName(),
        preset: QualityPreset = .standard,
        resolution: OutputResolution = .native,
        microphoneDeviceID: String? = nil,
        includesSystemAudio: Bool = false,
        locale: Locale = .current,
        store: AppSupportStore = AppSupportStore(),
        overlayGeometry: OverlayGeometry? = nil,
        frameProcessorFactory: (@Sendable (EncodedDimensions) throws -> (@Sendable (CVPixelBuffer, CMTime) -> CVPixelBuffer))? = nil,
        onMicLevel: AudioMixer.MicLevelHandler? = nil
    ) {
        self.target = target
        self.outputDirectory = outputDirectory
        self.baseName = baseName
        self.preset = preset
        self.resolution = resolution
        self.microphoneDeviceID = microphoneDeviceID
        self.includesSystemAudio = includesSystemAudio
        self.locale = locale
        self.store = store
        self.overlayGeometry = overlayGeometry
        self.frameProcessorFactory = frameProcessorFactory
        self.onMicLevel = onMicLevel
    }
}

public struct CaptureResult: Sendable {
    public let record: RecordingRecord
    public let transcript: TranscriptDocument
    public let writerStats: MP4WriterStats
    public let transcriptionWarning: String?
}

public enum CaptureSessionError: Error, LocalizedError, Sendable {
    case alreadyRunning
    case notRunning
    case firstFrameTimedOut
    case streamStopped(String)

    public var errorDescription: String? {
        switch self {
        case .alreadyRunning:
            "A recording session is already running."
        case .notRunning:
            "No recording session is currently running."
        case .firstFrameTimedOut:
            "No screen frames arrived within 5 seconds. Make sure the selected window is not minimized or hidden."
        case let .streamStopped(message):
            "Capture stream stopped unexpectedly: \(message)"
        }
    }
}

public final class CaptureSession: @unchecked Sendable {
    private let configuration: CaptureConfiguration
    private let videoQueue = DispatchQueue(label: "com.dysplay.capture.video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "com.dysplay.capture.audio", qos: .userInteractive)
    private let stateLock = NSLock()

    private var stream: SCStream?
    private var delegateProxy: StreamDelegateProxy?
    private var writer: MP4Writer?
    private var pacer: CFRPacer?
    private var audioMixer: AudioMixer?
    private var transcriber: LiveTranscriber?

    private var outputPaths: OutputPaths?
    private var dimensions: EncodedDimensions?
    private var origin: CMTime = .invalid
    private var createdAt = Date()
    private var isRunning = false
    private var transcriptionAvailable = false
    private var transcriptionWarning: String?

    public var onStreamError: (@Sendable (Error) -> Void)?

    public init(configuration: CaptureConfiguration) {
        self.configuration = configuration
    }

    public func start() async throws -> OutputPaths {
        let alreadyActive = stateLock.withLock { () -> Bool in
            if isRunning { return true }
            isRunning = true
            return false
        }
        guard !alreadyActive else {
            throw CaptureSessionError.alreadyRunning
        }

        do {
            try FileManager.default.createDirectory(
                at: configuration.outputDirectory,
                withIntermediateDirectories: true
            )
            let dims = try EncodedDimensions.resolved(
                sourceWidth: configuration.target.pixelWidth,
                sourceHeight: configuration.target.pixelHeight,
                preset: configuration.preset,
                resolution: configuration.resolution
            )

            let liveTranscriber = LiveTranscriber(locale: configuration.locale)
            stateLock.withLock {
                self.transcriber = liveTranscriber
            }
            do {
                try await liveTranscriber.start()
                stateLock.withLock {
                    self.transcriptionAvailable = true
                    self.transcriptionWarning = nil
                }
            } catch {
                stateLock.withLock {
                    self.transcriptionAvailable = false
                    self.transcriptionWarning = error.localizedDescription
                }
            }

            let streamConfig = SCStreamConfiguration()
            streamConfig.width = dims.width
            streamConfig.height = dims.height
            streamConfig.minimumFrameInterval = CMTime(
                value: 1,
                timescale: CMTimeScale(configuration.preset.frameRate)
            )
            streamConfig.pixelFormat = kCVPixelFormatType_32BGRA
            streamConfig.queueDepth = 8
            streamConfig.showsCursor = true
            streamConfig.captureResolution = .best
            streamConfig.scalesToFit = true
            streamConfig.preservesAspectRatio = true
            streamConfig.colorSpaceName = CGColorSpace.sRGB
            streamConfig.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
            streamConfig.capturesAudio = configuration.includesSystemAudio
            streamConfig.excludesCurrentProcessAudio = true
            streamConfig.sampleRate = Int(configuration.preset.audioSampleRate)
            streamConfig.channelCount = configuration.preset.audioChannelCount
            streamConfig.captureMicrophone = true
            streamConfig.microphoneCaptureDeviceID = configuration.microphoneDeviceID

            let proxy = StreamDelegateProxy()
            let stream = SCStream(
                filter: configuration.target.filter,
                configuration: streamConfig,
                delegate: proxy
            )
            stateLock.withLock {
                self.stream = stream
                self.delegateProxy = proxy
            }
            try stream.addStreamOutput(proxy, type: .screen, sampleHandlerQueue: videoQueue)
            try stream.addStreamOutput(proxy, type: .microphone, sampleHandlerQueue: audioQueue)
            if configuration.includesSystemAudio {
                try stream.addStreamOutput(proxy, type: .audio, sampleHandlerQueue: audioQueue)
            }

            let firstFrameBox = FirstFrameWaiter()
            proxy.setVideoHandler { [weak self] sampleBuffer in
                guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
                if !firstFrameBox.deliver(imageBuffer) {
                    let activePacer = self?.stateLock.withLock { self?.pacer }
                    activePacer?.updateFrame(imageBuffer)
                }
            }
            proxy.setStreamErrorHandler { [weak self] error in
                firstFrameBox.fail(error)
                self?.onStreamError?(error)
            }

            try await stream.startCapture()

            let firstFrame = try await firstFrameBox.wait(timeoutSeconds: 5.0).buffer
            let paths = OutputPaths.unique(
                in: configuration.outputDirectory,
                baseName: configuration.baseName
            )
            let startOrigin = CMTimeAdd(
                HostClock.now(),
                CMTime(seconds: 0.25, preferredTimescale: 1_000)
            )

            let mp4Writer = try MP4Writer(
                outputURL: paths.videoURL,
                dimensions: dims,
                preset: configuration.preset,
                origin: startOrigin
            )

            let frameProcessor = try configuration.frameProcessorFactory?(dims)
            let cfrPacer = try CFRPacer(
                dimensions: dims,
                frameRate: configuration.preset.frameRate,
                origin: startOrigin
            ) { buffer, pts in
                let outputBuffer = frameProcessor?(buffer, pts) ?? buffer
                mp4Writer.appendVideo(outputBuffer, presentationTime: pts)
            }

            let canTranscribe = stateLock.withLock { transcriptionAvailable }
            let micHandler: AudioMixer.MicPCMHandler? = canTranscribe
                ? { @Sendable pcmBuffer in
                    liveTranscriber.enqueueAudio(pcmBuffer)
                }
                : nil

            let mixer = try AudioMixer(
                origin: startOrigin,
                includesSystemAudio: configuration.includesSystemAudio,
                onMixedAudio: { sampleBuffer in
                    mp4Writer.appendAudio(sampleBuffer)
                },
                onMicPCM: micHandler,
                onMicLevel: configuration.onMicLevel
            )

            proxy.setAudioHandlers(
                microphone: { sampleBuffer in
                    mixer.ingestMicrophone(sampleBuffer)
                },
                systemAudio: { sampleBuffer in
                    mixer.ingestSystemAudio(sampleBuffer)
                }
            )

            stateLock.withLock {
                self.writer = mp4Writer
                self.pacer = cfrPacer
                self.audioMixer = mixer
                self.outputPaths = paths
                self.dimensions = dims
                self.origin = startOrigin
                self.createdAt = Date()
            }

            mixer.start()
            cfrPacer.start(initialBuffer: firstFrame)
            return paths
        } catch {
            await cleanupAfterFailedStart()
            throw error
        }
    }

    public func stop() async throws -> CaptureResult {
        let snapshot = stateLock.withLock {
            (
                running: isRunning,
                stream: stream,
                writer: writer,
                pacer: pacer,
                mixer: audioMixer,
                transcriber: transcriber,
                paths: outputPaths,
                dims: dimensions,
                origin: origin,
                createdAt: createdAt,
                transcriptionWarning: transcriptionWarning
            )
        }

        guard snapshot.running,
              let writer = snapshot.writer,
              let pacer = snapshot.pacer,
              let mixer = snapshot.mixer,
              let paths = snapshot.paths,
              let dims = snapshot.dims else {
            throw CaptureSessionError.notRunning
        }

        defer {
            stateLock.withLock {
                self.isRunning = false
                self.stream = nil
                self.delegateProxy = nil
                self.writer = nil
                self.pacer = nil
                self.audioMixer = nil
                self.transcriber = nil
            }
        }

        let endTime = HostClock.now()
        pacer.setCutoff(endTime)
        mixer.setCutoff(endTime)
        try? await Task.sleep(for: .milliseconds(150))

        pacer.stop(at: endTime)
        mixer.stop(at: endTime)

        if let stream = snapshot.stream {
            try? await stream.stopCapture()
        }

        let durationSeconds = max(0, CMTimeSubtract(endTime, snapshot.origin).seconds)
        let durationMs = Int64((durationSeconds * 1_000).rounded())

        async let writerStatsTask = writer.finish(endTime: endTime)
        async let transcriptTask: TranscriptDocument = {
            if let transcriber = snapshot.transcriber {
                return await transcriber.finish(originalDurationMs: durationMs)
            }
            return TranscriptDocument(
                localeIdentifier: configuration.locale.identifier,
                originalDurationMs: durationMs
            )
        }()

        let writerStats = try await writerStatsTask
        let transcript = await transcriptTask

        let plainText = SubtitleWriter.formatPlainText(transcript)
        let srtText = SubtitleWriter.formatSRT(transcript)
        try plainText.write(to: paths.transcriptTextURL, atomically: true, encoding: .utf8)
        try srtText.write(to: paths.subtitlesURL, atomically: true, encoding: .utf8)

        let record = RecordingRecord(
            title: paths.baseName,
            createdAt: snapshot.createdAt,
            updatedAt: Date(),
            outputDirectoryPath: paths.directory.path,
            baseFilename: paths.baseName,
            durationMs: durationMs,
            width: dims.width,
            height: dims.height,
            preset: configuration.preset,
            captureTarget: configuration.target.targetKind,
            includesSystemAudio: configuration.includesSystemAudio,
            includesWebcam: configuration.frameProcessorFactory != nil,
            overlayGeometry: configuration.overlayGeometry
        )

        try configuration.store.saveRecord(record)
        try configuration.store.saveOriginalTranscript(transcript, for: record.id)

        return CaptureResult(
            record: record,
            transcript: transcript,
            writerStats: writerStats,
            transcriptionWarning: snapshot.transcriptionWarning
        )
    }

    private func cleanupAfterFailedStart() async {
        let resources = stateLock.withLock { () -> (SCStream?, LiveTranscriber?) in
            let s = stream
            let t = transcriber
            isRunning = false
            stream = nil
            delegateProxy = nil
            writer = nil
            pacer = nil
            audioMixer = nil
            transcriber = nil
            return (s, t)
        }
        if let stream = resources.0 {
            try? await stream.stopCapture()
        }
        if let transcriber = resources.1 {
            await transcriber.cancel()
        }
    }
}

private final class StreamDelegateProxy: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var onVideo: (@Sendable (CMSampleBuffer) -> Void)?
    private var onMicrophone: (@Sendable (CMSampleBuffer) -> Void)?
    private var onSystemAudio: (@Sendable (CMSampleBuffer) -> Void)?
    private var onStreamError: (@Sendable (Error) -> Void)?

    func setVideoHandler(_ handler: @escaping @Sendable (CMSampleBuffer) -> Void) {
        lock.withLock { onVideo = handler }
    }

    func setStreamErrorHandler(_ handler: @escaping @Sendable (Error) -> Void) {
        lock.withLock { onStreamError = handler }
    }

    func setAudioHandlers(
        microphone: @escaping @Sendable (CMSampleBuffer) -> Void,
        systemAudio: @escaping @Sendable (CMSampleBuffer) -> Void
    ) {
        lock.withLock {
            onMicrophone = microphone
            onSystemAudio = systemAudio
        }
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard CMSampleBufferIsValid(sampleBuffer) else { return }

        switch type {
        case .screen:
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
                sampleBuffer,
                createIfNecessary: false
            ) as? [[SCStreamFrameInfo: Any]],
                  let statusRaw = attachments.first?[.status] as? Int,
                  let status = SCFrameStatus(rawValue: statusRaw),
                  status == .complete else {
                return
            }
            let handler = lock.withLock { onVideo }
            handler?(sampleBuffer)
        case .microphone:
            let handler = lock.withLock { onMicrophone }
            handler?(sampleBuffer)
        case .audio:
            let handler = lock.withLock { onSystemAudio }
            handler?(sampleBuffer)
        @unknown default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let handler = lock.withLock { onStreamError }
        handler?(error)
    }
}

private struct SendablePixelBuffer: @unchecked Sendable {
    let buffer: CVPixelBuffer
}

private final class FirstFrameWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var captured: SendablePixelBuffer?
    private var failedError: Error?
    private var continuation: CheckedContinuation<SendablePixelBuffer, Error>?
    private var delivered = false

    func deliver(_ buffer: CVPixelBuffer) -> Bool {
        let wrapped = SendablePixelBuffer(buffer: buffer)
        let (cont, isFirst): (CheckedContinuation<SendablePixelBuffer, Error>?, Bool) = lock.withLock {
            if delivered { return (nil, false) }
            delivered = true
            if let continuation {
                self.continuation = nil
                return (continuation, true)
            }
            captured = wrapped
            return (nil, true)
        }
        cont?.resume(returning: wrapped)
        return isFirst
    }

    func fail(_ error: Error) {
        let cont: CheckedContinuation<SendablePixelBuffer, Error>? = lock.withLock {
            if delivered { return nil }
            delivered = true
            if let continuation {
                self.continuation = nil
                return continuation
            }
            failedError = error
            return nil
        }
        cont?.resume(throwing: error)
    }

    func wait(timeoutSeconds: Double) async throws -> SendablePixelBuffer {
        try await withCheckedThrowingContinuation { continuation in
            let immediate: Result<SendablePixelBuffer, Error>? = lock.withLock {
                if let captured {
                    self.captured = nil
                    return .success(captured)
                }
                if let failedError {
                    return .failure(failedError)
                }
                self.continuation = continuation
                return nil
            }
            if let immediate {
                continuation.resume(with: immediate)
                return
            }

            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeoutSeconds) { [weak self] in
                guard let self else { return }
                let timedOutCont: CheckedContinuation<SendablePixelBuffer, Error>? = self.lock.withLock {
                    guard !self.delivered, let cont = self.continuation else { return nil }
                    self.delivered = true
                    self.continuation = nil
                    return cont
                }
                timedOutCont?.resume(throwing: CaptureSessionError.firstFrameTimedOut)
            }
        }
    }
}
