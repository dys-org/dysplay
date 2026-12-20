import AVFoundation
@testable import DysplayCore
import Testing

@Suite(.serialized)
struct EditingExportTests {
    let edits = EditState(originalDurationMs: 3_000, keptRanges: [
        KeptRange(startMs: 300, endMs: 1_300), KeptRange(startMs: 1_800, endMs: 2_800),
    ])

    @Test func trimAndClamp() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanup() }
        let trim = EditState(originalDurationMs: 3_001, keptRanges: [KeptRange(startMs: 500, endMs: 3_001)])
        let result = try await CompositionBuilder.build(asset: fixture.asset, edits: trim)
        #expect(result.expectedDurationMs == 2_500)
        #expect(try await result.composition.load(.duration).seconds == 2.5)
        #expect(try await result.composition.load(.tracks).count == 2)
        await #expect(throws: VideoExportError.self) {
            _ = try await CompositionBuilder.build(asset: fixture.asset, edits: EditState(originalDurationMs: 0))
        }
    }

    @Test(arguments: QualityPreset.allCases)
    func multiCut(preset: QualityPreset) async throws {
        let fixture = try await Fixture(preset: preset)
        defer { fixture.cleanup() }
        let edit = try await CompositionBuilder.build(asset: fixture.asset, edits: edits)
        #expect(edit.expectedDurationMs == 2_000)
        #expect(try await edit.composition.load(.duration).seconds == 2)
        #expect(try await edit.composition.load(.tracks).count == 2)
        for mode in [VideoExporter.Mode.passthrough, .compatibilityReencode] {
            let url = fixture.root.appendingPathComponent("\(mode).mp4")
            let used = try await VideoExporter.export(edit, to: url, preset: preset, mode: mode)
            #expect(used == mode)
            try await VideoExporter.validateExportedVideo(at: url, expectedDurationMs: 2_000, expectAudio: true, toleranceMs: 40)
            let asset = AVURLAsset(url: url)
            let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
            let format = try #require(try await video.load(.formatDescriptions).first)
            let codec = preset == .standard ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC
            #expect(format.mediaSubType.rawValue == codec)
            #expect(try await !video.load(.requiresFrameReordering))
            let audio = try await asset.loadTracks(withMediaType: .audio)
            #expect(audio.count == 1)
            let sound = try #require(try await audio.first?.load(.formatDescriptions).first)
            #expect(sound.mediaSubType.rawValue == kAudioFormatMPEG4AAC)
            #expect(sound.audioStreamBasicDescription?.mSampleRate == 48_000)
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: video, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            ])
            reader.add(output)
            try reader.start()
            var frames = 0
            while let sample = output.copyNextSampleBuffer() {
                let pixel = try #require(sample.imageBuffer)
                CVPixelBufferLockBaseAddress(pixel, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
                let value = try #require(CVPixelBufferGetBaseAddress(pixel)?.load(as: UInt8.self))
                #expect(abs(Int(value) - (frames < 30 ? 60 : 200)) < 10)
                frames += 1
            }
            #expect(frames == 60)
        }
    }

    @Test func invalidVideos() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        for bytes in [nil, Data(), Data("corrupt".utf8)] {
            try bytes?.write(to: url)
            await #expect(throws: (any Error).self) {
                try await VideoExporter.validateExportedVideo(at: url, expectedDurationMs: 3_000, expectAudio: true)
            }
        }
    }

    let text = SiblingTextPayload(plainText: "Edited words", srt: "Edited cues")

    @Test(arguments: [false, true])
    func publish(copy: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanup() }
        let before = try fixture.snapshot()
        let result = try await AtomicFileReplacer(store: fixture.store).export(
            recording: fixture.record, edits: edits, text: text, disposition: copy ? .saveCopy() : .replaceOriginal
        )
        let paths = result.outputPaths
        try await VideoExporter.validateExportedVideo(at: paths.videoURL, expectedDurationMs: 2_000, expectAudio: true)
        #expect(try String(contentsOf: paths.transcriptTextURL, encoding: .utf8) == text.plainText)
        #expect(try String(contentsOf: paths.subtitlesURL, encoding: .utf8) == text.srt)
        let saved = try fixture.store.loadRecord(id: result.id)
        #expect(saved.editState == edits)
        #expect(saved.durationMs == 2_000)
        #expect(saved.updatedAt > fixture.record.updatedAt)
        if copy {
            #expect(result.id != fixture.record.id)
            #expect(paths.baseName == "Demo (Edited)")
            #expect(try fixture.snapshot() == before)
        } else {
            #expect(result.id == fixture.record.id)
            #expect(paths == fixture.record.outputPaths)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: paths.directory.path)
        #expect(Set(names) == Set((fixture.record.outputPaths.allURLs + paths.allURLs).map(\.lastPathComponent)))
    }

    @Test func failedExportPreservesOriginal() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanup() }
        let before = try fixture.snapshot()
        for failEarly in [true, false] {
            var directory: URL?
            await #expect(throws: (any Error).self) {
                _ = try await AtomicFileReplacer(store: fixture.store).stage(
                    recording: fixture.record, edits: edits, text: text, disposition: .replaceOriginal, expectAudio: true
                ) { url in
                    directory = url.deletingLastPathComponent()
                    try Data("partial".utf8).write(to: url)
                    if failEarly { throw CancellationError() }
                }
            }
            let staging = try #require(directory)
            #expect(!FileManager.default.fileExists(atPath: staging.path))
            #expect(try fixture.snapshot() == before)
        }
    }

    @Test func postSwapStoreFailureRollsBackAllFiles() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanup() }
        let before = try fixture.snapshot()
        let blockedStore = fixture.root.appendingPathComponent("blocked-store")
        try Data("not-a-directory".utf8).write(to: blockedStore)
        await #expect(throws: (any Error).self) {
            _ = try await AtomicFileReplacer(store: AppSupportStore(baseDirectory: blockedStore)).export(
                recording: fixture.record, edits: edits, text: text, disposition: .replaceOriginal
            )
        }
        #expect(try fixture.snapshot() == before)
        let names = try FileManager.default.contentsOfDirectory(atPath: fixture.record.outputPaths.directory.path)
        #expect(Set(names) == Set(fixture.record.outputPaths.allURLs.map(\.lastPathComponent)))
    }

    @Test func renameProtectsCollisionsAndRollsBackOnStoreFailure() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("output")
        let store = AppSupportStore(baseDirectory: root.appendingPathComponent("store"))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let record = RecordingRecord(
            title: "Demo", outputDirectoryPath: directory.path, baseFilename: "Demo", durationMs: 3_000,
            width: 320, height: 180, preset: .standard, captureTarget: .display
        )
        try store.saveRecord(record)
        try Data("video-bytes".utf8).write(to: record.outputPaths.videoURL)
        try Data("transcript-bytes".utf8).write(to: record.outputPaths.transcriptTextURL)
        try Data("srt-bytes".utf8).write(to: record.outputPaths.subtitlesURL)

        let collidingURL = directory.appendingPathComponent("Existing.mp4")
        try Data("other-video".utf8).write(to: collidingURL)

        #expect(throws: AtomicFileReplacer.RenameError.nameAlreadyExists("Existing")) {
            _ = try AtomicFileReplacer(store: store).rename(recording: record, to: "Existing")
        }
        #expect(try Data(contentsOf: collidingURL) == Data("other-video".utf8))
        #expect(FileManager.default.fileExists(atPath: record.outputPaths.videoURL.path))

        let blockedStore = root.appendingPathComponent("blocked-store")
        try Data("not-a-directory".utf8).write(to: blockedStore)
        #expect(throws: (any Error).self) {
            _ = try AtomicFileReplacer(store: AppSupportStore(baseDirectory: blockedStore))
                .rename(recording: record, to: "Renamed")
        }
        #expect(try Data(contentsOf: record.outputPaths.videoURL) == Data("video-bytes".utf8))
        #expect(try Data(contentsOf: record.outputPaths.transcriptTextURL) == Data("transcript-bytes".utf8))
        #expect(try Data(contentsOf: record.outputPaths.subtitlesURL) == Data("srt-bytes".utf8))
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("Renamed.mp4").path))

        let renamed = try AtomicFileReplacer(store: store).rename(recording: record, to: "Walkthrough")
        #expect(renamed.title == "Walkthrough")
        #expect(renamed.baseFilename == "Walkthrough")
        #expect(try store.loadRecord(id: record.id).baseFilename == "Walkthrough")
        #expect(try Data(contentsOf: renamed.outputPaths.videoURL) == Data("video-bytes".utf8))
        #expect(try Data(contentsOf: renamed.outputPaths.transcriptTextURL) == Data("transcript-bytes".utf8))
        #expect(try Data(contentsOf: renamed.outputPaths.subtitlesURL) == Data("srt-bytes".utf8))
        #expect(!FileManager.default.fileExists(atPath: record.outputPaths.videoURL.path))

        let recased = try AtomicFileReplacer(store: store).rename(recording: renamed, to: "walkthrough")
        #expect(recased.title == "walkthrough")
        #expect(recased.baseFilename == "walkthrough")
        #expect(try Data(contentsOf: recased.outputPaths.videoURL) == Data("video-bytes".utf8))
    }

    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let record: RecordingRecord
        var store: AppSupportStore { AppSupportStore(baseDirectory: root.appendingPathComponent("store")) }
        var asset: AVURLAsset { AVURLAsset(url: record.outputPaths.videoURL) }

        init(preset: QualityPreset = .standard) async throws {
            let directory = root.appendingPathComponent("output")
            record = RecordingRecord(
                title: "Demo", outputDirectoryPath: directory.path, baseFilename: "Demo", durationMs: 3_000,
                width: 320, height: 180, preset: preset, captureTarget: .display
            )
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try store.saveRecord(record)
                try Data("Original".utf8).write(to: record.outputPaths.transcriptTextURL)
                try Data("Original cues".utf8).write(to: record.outputPaths.subtitlesURL)
                try await generateVideo()
            } catch {
                cleanup()
                throw error
            }
        }

        func cleanup() { try? FileManager.default.removeItem(at: root) }

        func snapshot() throws -> [Data] {
            try (record.outputPaths.allURLs + [store.recordURL(for: record.id)]).map { try Data(contentsOf: $0) }
        }

        private func generateVideo() async throws {
            let writer = try MP4Writer(
                outputURL: record.outputPaths.videoURL, dimensions: EncodedDimensions(width: 320, height: 180),
                preset: record.preset, origin: .zero
            )
            for frame in 0..<90 {
                let pts = CMTime(value: Int64(frame), timescale: 30)
                if frame.isMultiple(of: 6) {
                    let mixer = try AudioMixer(origin: pts, includesSystemAudio: false, onMixedAudio: writer.appendAudio)
                    mixer.stop(at: pts + CMTime(value: 1, timescale: 5))
                }
                var buffer: CVPixelBuffer?
                CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA, nil, &buffer)
                let pixel = try #require(buffer)
                let value: Int32 = switch frame {
                case 9..<39: 60
                case 54..<84: 200
                default: 120
                }
                CVPixelBufferLockBaseAddress(pixel, [])
                memset(CVPixelBufferGetBaseAddress(pixel), value, CVPixelBufferGetDataSize(pixel))
                CVPixelBufferUnlockBaseAddress(pixel, [])
                writer.appendVideo(pixel, presentationTime: pts)
                try await Task.sleep(for: .milliseconds(4))
            }
            let stats = try await writer.finish(endTime: CMTime(value: 3, timescale: 1))
            try #require(stats.videoFramesWritten == 90)
            try #require(stats.audioBuffersDropped == 0)
        }
    }
}
