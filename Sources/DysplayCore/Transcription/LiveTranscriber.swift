import AVFoundation
import CoreMedia
import Foundation
import Speech

public enum LiveTranscriberError: Error, LocalizedError, Sendable {
    case speechTranscriberUnavailable
    case unsupportedLocale(String)
    case audioFormatUnavailable

    public var errorDescription: String? {
        switch self {
        case .speechTranscriberUnavailable:
            "On-device SpeechTranscriber is unavailable on this Mac."
        case let .unsupportedLocale(identifier):
            "Locale \(identifier) is not supported by SpeechTranscriber."
        case .audioFormatUnavailable:
            "Could not determine a compatible audio format for SpeechAnalyzer."
        }
    }
}

public actor LiveTranscriber {
    private let requestedLocale: Locale
    private var resolvedLocale: Locale
    private var analyzer: SpeechAnalyzer?
    private let inputPipeline = AnalyzerAudioPipeline()
    private var resultsTask: Task<([TimedWord], [TranscriptSegment]), Never>?
    private var isRunning = false

    public init(locale: Locale = .current) {
        self.requestedLocale = locale
        self.resolvedLocale = locale
    }

    public func start() async throws {
        guard !isRunning else { return }
        guard SpeechTranscriber.isAvailable else {
            throw LiveTranscriberError.speechTranscriberUnavailable
        }

        let resolved: Locale
        if let matched = await SpeechTranscriber.supportedLocale(equivalentTo: requestedLocale) {
            resolved = matched
        } else if let english = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) {
            resolved = english
        } else {
            throw LiveTranscriberError.unsupportedLocale(requestedLocale.identifier)
        }
        self.resolvedLocale = resolved

        let transcriber = SpeechTranscriber(
            locale: resolved,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.audioTimeRange, .transcriptionConfidence]
        )

        let status = await AssetInventory.status(forModules: [transcriber])
        if status == .supported {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
        } else if status == .unsupported {
            throw LiveTranscriberError.unsupportedLocale(resolved.identifier)
        }

        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw LiveTranscriberError.audioFormatUnavailable
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.prepareToAnalyze(in: format)
        self.analyzer = analyzer

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        inputPipeline.configure(targetFormat: format, continuation: continuation)

        self.resultsTask = Task {
            var words: [TimedWord] = []
            var segments: [TranscriptSegment] = []

            do {
                for try await result in transcriber.results {
                    guard result.isFinal else { continue }
                    let segmentText = String(result.text.characters)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !segmentText.isEmpty else { continue }

                    let segRange = result.range
                    let segStartMs = Self.milliseconds(from: segRange.start)
                    let segEndMs = Self.milliseconds(from: CMTimeRangeGetEnd(segRange))
                    segments.append(TranscriptSegment(text: segmentText, startMs: segStartMs, endMs: segEndMs))

                    for run in result.text.runs {
                        let token = String(result.text[run.range].characters)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !token.isEmpty else { continue }
                        let timeRange = run.audioTimeRange ?? segRange
                        let startMs = Self.milliseconds(from: timeRange.start)
                        let endMs = Self.milliseconds(from: CMTimeRangeGetEnd(timeRange))
                        words.append(
                            TimedWord(
                                text: token,
                                startMs: startMs,
                                endMs: endMs,
                                confidence: run.transcriptionConfidence
                            )
                        )
                    }
                }
            } catch {
                return (words, segments)
            }

            return (words, segments)
        }

        try await analyzer.start(inputSequence: stream)
        isRunning = true
    }

    public nonisolated func enqueueAudio(_ buffer: AVAudioPCMBuffer) {
        inputPipeline.enqueue(buffer)
    }

    public func finish(originalDurationMs: Int64) async -> TranscriptDocument {
        guard isRunning else {
            return TranscriptDocument(
                localeIdentifier: resolvedLocale.identifier,
                originalDurationMs: originalDurationMs
            )
        }
        isRunning = false

        inputPipeline.finish()

        if let analyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }

        let collected: ([TimedWord], [TranscriptSegment])
        if let resultsTask {
            collected = await resultsTask.value
        } else {
            collected = ([], [])
        }

        self.resultsTask = nil
        self.analyzer = nil

        return TranscriptDocument(
            localeIdentifier: resolvedLocale.identifier,
            originalDurationMs: originalDurationMs,
            words: collected.0,
            segments: collected.1
        )
    }

    public func cancel() async {
        isRunning = false
        inputPipeline.finish()
        if let analyzer {
            await analyzer.cancelAndFinishNow()
        }
        resultsTask?.cancel()
        resultsTask = nil
        analyzer = nil
    }

    private static func milliseconds(from time: CMTime) -> Int64 {
        guard time.isNumeric else { return 0 }
        return max(0, Int64((time.seconds * 1_000).rounded()))
    }
}

private final class AnalyzerAudioPipeline: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.dysplay.transcriber.audio", qos: .utility)
    private var targetFormat: AVAudioFormat?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?

    func configure(targetFormat: AVAudioFormat, continuation: AsyncStream<AnalyzerInput>.Continuation) {
        queue.sync {
            self.targetFormat = targetFormat
            self.continuation = continuation
            self.converter = nil
            self.sourceFormat = nil
        }
    }

    func enqueue(_ buffer: AVAudioPCMBuffer) {
        nonisolated(unsafe) let bufferRef = buffer
        queue.async { [weak self] in
            guard let self,
                  let targetFormat = self.targetFormat,
                  let continuation = self.continuation,
                  let converted = self.convert(bufferRef, to: targetFormat) else {
                return
            }
            continuation.yield(AnalyzerInput(buffer: converted))
        }
    }

    func finish() {
        queue.sync {
            continuation?.finish()
            continuation = nil
            targetFormat = nil
            converter = nil
            sourceFormat = nil
        }
    }

    private func convert(_ buffer: AVAudioPCMBuffer, to targetFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buffer.format == targetFormat {
            return buffer
        }

        if sourceFormat != buffer.format {
            sourceFormat = buffer.format
            converter = AVAudioConverter(from: buffer.format, to: targetFormat)
            converter?.primeMethod = .none
        }

        guard let converter else { return nil }
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = max(1, AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 64)
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            return nil
        }

        nonisolated(unsafe) let inputRef = buffer
        nonisolated(unsafe) var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return inputRef
        }
        guard error == nil, status == .haveData || status == .inputRanDry else {
            return nil
        }
        return output
    }
}
