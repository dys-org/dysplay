import CoreGraphics
import DysplayCore
import Foundation
import Testing

@Suite("DysplayCore Contracts")
struct DysplayCoreContractTests {
    @Test("QualityPreset enforces recording invariants")
    func qualityPresetInvariants() {
        #expect(QualityPreset.standard.codecTag == "avc1")
        #expect(QualityPreset.compact.codecTag == "hvc1")
        for preset in QualityPreset.allCases {
            #expect(preset.allowFrameReordering == false)
            #expect(preset.frameRate == 30)
            #expect(preset.keyFrameIntervalSeconds >= 1.0 && preset.keyFrameIntervalSeconds <= 2.0)
            #expect(preset.audioSampleRate == 48_000)
        }
        #expect(
            QualityPreset.compact.targetBitRate(width: 2560, height: 1440)
                < QualityPreset.standard.targetBitRate(width: 2560, height: 1440)
        )
    }

    @Test("OverlayGeometry clamps circle strictly inside canvas bounds")
    func overlayGeometryClamping() {
        let canvas = CGSize(width: 1600, height: 900)
        let offscreen = OverlayGeometry(centerX: 1.5, centerY: -0.4, diameterFraction: 0.9)
        let rect = offscreen.pixelRect(in: canvas)

        #expect(rect.minX >= 0)
        #expect(rect.minY >= 0)
        #expect(rect.maxX <= canvas.width + 0.001)
        #expect(rect.maxY <= canvas.height + 0.001)
        #expect(abs(rect.width - rect.height) < 0.001)
        #expect(abs(rect.width - 900 * OverlayGeometry.maxDiameterFraction) < 0.001)
    }

    @Test("OverlayGeometry round-trips pixel rect")
    func overlayGeometryRoundTrip() {
        let canvas = CGSize(width: 1920, height: 1080)
        let inputRect = CGRect(x: 1400, y: 700, width: 216, height: 216)
        let geometry = OverlayGeometry.fromPixelRect(inputRect, in: canvas)
        let outputRect = geometry.pixelRect(in: canvas)

        #expect(abs(outputRect.origin.x - inputRect.origin.x) < 0.001)
        #expect(abs(outputRect.origin.y - inputRect.origin.y) < 0.001)
        #expect(abs(outputRect.width - inputRect.width) < 0.001)
    }

    @Test("EditState normalizes, trims, removes sections, and maps timestamps")
    func editStateOperationsAndMapping() {
        var edit = EditState(originalDurationMs: 10_000)
        #expect(edit.hasEdits == false)
        #expect(edit.editedDurationMs == 10_000)

        edit.trim(startMs: 1_000, endMs: 9_000)
        #expect(edit.hasEdits == true)
        #expect(edit.keptRanges == [KeptRange(startMs: 1_000, endMs: 9_000)])

        edit.removeRange(startMs: 3_000, endMs: 5_000)
        #expect(edit.keptRanges == [
            KeptRange(startMs: 1_000, endMs: 3_000),
            KeptRange(startMs: 5_000, endMs: 9_000),
        ])
        #expect(edit.editedDurationMs == 6_000)

        #expect(edit.mapOriginalToEdited(500) == nil)
        #expect(edit.mapOriginalToEdited(1_000) == 0)
        #expect(edit.mapOriginalToEdited(2_500) == 1_500)
        #expect(edit.mapOriginalToEdited(3_000) == nil)
        #expect(edit.mapOriginalToEdited(4_000) == nil)
        #expect(edit.mapOriginalToEdited(5_000) == 2_000)
        #expect(edit.mapOriginalToEdited(9_000) == 6_000)

        #expect(edit.mapEditedToOriginal(0) == 1_000)
        #expect(edit.mapEditedToOriginal(1_500) == 2_500)
        #expect(edit.mapEditedToOriginal(2_000) == 5_000)
        #expect(edit.mapEditedToOriginal(6_000) == 9_000)
        #expect(edit.mapEditedToOriginal(6_001) == nil)
    }

    @Test("EditState merges overlapping and unsorted kept ranges")
    func editStateNormalization() {
        let edit = EditState(
            originalDurationMs: 10_000,
            keptRanges: [
                KeptRange(startMs: 4_000, endMs: 7_000),
                KeptRange(startMs: 1_000, endMs: 3_000),
                KeptRange(startMs: 2_500, endMs: 4_000),
                KeptRange(startMs: 8_000, endMs: 15_000),
            ]
        )
        #expect(edit.keptRanges == [
            KeptRange(startMs: 1_000, endMs: 7_000),
            KeptRange(startMs: 8_000, endMs: 10_000),
        ])
    }

    @Test("OutputPaths sanitizes names and avoids sibling collisions")
    func outputPathsNaming() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysplay-paths-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        #expect(OutputPaths.sanitizedBaseName("  ../Demo:1/2  ") == "Demo-1-2")
        #expect(OutputPaths.sanitizedBaseName("...") == "Recording")

        let first = OutputPaths.unique(in: tempDir, baseName: "Demo")
        #expect(first.videoURL.lastPathComponent == "Demo.mp4")
        #expect(first.transcriptTextURL.lastPathComponent == "Demo.txt")
        #expect(first.subtitlesURL.lastPathComponent == "Demo.srt")

        try Data("x".utf8).write(to: first.subtitlesURL)
        let second = OutputPaths.unique(in: tempDir, baseName: "Demo")
        #expect(second.baseName == "Demo 2")

        let copy = first.copyVariant()
        #expect(copy.baseName == "Demo (Edited)")
    }

    @Test("AppSupportStore persists records and protects original transcript immutability")
    func appSupportStorePersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysplay-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AppSupportStore(baseDirectory: tempDir)
        let created = Date(timeIntervalSince1970: 1_766_000_000.25)
        var record = RecordingRecord(
            title: "Product Demo",
            createdAt: created,
            outputDirectoryPath: "/tmp/recordings",
            baseFilename: "Product Demo",
            durationMs: 30_000,
            width: 2560,
            height: 1440,
            preset: .standard,
            captureTarget: .window,
            includesSystemAudio: true,
            includesWebcam: true,
            overlayGeometry: .default
        )

        try store.saveRecord(record)
        let loaded = try store.loadRecord(id: record.id)
        #expect(loaded == record)

        record.editState.removeRange(startMs: 5_000, endMs: 10_000)
        try store.saveRecord(record)
        let all = try store.loadAllRecords()
        #expect(all == [record])

        let transcript = TranscriptDocument(
            localeIdentifier: "en_US",
            originalDurationMs: 30_000,
            words: [
                TimedWord(text: "Hello", startMs: 100, endMs: 450, confidence: 0.98),
                TimedWord(text: "world", startMs: 460, endMs: 900, confidence: 0.97),
            ],
            segments: [
                TranscriptSegment(text: "Hello world", startMs: 100, endMs: 900),
            ]
        )
        try store.saveOriginalTranscript(transcript, for: record.id)
        let loadedTranscript = try store.loadOriginalTranscript(for: record.id)
        #expect(loadedTranscript == transcript)

        #expect(throws: AppSupportStoreError.originalTranscriptAlreadyExists(record.id)) {
            try store.saveOriginalTranscript(transcript, for: record.id)
        }
    }
}
