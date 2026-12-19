import AppKit
import CoreMedia
import DysplayCore
import Foundation
import Observation
import os

enum RecordingPhase: Equatable {
    case idle
    case preparing
    case recording(startedAt: Date)
    case finalizing
}

enum SidebarSelection: Hashable {
    case studio
    case recording(UUID)
}

@MainActor
@Observable
final class RecordingController {
    private static let outputDirectoryDefaultsKey = "Dysplay.outputDirectoryPath"
    private static let microphoneDefaultsKey = "Dysplay.selectedMicrophoneID"
    private static let presetDefaultsKey = "Dysplay.selectedPreset"
    private static let resolutionDefaultsKey = "Dysplay.selectedResolution"
    private static let levelHistoryCapacity = 32

    var selection: SidebarSelection? = .studio
    var recordings: [RecordingRecord] = []

    var selectedTarget: SelectedCaptureTarget?
    var availableMicrophones: [AudioInputDevice] = []
    var defaultMicrophoneName: String?
    private var preferredMicrophoneID: String?
    var selectedMicrophoneID: String? {
        didSet {
            guard !isSyncingDevices else { return }
            preferredMicrophoneID = selectedMicrophoneID
            if let selectedMicrophoneID {
                UserDefaults.standard.set(selectedMicrophoneID, forKey: Self.microphoneDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.microphoneDefaultsKey)
            }
        }
    }
    var availableCameras: [VideoInputDevice] = []
    var defaultCameraName: String?
    var selectedCameraID: String?
    var isWebcamEnabled = false
    var overlayGeometry: OverlayGeometry = .default {
        didSet {
            let latest = overlayGeometry
            liveOverlayGeometry.withLock { $0 = latest }
        }
    }
    var includesSystemAudio = false
    var selectedPreset: QualityPreset = .standard {
        didSet {
            UserDefaults.standard.set(selectedPreset.rawValue, forKey: Self.presetDefaultsKey)
        }
    }
    var selectedResolution: OutputResolution = .native {
        didSet {
            UserDefaults.standard.set(selectedResolution.rawValue, forKey: Self.resolutionDefaultsKey)
        }
    }
    var outputDirectory: URL {
        didSet {
            UserDefaults.standard.set(outputDirectory.path, forKey: Self.outputDirectoryDefaultsKey)
        }
    }

    var phase: RecordingPhase = .idle
    var elapsedSeconds: TimeInterval = 0
    var micLevel: Float = 0
    var micLevelHistory: [Float] = Array(repeating: 0, count: levelHistoryCapacity)
    var statusMessage: String?
    var errorMessage: String?
    var lastResult: CaptureResult?

    let store = AppSupportStore()

    private let picker = ScreenCapturePicker()
    private let webcamSource = WebcamSource()
    private var overlayPanel: WebcamOverlayPanel?
    private let activeCompositor = OSAllocatedUnfairLock<FrameCompositor?>(initialState: nil)
    private let liveOverlayGeometry = OSAllocatedUnfairLock<OverlayGeometry>(initialState: .default)
    private var activeSession: CaptureSession?
    private var startTask: Task<Void, Never>?
    private var stopTask: Task<Void, Never>?
    private var webcamTask: Task<Void, Never>?
    private var elapsedTask: Task<Void, Never>?
    private var webcamGeneration = 0
    private var isSyncingDevices = false
    private(set) var activeExportRecordIDs: Set<UUID> = []
    private var activeExportTasks: [UUID: Task<RecordingRecord?, Never>] = [:]

    init() {
        if let savedPath = UserDefaults.standard.string(forKey: Self.outputDirectoryDefaultsKey),
           !savedPath.isEmpty {
            self.outputDirectory = URL(fileURLWithPath: savedPath, isDirectory: true)
        } else {
            let movies = FileManager.default
                .urls(for: .moviesDirectory, in: .userDomainMask)
                .first ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Movies", isDirectory: true)
            self.outputDirectory = movies.appendingPathComponent("Dysplay", isDirectory: true)
        }
        self.availableMicrophones = Permissions.availableMicrophones()
        self.defaultMicrophoneName = Permissions.defaultMicrophoneName()
        self.availableCameras = Permissions.availableCameras()
        self.defaultCameraName = self.availableCameras.first?.name
        self.preferredMicrophoneID = UserDefaults.standard.string(forKey: Self.microphoneDefaultsKey)
        if let savedMic = self.preferredMicrophoneID,
           self.availableMicrophones.contains(where: { $0.id == savedMic }) {
            self.selectedMicrophoneID = savedMic
        }
        if let rawPreset = UserDefaults.standard.string(forKey: Self.presetDefaultsKey),
           let savedPreset = QualityPreset(rawValue: rawPreset) {
            self.selectedPreset = savedPreset
        }
        if let rawResolution = UserDefaults.standard.string(forKey: Self.resolutionDefaultsKey),
           let savedResolution = OutputResolution(rawValue: rawResolution) {
            self.selectedResolution = savedResolution
        }
        reloadRecordings()
    }

