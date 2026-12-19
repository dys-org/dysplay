import AVFoundation
import CoreMedia
import Foundation

public final class AudioMixer: @unchecked Sendable {
    public typealias MixedSampleHandler = @Sendable (CMSampleBuffer) -> Void
    public typealias MicPCMHandler = @Sendable (AVAudioPCMBuffer) -> Void
    public typealias MicLevelHandler = @Sendable (Float) -> Void

    private static let sampleRate: Double = 48_000
    private static let channelCount: AVAudioChannelCount = 2
    private static let chunkFrames = 960
    private static let ringCapacityFrames = 48_000 * 6
    private static let emitLatencySeconds = 0.15
    private static let jitterToleranceFrames: Int64 = 960

    private let queue = DispatchQueue(label: "com.dysplay.audiomixer", qos: .userInteractive)
    private let origin: CMTime
    private let includesSystemAudio: Bool
    private let onMixedAudio: MixedSampleHandler
    private let onMicPCM: MicPCMHandler?
    private let onMicLevel: MicLevelHandler?

    private let canonicalFormat: AVAudioFormat
    private let formatDescription: CMAudioFormatDescription

    private var micConverter: AVAudioConverter?
    private var micSourceFormat: AVAudioFormat?
    private var systemConverter: AVAudioConverter?
    private var systemSourceFormat: AVAudioFormat?

    private var micRingLeft: [Float]
    private var micRingRight: [Float]
    private var systemRingLeft: [Float]
    private var systemRingRight: [Float]

    private var micExpectedFrame: Int64?
    private var systemExpectedFrame: Int64?
    private var emittedFrames: Int64 = 0
    private var cutoffTime: CMTime?
    private var timer: DispatchSourceTimer?
    private var isStopped = false

    public init(
        origin: CMTime,
        includesSystemAudio: Bool,
        onMixedAudio: @escaping MixedSampleHandler,
        onMicPCM: MicPCMHandler? = nil,
        onMicLevel: MicLevelHandler? = nil
    ) throws {
        self.origin = origin
        self.includesSystemAudio = includesSystemAudio
        self.onMixedAudio = onMixedAudio
        self.onMicPCM = onMicPCM
        self.onMicLevel = onMicLevel

        guard let canonicalFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.sampleRate,
            channels: Self.channelCount,
            interleaved: false
        ) else {
            throw MP4WriterError.unsupportedAudioSettings
        }
        self.canonicalFormat = canonicalFormat

