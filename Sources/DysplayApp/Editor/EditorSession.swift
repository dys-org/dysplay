import AVFoundation
import DysplayCore
import Foundation
import Observation

struct InspectorCue: Identifiable, Equatable {
    let id: Int
    let startMs: Int64
    let endMs: Int64
    let text: String
    let isCut: Bool
}

@MainActor
@Observable
final class EditorSession {
    var record: RecordingRecord
    let store: AppSupportStore

    let player = AVPlayer()
    var videoDurationMs: Int64
    var currentVideoEdits: EditState
    var currentEditedTimeMs: Int64 = 0
    var isPlaying = false
    var isLoading = true
    var isExporting = false
    var compatibilityReencode = false
    var originalTranscript: TranscriptDocument?
    private(set) var baselineCues: [SubtitleCue] = []
    private(set) var displayCues: [InspectorCue] = []
    private(set) var remappedTranscript: RemappedTranscript?
    private(set) var remappedPlainText: String = ""
    private(set) var transcriptLoadFailed = false
    private(set) var videoFileExists = false
    private(set) var subtitlesFileExists = false
    private(set) var videoFileSize: String?
    var statusMessage: String?
    var errorMessage: String?

    private var sourceAsset: AVURLAsset?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var rebuildTask: Task<Void, Never>?

    init(record: RecordingRecord, store: AppSupportStore) {
        self.record = record
        self.store = store
        let initialDuration = max(1, record.durationMs)
        self.videoDurationMs = initialDuration
        self.currentVideoEdits = EditState(originalDurationMs: initialDuration)
    }

    var hasPendingEdits: Bool {
        currentVideoEdits.hasEdits
    }

    var editedDurationMs: Int64 {
        currentVideoEdits.editedDurationMs
    }

    var effectiveOriginalEdits: EditState {
        record.editState.mapSubEditToOriginal(currentVideoEdits)
    }

    var currentSourceTimelineMs: Int64 {
        currentVideoEdits.mapEditedToOriginal(currentEditedTimeMs)
            ?? currentVideoEdits.keptRanges.first?.startMs
            ?? 0
    }

    func load() async {
        isLoading = true
        errorMessage = nil
        statusMessage = nil
        teardownObservers()

        do {
            originalTranscript = try store.loadOriginalTranscript(for: record.id)
            baselineCues = []
            transcriptLoadFailed = false
        } catch {
            originalTranscript = nil
            baselineCues = []
            transcriptLoadFailed = true
        }

        let url = record.outputPaths.videoURL
        videoFileExists = FileManager.default.fileExists(atPath: url.path)
        subtitlesFileExists = FileManager.default.fileExists(atPath: record.outputPaths.subtitlesURL.path)
        videoFileSize = TimeFormatting.fileSize(at: url)
        guard videoFileExists else {
            refreshRemappedTranscript()
            isLoading = false
            errorMessage = "Video file not found at \(url.lastPathComponent)."
            return
        }

        let asset = AVURLAsset(url: url)
        sourceAsset = asset

        do {
            let duration = try await asset.load(.duration)
            let loadedMs = max(1, duration.convertScale(1_000, method: .roundHalfAwayFromZero).value)
            videoDurationMs = loadedMs
            currentVideoEdits = EditState(originalDurationMs: loadedMs)
            currentEditedTimeMs = 0
            refreshRemappedTranscript()
            try await rebuildPreviewComposition(seekToEditedMs: 0)
            installObservers()
            isLoading = false
        } catch {
            isLoading = false
            errorMessage = "Could not load recording: \(error.localizedDescription)"
        }
    }

    func teardown() {
        rebuildTask?.cancel()
        rebuildTask = nil
        player.pause()
        teardownObservers()
        player.replaceCurrentItem(with: nil)
    }