    var isRecording: Bool {
        if case .recording = phase { return true }
        return false
    }

    var isBusy: Bool {
        phase != .idle
    }

    var canStart: Bool {
        phase == .idle && selectedTarget != nil
    }

    var selectedRecording: RecordingRecord? {
        guard case let .recording(id) = selection else { return nil }
        return recordings.first { $0.id == id }
    }

    private var effectiveCaptureRect: CGRect {
        if let target = selectedTarget, !target.contentRect.isEmpty {
            return target.contentRect
        }
        if let screen = NSScreen.screens.first {
            return CGRect(origin: .zero, size: screen.frame.size)
        }
        return CGRect(x: 0, y: 0, width: 1440, height: 900)
    }

    func reloadRecordings() {
        do {
            recordings = try store.loadAllRecords()
        } catch {
            errorMessage = "Could not load recordings: \(error.localizedDescription)"
        }
    }

    var resolvedOutputDimensions: EncodedDimensions? {
        guard let target = selectedTarget else { return nil }
        return try? EncodedDimensions.resolved(
            sourceWidth: target.pixelWidth,
            sourceHeight: target.pixelHeight,
            preset: selectedPreset,
            resolution: selectedResolution
        )
    }

    func refreshDevices() {
        isSyncingDevices = true
        defer { isSyncingDevices = false }
        availableMicrophones = Permissions.availableMicrophones()
        defaultMicrophoneName = Permissions.defaultMicrophoneName()
        if let preferred = preferredMicrophoneID,
           availableMicrophones.contains(where: { $0.id == preferred }) {
            selectedMicrophoneID = preferred
        } else if let selectedMicrophoneID,
                  !availableMicrophones.contains(where: { $0.id == selectedMicrophoneID }) {
            self.selectedMicrophoneID = nil
        }
        availableCameras = Permissions.availableCameras()
        defaultCameraName = availableCameras.first?.name
        if let selectedCameraID,
           !availableCameras.contains(where: { $0.id == selectedCameraID }) {
            self.selectedCameraID = nil
        }
    }

    func isExporting(recordID: UUID) -> Bool {
        activeExportRecordIDs.contains(recordID)
    }

    func runExport(
        for recordID: UUID,
        operation: @escaping @MainActor () async -> RecordingRecord?
    ) async -> RecordingRecord? {
        guard !activeExportRecordIDs.contains(recordID) else { return nil }
        activeExportRecordIDs.insert(recordID)
        let task = Task<RecordingRecord?, Never> { @MainActor in
            await operation()
        }
        activeExportTasks[recordID] = task
        let result = await task.value
        activeExportTasks.removeValue(forKey: recordID)
        activeExportRecordIDs.remove(recordID)
        return result
    }

    func setWebcamEnabled(_ enabled: Bool) {
        guard enabled != isWebcamEnabled else { return }
        webcamGeneration += 1
        let generation = webcamGeneration
        if !enabled {
            isWebcamEnabled = false
            hideOverlayPanel()
            Task { await webcamSource.stop() }
            return
        }

        errorMessage = nil
        refreshDevices()
        guard !availableCameras.isEmpty else {
            isWebcamEnabled = false
            errorMessage = WebcamSource.Failure.noCamera.localizedDescription
            return
        }
        webcamTask = Task {
            let granted = await Permissions.requestCameraAccess()
            guard generation == webcamGeneration else { return }
            guard granted else {
                isWebcamEnabled = false
                errorMessage = "Camera permission is required to show the webcam bubble. Enable it in System Settings → Privacy & Security → Camera."
                return
            }
            do {
                try await webcamSource.start(deviceID: selectedCameraID)
                guard generation == webcamGeneration else {
                    if !isWebcamEnabled { await webcamSource.stop() }
                    return
                }
                isWebcamEnabled = true
                showOrUpdateOverlayPanel()
            } catch {
                guard generation == webcamGeneration else { return }
                isWebcamEnabled = false
                errorMessage = "Could not start camera: \(error.localizedDescription)"
            }
        }
    }

