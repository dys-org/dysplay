import AVFoundation

public struct SiblingTextPayload: Sendable {
    public let plainText: String
    public let srt: String

    public init(plainText: String, srt: String) {
        self.plainText = plainText
        self.srt = srt
    }
}

public struct AtomicFileReplacer: Sendable {
    public enum Disposition: Sendable {
        case replaceOriginal
        case saveCopy(suffix: String = "Edited")
    }

    private let store: AppSupportStore

    public init(store: AppSupportStore = AppSupportStore()) {
        self.store = store
    }

    public func export(
        recording: RecordingRecord, edits: EditState, text: SiblingTextPayload? = nil,
        disposition: Disposition = .replaceOriginal, mode: VideoExporter.Mode = .passthrough
    ) async throws -> RecordingRecord {
        let source = AVURLAsset(url: recording.outputPaths.videoURL)
        let current = try Self.projectOntoCurrentVideo(originalTimeline: edits, after: recording.editState)
        let edit = try await CompositionBuilder.build(asset: source, edits: current)
        return try await stage(
            recording: recording, edits: edits, expectedDurationMs: edit.expectedDurationMs,
            text: text, disposition: disposition, expectAudio: edit.hasAudio
        ) { url in
            try await VideoExporter.export(edit, to: url, preset: recording.preset, mode: mode)
        }
    }

    private static func projectOntoCurrentVideo(originalTimeline edits: EditState, after previous: EditState) throws -> EditState {
        guard previous.hasEdits else { return edits }
        let projected = edits.keptRanges.compactMap { range -> KeptRange? in
            guard let start = previous.mapOriginalToEdited(range.startMs),
                  let last = previous.mapOriginalToEdited(range.endMs - 1),
                  last - start + 1 == range.durationMs else { return nil }
            return KeptRange(startMs: start, endMs: last + 1)
        }
        guard projected.count == edits.keptRanges.count else { throw VideoExportError.invalidDuration }
        return EditState(originalDurationMs: previous.editedDurationMs, keptRanges: projected)
    }

    func stage(
        recording: RecordingRecord, edits: EditState, expectedDurationMs: Int64? = nil,
        text: SiblingTextPayload?, disposition: Disposition,
        expectAudio: Bool, exportVideo: (URL) async throws -> Void
    ) async throws -> RecordingRecord {
        let manager = FileManager.default
        let original = recording.outputPaths
        let directory = try manager.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: original.videoURL, create: true
        )
        defer { try? manager.removeItem(at: directory) }
        let staged = OutputPaths(directory: directory, baseName: "Export")
        let targetDurationMs = expectedDurationMs ?? edits.editedDurationMs
        try await exportVideo(staged.videoURL)
        try await VideoExporter.validateExportedVideo(
            at: staged.videoURL, expectedDurationMs: targetDurationMs, expectAudio: expectAudio
        )
        if let text {
            try Data(text.plainText.utf8).write(to: staged.transcriptTextURL)
            try Data(text.srt.utf8).write(to: staged.subtitlesURL)
        }

        var result = recording
        result.updatedAt = Date()
        result.durationMs = edits.editedDurationMs
        result.editState = edits
        var transcript: TranscriptDocument?
        if case .saveCopy(let suffix) = disposition {
            result.id = UUID()
            result.createdAt = result.updatedAt
            result.baseFilename = original.copyVariant(suffix: suffix).baseName
            result.title = result.baseFilename
            transcript = try store.loadOriginalTranscript(for: recording.id)
        }

        let files = zip(staged.allURLs, result.outputPaths.allURLs).prefix(text == nil ? 1 : 3)
        var backups: [URL: URL] = [:]
        if case .replaceOriginal = disposition {
            for (_, target) in files where target == original.videoURL || manager.fileExists(atPath: target.path) {
                guard try target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw CocoaError(.fileWriteInvalidFileName)
                }
                let backup = directory.appendingPathComponent("original.\(target.pathExtension)")
                try manager.copyItem(at: target, to: backup)
                backups[target] = backup
            }
        }
        try Task.checkCancellation()
        var installed: [URL] = []
        do {
            for (source, target) in files {
                if backups[target] != nil {
                    _ = try manager.replaceItemAt(target, withItemAt: source, options: .usingNewMetadataOnly)
                } else {
                    try manager.moveItem(at: source, to: target)
                }
                installed.append(target)
            }
            if let transcript { try store.saveOriginalTranscript(transcript, for: result.id) }
            try store.saveRecord(result)
            return result
        } catch {
            for target in installed.reversed() {
                if let backup = backups[target] {
                    _ = try? manager.replaceItemAt(target, withItemAt: backup, options: .usingNewMetadataOnly)
                } else {
                    try? manager.removeItem(at: target)
                }
            }
            if case .saveCopy = disposition { try? store.deleteRecord(id: result.id) }
            throw error
        }
    }
}