    func togglePlayPause() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            if currentEditedTimeMs >= max(0, editedDurationMs - 100) {
                seek(toEditedMs: 0)
            }
            player.play()
            isPlaying = true
        }
    }

    func seek(toEditedMs ms: Int64) {
        let clamped = max(0, min(ms, editedDurationMs))
        currentEditedTimeMs = clamped
        let target = CMTime(value: clamped, timescale: 1_000)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func seek(toSourceTimelineMs sourceMs: Int64) {
        if let edited = currentVideoEdits.mapOriginalToEdited(sourceMs) {
            seek(toEditedMs: edited)
            return
        }
        var bestEdited: Int64 = 0
        var bestDistance = Int64.max
        var cursor: Int64 = 0
        for range in currentVideoEdits.keptRanges {
            let startDist = abs(sourceMs - range.startMs)
            if startDist < bestDistance {
                bestDistance = startDist
                bestEdited = cursor
            }
            let endDist = abs(sourceMs - range.endMs)
            if endDist < bestDistance {
                bestDistance = endDist
                bestEdited = cursor + range.durationMs
            }
            cursor += range.durationMs
        }
        seek(toEditedMs: bestEdited)
    }

    func commitTrim(startMs: Int64, endMs: Int64, undoManager: UndoManager?) {
        guard !isLoading, !isExporting else { return }
        let clampedStart = max(0, min(startMs, videoDurationMs))
        let clampedEnd = max(clampedStart, min(endMs, videoDurationMs))
        var ranges = currentVideoEdits.keptRanges
        if ranges.isEmpty {
            ranges = [KeptRange(startMs: clampedStart, endMs: clampedEnd)]
        } else {
            if clampedStart < ranges[0].startMs {
                ranges[0] = KeptRange(startMs: clampedStart, endMs: ranges[0].endMs)
            }
            if clampedEnd > ranges[ranges.count - 1].endMs {
                let lastIndex = ranges.count - 1
                ranges[lastIndex] = KeptRange(startMs: ranges[lastIndex].startMs, endMs: clampedEnd)
            }
        }
        var next = EditState(originalDurationMs: videoDurationMs, keptRanges: ranges)
        next.trim(startMs: clampedStart, endMs: clampedEnd)
        guard next.editedDurationMs >= 250 else {
            errorMessage = "Keep at least 0.25 seconds of video."
            return
        }
        errorMessage = nil
        applyEdit(next, undoManager: undoManager, actionName: "Trim Recording")
    }

    func commitRemoveSection(startMs: Int64, endMs: Int64, undoManager: UndoManager?) {
        guard !isLoading, !isExporting else { return }
        var next = currentVideoEdits
        next.removeRange(startMs: startMs, endMs: endMs)
        guard next.editedDurationMs >= 250 else {
            errorMessage = "Cannot remove the entire recording. Keep at least 0.25 seconds."
            return
        }
        errorMessage = nil
        applyEdit(next, undoManager: undoManager, actionName: "Remove Section")
    }

    func resetEdits(undoManager: UndoManager?) {
        guard !isLoading, !isExporting else { return }
        let fresh = EditState(originalDurationMs: videoDurationMs)
        errorMessage = nil
        applyEdit(fresh, undoManager: undoManager, actionName: "Reset Edits")
    }

    private func applyEdit(_ next: EditState, undoManager: UndoManager?, actionName: String) {
        guard !isLoading, !isExporting else { return }
        let previous = currentVideoEdits
        guard next != previous else { return }
        let previousSourceMs = currentSourceTimelineMs

        currentVideoEdits = next
        statusMessage = nil
        refreshRemappedTranscript()

        if let undoManager {
            undoManager.registerUndo(withTarget: self) { target in
                MainActor.assumeIsolated {
                    target.applyEdit(previous, undoManager: undoManager, actionName: actionName)
                }
            }
            undoManager.setActionName(actionName)
        }

        schedulePreviewRebuild(preservingSourceMs: previousSourceMs)
    }

    private func refreshRemappedTranscript() {
        guard let originalTranscript else {
            baselineCues = []
            displayCues = []
            remappedTranscript = nil
            remappedPlainText = ""
            return
        }
        if baselineCues.isEmpty {
            let baseline = TranscriptRemapper.remap(originalTranscript, through: record.editState)
            baselineCues = baseline.cues
        }
        displayCues = baselineCues.map { cue in
            let duration = max(1, cue.endMs - cue.startMs)
            var keptMs: Int64 = 0
            for range in currentVideoEdits.keptRanges {
                let overlapStart = max(cue.startMs, range.startMs)
                let overlapEnd = min(cue.endMs, range.endMs)
                if overlapEnd > overlapStart {
                    keptMs += overlapEnd - overlapStart
                }
            }
            return InspectorCue(
                id: cue.index,
                startMs: cue.startMs,
                endMs: cue.endMs,
                text: cue.text,
                isCut: keptMs * 2 < duration
            )
        }
        let remapped = TranscriptRemapper.remap(originalTranscript, through: effectiveOriginalEdits)
        remappedTranscript = remapped
        remappedPlainText = remapped.plainText
    }

    private func schedulePreviewRebuild(preservingSourceMs previousSourceMs: Int64) {
        rebuildTask?.cancel()
        let resumeAfter = isPlaying
        rebuildTask = Task { [weak self] in
            guard let self else { return }
            do {
                let targetEditedMs = currentVideoEdits.mapOriginalToEdited(previousSourceMs) ?? 0
                try await rebuildPreviewComposition(seekToEditedMs: targetEditedMs)
                if resumeAfter {
                    player.play()
                    isPlaying = true
                }
            } catch is CancellationError {
                return
            } catch {
                errorMessage = "Could not update preview: \(error.localizedDescription)"
            }
        }
    }

    private func rebuildPreviewComposition(seekToEditedMs: Int64) async throws {
        guard let sourceAsset else { return }
        let edited = try await CompositionBuilder.build(asset: sourceAsset, edits: currentVideoEdits)
        try Task.checkCancellation()
        player.pause()
        isPlaying = false
        let item = AVPlayerItem(asset: edited.composition)
        player.replaceCurrentItem(with: item)
        seek(toEditedMs: seekToEditedMs)
    }

    func export(
        disposition: AtomicFileReplacer.Disposition,
        undoManager: UndoManager?
    ) async -> RecordingRecord? {
        guard !isLoading, !isExporting else { return nil }
        rebuildTask?.cancel()
        rebuildTask = nil
        isExporting = true
        errorMessage = nil
        statusMessage = dispositionLabel(disposition)

        player.pause()
        isPlaying = false
        if case .replaceOriginal = disposition {
            player.replaceCurrentItem(with: nil)
        }

        let targetEdits = effectiveOriginalEdits
        let hasExistingSidecars = FileManager.default.fileExists(atPath: record.outputPaths.transcriptTextURL.path)
            || FileManager.default.fileExists(atPath: record.outputPaths.subtitlesURL.path)
        if case .replaceOriginal = disposition, remappedTranscript == nil, (transcriptLoadFailed || hasExistingSidecars) {
            isExporting = false
            statusMessage = nil
            errorMessage = "Original transcript could not be loaded; refusing to replace original without updating sibling .txt/.srt files."
            try? await rebuildPreviewComposition(seekToEditedMs: currentEditedTimeMs)
            return nil
        }

        let payload = remappedTranscript.map {
            SiblingTextPayload(plainText: $0.plainText, srt: $0.srt)
        }
        let mode: VideoExporter.Mode = compatibilityReencode ? .compatibilityReencode : .passthrough
        let replacer = AtomicFileReplacer(store: store)
        let snapshotRecord = record

        do {
            let updated = try await replacer.export(
                recording: snapshotRecord,
                edits: targetEdits,
                text: payload,
                disposition: disposition,
                mode: mode
            )
            isExporting = false
            switch disposition {
            case .replaceOriginal:
                record = updated
                undoManager?.removeAllActions(withTarget: self)
                await load()
                statusMessage = "Saved changes to \(updated.outputPaths.videoURL.lastPathComponent)"
            case .saveCopy:
                statusMessage = "Saved copy as \(updated.outputPaths.videoURL.lastPathComponent)"
            }
            return updated
        } catch {
            isExporting = false
            statusMessage = nil
            errorMessage = "Export failed: \(error.localizedDescription)"
            if case .replaceOriginal = disposition {
                try? await rebuildPreviewComposition(seekToEditedMs: currentEditedTimeMs)
            }
            return nil
        }
    }

    private func dispositionLabel(_ disposition: AtomicFileReplacer.Disposition) -> String {
        switch disposition {
        case .replaceOriginal:
            "Exporting and replacing original…"
        case .saveCopy:
            "Exporting edited copy…"
        }
    }

    private func installObservers() {
        let interval = CMTime(value: 50, timescale: 1_000)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if time.isNumeric {
                    self.currentEditedTimeMs = max(0, time.convertScale(1_000, method: .roundHalfAwayFromZero).value)
                }
                self.isPlaying = self.player.timeControlStatus == .playing
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let item = notification.object as? AVPlayerItem else { return }
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item else { return }
                self.isPlaying = false
            }
        }
    }

    private func teardownObservers() {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }
}