    func selectCamera(_ deviceID: String?) {
        selectedCameraID = deviceID
        guard isWebcamEnabled else { return }
        webcamGeneration += 1
        let generation = webcamGeneration
        webcamTask = Task {
            do {
                try await webcamSource.start(deviceID: deviceID)
                guard generation == webcamGeneration, isWebcamEnabled else {
                    if !isWebcamEnabled { await webcamSource.stop() }
                    return
                }
                showOrUpdateOverlayPanel()
            } catch {
                guard generation == webcamGeneration else { return }
                errorMessage = "Could not switch camera: \(error.localizedDescription)"
            }
        }
    }

    func resetOverlayPosition() {
        overlayGeometry = .default
        if isWebcamEnabled {
            showOrUpdateOverlayPanel()
        }
    }

    func pickCaptureTarget() {
        errorMessage = nil
        let excludedIDs = overlayPanel.map { [$0.overlayWindowID] } ?? []
        Task {
            do {
                let target = try await picker.pick(excludedWindowIDs: excludedIDs)
                selectedTarget = target
                statusMessage = "Ready to record \(target.summary)"
                if isWebcamEnabled {
                    showOrUpdateOverlayPanel()
                }
            } catch ScreenCapturePickerError.cancelled {
                statusMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = outputDirectory
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            outputDirectory = url
        }
    }

    func startRecording() {
        guard canStart, let target = selectedTarget else { return }
        errorMessage = nil
        statusMessage = "Preparing capture & local speech model…"
        phase = .preparing

        startTask = Task {
            defer { startTask = nil }
            if let webcamTask {
                await webcamTask.value
            }
            let micGranted = await Permissions.requestMicrophoneAccess()
            guard micGranted else {
                phase = .idle
                statusMessage = nil
                errorMessage = "Microphone permission is required to record narration."
                return
            }

            var frameProcessorFactory: (@Sendable (EncodedDimensions) throws -> (@Sendable (CVPixelBuffer, CMTime) -> CVPixelBuffer))?
            var recordedGeometry: OverlayGeometry?

            if isWebcamEnabled {
                do {
                    try await webcamSource.start(deviceID: selectedCameraID)
                    showOrUpdateOverlayPanel()
                } catch {
                    phase = .idle
                    statusMessage = nil
                    errorMessage = "Could not start camera: \(error.localizedDescription)"
                    return
                }

                recordedGeometry = overlayGeometry
                let webcam = webcamSource
                let compositorBox = activeCompositor
                let geometryBox = liveOverlayGeometry
                frameProcessorFactory = { dims in
                    let latestGeometry = geometryBox.withLock { $0 }
                    let compositor = try FrameCompositor(dimensions: dims, geometry: latestGeometry)
                    compositorBox.withLock { $0 = compositor }
                    return { screenBuffer, _ in
                        guard let composed = try? compositor.composite(
                            screen: screenBuffer,
                            webcam: webcam.latestFrame
                        ) else {
                            return screenBuffer
                        }
                        return composed
                    }
                }
            }

            let config = CaptureConfiguration(
                target: target,
                outputDirectory: outputDirectory,
                preset: selectedPreset,
                resolution: selectedResolution,
                microphoneDeviceID: selectedMicrophoneID,
                includesSystemAudio: includesSystemAudio,
                store: store,
                overlayGeometry: recordedGeometry,
                frameProcessorFactory: frameProcessorFactory,
                onMicLevel: { [weak controller = self] level in
                    Task { @MainActor in
                        controller?.ingestMicLevel(level)
                    }
                }
            )
            let session = CaptureSession(configuration: config)
            session.onStreamError = { [weak controller = self] error in
                Task { @MainActor in
                    guard let controller else { return }
                    controller.errorMessage = error.localizedDescription
                    if controller.isRecording {
                        controller.stopRecording()
                    }
                }
            }

            do {
                let paths = try await session.start()
                activeSession = session
                let startedAt = Date()
                phase = .recording(startedAt: startedAt)
                elapsedSeconds = 0
                resetMicMeter()
                statusMessage = "Recording \(paths.videoURL.lastPathComponent)"
                startElapsedTimer(since: startedAt)
            } catch {
                activeCompositor.withLock { $0 = nil }
                phase = .idle
                statusMessage = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    func stopRecording() {
        Task {
            await stopRecordingAndWait()
        }
    }

    func stopRecordingAndWait() async {
        if let existingStop = stopTask {
            await existingStop.value
            return
        }
        guard isRecording, let session = activeSession else { return }
        let task = Task { @MainActor in
            phase = .finalizing
            statusMessage = "Finalizing video and transcript…"
            stopElapsedTimer()

            do {
                let result = try await session.stop()
                activeSession = nil
                activeCompositor.withLock { $0 = nil }
                lastResult = result
                phase = .idle
                resetMicMeter()
                reloadRecordings()
                selection = .recording(result.record.id)
                let wordCount = result.transcript.words.count
                statusMessage = "Saved \(result.record.outputPaths.videoURL.lastPathComponent) · \(wordCount) words"
                if let warning = result.transcriptionWarning {
                    errorMessage = "Transcription unavailable: \(warning)"
                }
            } catch {
                activeSession = nil
                activeCompositor.withLock { $0 = nil }
                phase = .idle
                resetMicMeter()
                statusMessage = nil
                errorMessage = error.localizedDescription
            }
        }
        stopTask = task
        await task.value
        stopTask = nil
    }

    func shutdown() async {
        if let startTask {
            await startTask.value
        }
        await stopRecordingAndWait()
        let pendingExports = Array(activeExportTasks.values)
        for exportTask in pendingExports {
            _ = await exportTask.value
        }
        hideOverlayPanel()
        await webcamSource.stop()
    }

    func revealInFinder(_ record: RecordingRecord) {
        let urls = record.outputPaths.allURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else {
            NSWorkspace.shared.activateFileViewerSelecting([record.outputPaths.directory])
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([record.outputPaths.videoURL])
    }

    func deleteRecording(_ record: RecordingRecord, trashFiles: Bool) {
        guard !isExporting(recordID: record.id) else {
            errorMessage = "Cannot delete a recording while it is exporting."
            return
        }
        do {
            if trashFiles {
                for url in record.outputPaths.allURLs where FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                }
            }
            try store.deleteRecord(id: record.id)
            if selection == .recording(record.id) {
                selection = .studio
            }
            reloadRecordings()
        } catch {
            errorMessage = "Could not delete recording: \(error.localizedDescription)"
        }
    }

    func updateRecordAfterExport(_ updated: RecordingRecord, selectNew: Bool) {
        reloadRecordings()
        if selectNew {
            selection = .recording(updated.id)
        }
    }

    private func showOrUpdateOverlayPanel() {
        var placement = overlayGeometry
        placement.isVisible = true
        overlayGeometry = placement

        if let panel = overlayPanel {
            panel.update(geometry: placement, captureRect: effectiveCaptureRect)
            let updatedGeometry = panel.geometry
            activeCompositor.withLock { $0?.geometry = updatedGeometry }
            return
        }

        let panel = WebcamOverlayPanel(
            session: webcamSource.session,
            captureRect: effectiveCaptureRect,
            geometry: placement
        ) { [weak self] updated in
            guard let self else { return }
            self.overlayGeometry = updated
            self.activeCompositor.withLock { $0?.geometry = updated }
        }
        overlayPanel = panel
        let initialGeometry = panel.geometry
        activeCompositor.withLock { $0?.geometry = initialGeometry }
    }

    private func hideOverlayPanel() {
        if let panel = overlayPanel {
            var hidden = overlayGeometry
            hidden.isVisible = false
            panel.update(geometry: hidden, captureRect: effectiveCaptureRect)
        }
    }

    private func ingestMicLevel(_ raw: Float) {
        guard isRecording else { return }
        let smoothed = raw > micLevel ? (micLevel * 0.35 + raw * 0.65) : (micLevel * 0.72 + raw * 0.28)
        micLevel = smoothed
        micLevelHistory.removeFirst()
        micLevelHistory.append(smoothed)
    }

    private func resetMicMeter() {
        micLevel = 0
        micLevelHistory = Array(repeating: 0, count: Self.levelHistoryCapacity)
    }

    private func startElapsedTimer(since startedAt: Date) {
        stopElapsedTimer()
        elapsedTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, self.isRecording else { break }
                self.elapsedSeconds = Date().timeIntervalSince(startedAt)
            }
        }
    }

    private func stopElapsedTimer() {
        elapsedTask?.cancel()
        elapsedTask = nil
    }
}