        var asbd = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var description: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &description
        )
        guard status == noErr, let description else {
            throw MP4WriterError.unsupportedAudioSettings
        }
        self.formatDescription = description

        self.micRingLeft = Array(repeating: 0, count: Self.ringCapacityFrames)
        self.micRingRight = Array(repeating: 0, count: Self.ringCapacityFrames)
        self.systemRingLeft = Array(repeating: 0, count: Self.ringCapacityFrames)
        self.systemRingRight = Array(repeating: 0, count: Self.ringCapacityFrames)
    }

    public func start() {
        queue.async { [weak self] in
            guard let self, !self.isStopped, self.timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: self.queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                var target = CMTimeSubtract(
                    HostClock.now(),
                    CMTime(seconds: Self.emitLatencySeconds, preferredTimescale: 48_000)
                )
                if let cutoff = self.cutoffTime, CMTimeCompare(target, cutoff) > 0 {
                    target = cutoff
                }
                self.emitChunks(upTo: target)
            }
            self.timer = timer
            timer.resume()
        }
    }

    public func ingestMicrophone(_ sampleBuffer: CMSampleBuffer) {
        nonisolated(unsafe) let bufferRef = sampleBuffer
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            self.ingest(bufferRef, isMicrophone: true)
        }
    }

    public func ingestSystemAudio(_ sampleBuffer: CMSampleBuffer) {
        guard includesSystemAudio else { return }
        nonisolated(unsafe) let bufferRef = sampleBuffer
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            self.ingest(bufferRef, isMicrophone: false)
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
            emitChunks(upTo: effectiveEnd)
        }
    }

    private func ingest(_ sampleBuffer: CMSampleBuffer, isMicrophone: Bool) {
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isNumeric else { return }

        guard let pcm = convertToCanonicalPCM(sampleBuffer, isMicrophone: isMicrophone),
              let channelData = pcm.floatChannelData else {
            return
        }

        let frameCount = Int(pcm.frameLength)
        guard frameCount > 0 else { return }

        let ptsFrame = Int64((CMTimeSubtract(pts, origin).seconds * Self.sampleRate).rounded())
        let expected = isMicrophone ? micExpectedFrame : systemExpectedFrame
        let startFrame: Int64
        if let expected, abs(ptsFrame - expected) <= Self.jitterToleranceFrames {
            startFrame = expected
        } else {
            startFrame = ptsFrame
        }

        if isMicrophone {
            micExpectedFrame = startFrame + Int64(frameCount)
        } else {
            systemExpectedFrame = startFrame + Int64(frameCount)
        }

        let earliest = emittedFrames
        let latest = emittedFrames + Int64(Self.ringCapacityFrames)
        let writeStart = max(earliest, startFrame)
        let writeEnd = min(latest, startFrame + Int64(frameCount))
        guard writeEnd > writeStart else { return }

        let srcOffset = Int(writeStart - startFrame)
        let count = Int(writeEnd - writeStart)
        let leftSrc = channelData[0]
        let rightSrc = pcm.format.channelCount > 1 ? channelData[1] : channelData[0]

        for i in 0..<count {
            let slot = Int((writeStart + Int64(i)) % Int64(Self.ringCapacityFrames))
            if isMicrophone {
                micRingLeft[slot] = leftSrc[srcOffset + i]
                micRingRight[slot] = rightSrc[srcOffset + i]
            } else {
                systemRingLeft[slot] = leftSrc[srcOffset + i]
                systemRingRight[slot] = rightSrc[srcOffset + i]
            }
        }
    }

    private func emitChunks(upTo targetTime: CMTime) {
        let elapsedSeconds = CMTimeSubtract(targetTime, origin).seconds
        guard elapsedSeconds > 0 else { return }
        let targetFrames = Int64((elapsedSeconds * Self.sampleRate).rounded(.down))

        while emittedFrames + Int64(Self.chunkFrames) <= targetFrames {
            emitChunk(frameCount: Self.chunkFrames)
        }
    }

    private func emitChunk(frameCount: Int) {
        var interleaved = [Float](repeating: 0, count: frameCount * 2)
        let micBuffer = onMicPCM != nil ? AVAudioPCMBuffer(pcmFormat: canonicalFormat, frameCapacity: AVAudioFrameCount(frameCount)) : nil
        micBuffer?.frameLength = AVAudioFrameCount(frameCount)
        let micLeftOut = micBuffer?.floatChannelData?[0]
        let micRightOut = micBuffer?.floatChannelData?[1]

        var micSumSquares: Float = 0
        for i in 0..<frameCount {
            let slot = Int((emittedFrames + Int64(i)) % Int64(Self.ringCapacityFrames))
            let micL = micRingLeft[slot]
            let micR = micRingRight[slot]
            micRingLeft[slot] = 0
            micRingRight[slot] = 0

            micLeftOut?[i] = micL
            micRightOut?[i] = micR
            if onMicLevel != nil {
                let mono = 0.5 * (micL + micR)
                micSumSquares += mono * mono
            }

            var outL = micL
            var outR = micR
            if includesSystemAudio {
                outL += systemRingLeft[slot]
                outR += systemRingRight[slot]
                systemRingLeft[slot] = 0
                systemRingRight[slot] = 0
            }

            interleaved[i * 2] = max(-1.0, min(1.0, outL))
            interleaved[i * 2 + 1] = max(-1.0, min(1.0, outR))
        }

        let pts = CMTimeAdd(origin, CMTime(value: emittedFrames, timescale: CMTimeScale(Self.sampleRate)))
        emittedFrames += Int64(frameCount)

        if let onMicLevel, frameCount > 0 {
            let rms = sqrt(micSumSquares / Float(frameCount))
            let db = 20 * log10(max(rms, 1e-5))
            let normalized = max(0, min(1, (db + 54) / 48))
            onMicLevel(normalized)
        }

        if let micBuffer, let onMicPCM {
            onMicPCM(micBuffer)
        }

        if let sampleBuffer = makeSampleBuffer(interleaved: interleaved, frameCount: frameCount, pts: pts) {
            onMixedAudio(sampleBuffer)
        }
    }

    private func makeSampleBuffer(interleaved: [Float], frameCount: Int, pts: CMTime) -> CMSampleBuffer? {
        let byteCount = interleaved.count * MemoryLayout<Float>.size
        var blockBuffer: CMBlockBuffer?
        let allocStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard allocStatus == kCMBlockBufferNoErr, let blockBuffer else { return nil }

        let copyStatus = interleaved.withUnsafeBytes { rawBuffer -> OSStatus in
            guard let baseAddress = rawBuffer.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: baseAddress,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(Self.sampleRate)),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let createStatus = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDescription,
            sampleCount: frameCount,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard createStatus == noErr else { return nil }
        return sampleBuffer
    }

    private func convertToCanonicalPCM(_ sampleBuffer: CMSampleBuffer, isMicrophone: Bool) -> AVAudioPCMBuffer? {
        guard let desc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(desc) else {
            return nil
        }

        var asbd = asbdPtr.pointee
        guard let sourceFormat = AVAudioFormat(streamDescription: &asbd) else { return nil }
        let sampleCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard sampleCount > 0 else { return nil }

        guard let inputBuffer = AVAudioPCMBuffer(
            pcmFormat: sourceFormat,
            frameCapacity: AVAudioFrameCount(sampleCount)
        ) else {
            return nil
        }
        inputBuffer.frameLength = AVAudioFrameCount(sampleCount)

        let copyStatus = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(sampleCount),
            into: inputBuffer.mutableAudioBufferList
        )
        guard copyStatus == noErr else { return nil }

        if sourceFormat == canonicalFormat {
            return inputBuffer
        }

        let converter: AVAudioConverter?
        if isMicrophone {
            if micSourceFormat != sourceFormat {
                micSourceFormat = sourceFormat
                micConverter = AVAudioConverter(from: sourceFormat, to: canonicalFormat)
                micConverter?.primeMethod = .none
            }
            converter = micConverter
        } else {
            if systemSourceFormat != sourceFormat {
                systemSourceFormat = sourceFormat
                systemConverter = AVAudioConverter(from: sourceFormat, to: canonicalFormat)
                systemConverter?.primeMethod = .none
            }
            converter = systemConverter
        }

        guard let converter else { return nil }
        let ratio = canonicalFormat.sampleRate / sourceFormat.sampleRate
        let outCapacity = max(1, AVAudioFrameCount(ceil(Double(sampleCount) * ratio)) + 64)
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: canonicalFormat, frameCapacity: outCapacity) else {
            return nil
        }

        nonisolated(unsafe) let inputRef = inputBuffer
        nonisolated(unsafe) var consumed = false
        var conversionError: NSError?
        let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return inputRef
        }
        guard conversionError == nil, status == .haveData || status == .inputRanDry else {
            return nil
        }
        return outputBuffer
    }
}
