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

    public enum RenameError: Error, LocalizedError, Equatable, Sendable {
        case emptyName
        case missingSourceVideo
        case nameAlreadyExists(String)
        case rollbackIncomplete(underlying: String, unrecoveredPaths: [String])

        public var errorDescription: String? {
            switch self {
            case .emptyName:
                "Recording name cannot be empty."
            case .missingSourceVideo:
                "Original video file could not be found."
            case let .nameAlreadyExists(name):
                "A recording named \"\(name)\" already exists in this folder."
            case let .rollbackIncomplete(underlying, unrecoveredPaths):
                "Rename failed (\(underlying)) and could not restore: \(unrecoveredPaths.joined(separator: ", "))."
            }
        }
    }

    private let store: AppSupportStore

    public init(store: AppSupportStore = AppSupportStore()) {
        self.store = store
    }

    public func rename(recording: RecordingRecord, to newTitle: String) throws -> RecordingRecord {
        let trimmedTitle = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw RenameError.emptyName
        }

        let oldPaths = recording.outputPaths
        let newBaseName = OutputPaths.sanitizedBaseName(trimmedTitle)
        let newPaths = OutputPaths(directory: oldPaths.directory, baseName: newBaseName)
        guard newBaseName != oldPaths.baseName || trimmedTitle != recording.title else {
            return recording
        }

        let manager = FileManager.default
        guard manager.fileExists(atPath: oldPaths.videoURL.path),
              (try? oldPaths.videoURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw RenameError.missingSourceVideo
        }

        var pairsToMove: [(from: URL, to: URL)] = []
        if newBaseName != oldPaths.baseName {
            for (oldURL, newURL) in zip(oldPaths.allURLs, newPaths.allURLs) {
                let sourceExists = manager.fileExists(atPath: oldURL.path)
                let targetExists = manager.fileExists(atPath: newURL.path)
                if targetExists {
                    guard sourceExists, Self.sameFilesystemItem(oldURL, newURL) else {
                        throw RenameError.nameAlreadyExists(newBaseName)
                    }
                }
                if sourceExists {
                    pairsToMove.append((from: oldURL, to: newURL))
                }
            }
        }

        var movedPairs: [(from: URL, to: URL)] = []
        do {
            for pair in pairsToMove {
                try manager.moveItem(at: pair.from, to: pair.to)
                movedPairs.append(pair)
            }
            var updated = recording
            updated.title = trimmedTitle
            updated.baseFilename = newBaseName
            updated.updatedAt = Date()
            try store.saveRecord(updated)
            return updated
        } catch {
            var unrecovered: [String] = []
            for pair in movedPairs.reversed() {
                do {
                    try manager.moveItem(at: pair.to, to: pair.from)
                } catch {
                    unrecovered.append(pair.to.lastPathComponent)
                }
            }
            if !unrecovered.isEmpty {
                throw RenameError.rollbackIncomplete(
                    underlying: error.localizedDescription,
                    unrecoveredPaths: unrecovered
                )
            }
            throw error
        }
    }

    private static func sameFilesystemItem(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let leftID = try? lhs.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
              let rightID = try? rhs.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier else {
            return false
        }
        return leftID.isEqual(rightID)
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
