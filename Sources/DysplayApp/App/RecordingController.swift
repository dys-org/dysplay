import AppKit
import AVFoundation
import CoreMedia
import DysplayCore
import Foundation
import Observation
import os

enum RecordingPhase: Equatable {
    case idle
    case countdown(remaining: Int)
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
    private static let autoHideDefaultsKey = "Dysplay.autoHideWindowOnRecord"
    private static let countdownDefaultsKey = "Dysplay.countdownSeconds"
    private static let showBorderDefaultsKey = "Dysplay.showCaptureBorder"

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
            if isPreRecordMonitoringActive && phase == .idle {
                preRecordMicMonitor?.start(deviceID: selectedMicrophoneID)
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
    var selectedResolution: OutputResolution = .p1080 {
        didSet {
            UserDefaults.standard.set(selectedResolution.rawValue, forKey: Self.resolutionDefaultsKey)
        }
    }
    var autoHideWindowOnRecord: Bool = true {
        didSet {
            UserDefaults.standard.set(autoHideWindowOnRecord, forKey: Self.autoHideDefaultsKey)
        }
    }
    var countdownSeconds: Int = 3 {
        didSet {
            UserDefaults.standard.set(countdownSeconds, forKey: Self.countdownDefaultsKey)
        }
    }
    var showCaptureBorder: Bool = true {
        didSet {
            UserDefaults.standard.set(showCaptureBorder, forKey: Self.showBorderDefaultsKey)
            syncCaptureBorderVisibility()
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
    var preRecordMicLevel: Float = 0
    var isPreRecordMicLive = false
    var activeMicrophoneMode: AVCaptureDevice.MicrophoneMode = AVCaptureDevice.activeMicrophoneMode
    var statusMessage: String?
    var errorMessage: String?
    var lastResult: CaptureResult?

    weak var mainWindow: NSWindow?

    let store = AppSupportStore()

    private let picker = ScreenCapturePicker()
    private let webcamSource = WebcamSource()
    private var overlayPanel: WebcamOverlayPanel?
    private var hudPanel: RecordingHUDPanel?
    private var captureBorderPanel: CaptureBorderPanel?
    private var countdownPanel: CountdownOverlayPanel?
    private var preRecordMicMonitor: PreRecordMicMonitor?
    private var isPreRecordMonitoringActive = false
    private var didHideMainWindowForRecording = false
    private var appActiveObserver: NSObjectProtocol?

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
    private(set) var unsavedEditRecordIDs: Set<UUID> = []
    private var activeExportTasks: [UUID: Task<RecordingRecord?, Never>] = [:]

    init() {
        let defaults = UserDefaults.standard
        if let savedPath = defaults.string(forKey: Self.outputDirectoryDefaultsKey),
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
        self.preferredMicrophoneID = defaults.string(forKey: Self.microphoneDefaultsKey)
        if let savedMic = self.preferredMicrophoneID,
           self.availableMicrophones.contains(where: { $0.id == savedMic }) {
            self.selectedMicrophoneID = savedMic
        }
        if let rawPreset = defaults.string(forKey: Self.presetDefaultsKey),
           let savedPreset = QualityPreset(rawValue: rawPreset) {
            self.selectedPreset = savedPreset
        }
        if let rawResolution = defaults.string(forKey: Self.resolutionDefaultsKey),
           let savedResolution = OutputResolution(rawValue: rawResolution) {
            self.selectedResolution = savedResolution
        }
        if defaults.object(forKey: Self.autoHideDefaultsKey) != nil {
            self.autoHideWindowOnRecord = defaults.bool(forKey: Self.autoHideDefaultsKey)
        }
        if defaults.object(forKey: Self.countdownDefaultsKey) != nil {
            let saved = defaults.integer(forKey: Self.countdownDefaultsKey)
            self.countdownSeconds = [0, 3, 5].contains(saved) ? saved : 3
        }
        if defaults.object(forKey: Self.showBorderDefaultsKey) != nil {
            self.showCaptureBorder = defaults.bool(forKey: Self.showBorderDefaultsKey)
        }
        self.appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.activeMicrophoneMode = AVCaptureDevice.activeMicrophoneMode
            }
        }
        reloadRecordings()
    }

    var isRecording: Bool {
        if case .recording = phase { return true }
        return false
    }

    var isCountingDown: Bool {
        if case .countdown = phase { return true }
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

    private var allOverlayWindowIDs: [CGWindowID] {
        var ids: [CGWindowID] = []
        if let panel = overlayPanel { ids.append(panel.overlayWindowID) }
        if let hud = hudPanel { ids.append(hud.overlayWindowID) }
        if let border = captureBorderPanel { ids.append(border.overlayWindowID) }
        if let countdown = countdownPanel { ids.append(countdown.overlayWindowID) }
        return ids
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
        activeMicrophoneMode = AVCaptureDevice.activeMicrophoneMode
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

    func startPreRecordMicMonitor() {
        isPreRecordMonitoringActive = true
        guard phase == .idle, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            isPreRecordMicLive = false
            return
        }
        if preRecordMicMonitor == nil {
            preRecordMicMonitor = PreRecordMicMonitor(
                onLevel: { [weak self] raw in
                    Task { @MainActor [weak self] in
                        guard let self, self.phase == .idle else { return }
                        let smoothed = raw > self.preRecordMicLevel
                            ? (self.preRecordMicLevel * 0.35 + raw * 0.65)
                            : (self.preRecordMicLevel * 0.72 + raw * 0.28)
                        self.preRecordMicLevel = smoothed
                    }
                },
                onRunningChanged: { [weak self] running in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.isPreRecordMicLive = running && self.phase == .idle
                    }
                }
            )
        }
        preRecordMicMonitor?.start(deviceID: selectedMicrophoneID)
    }

    func stopPreRecordMicMonitor() {
        isPreRecordMonitoringActive = false
        preRecordMicMonitor?.stop()
        isPreRecordMicLive = false
        preRecordMicLevel = 0
    }

    func enablePreRecordMicMonitor() {
        Task { @MainActor in
            let granted = await Permissions.requestMicrophoneAccess()
            if granted {
                guard isPreRecordMonitoringActive, phase == .idle else { return }
                startPreRecordMicMonitor()
            } else {
                errorMessage = "Microphone permission is required. Enable it in System Settings → Privacy & Security → Microphone."
            }
        }
    }

    func openSystemMicrophoneModes() {
        AVCaptureDevice.showSystemUserInterface(.microphoneModes)
    }

    func toggleCaptureBorder() {
        showCaptureBorder.toggle()
    }

    func isExporting(recordID: UUID) -> Bool {
        activeExportRecordIDs.contains(recordID)
    }

    func hasUnsavedEdits(recordID: UUID) -> Bool {
        unsavedEditRecordIDs.contains(recordID)
    }

    func setHasUnsavedEdits(_ hasEdits: Bool, for recordID: UUID) {
        if hasEdits {
            unsavedEditRecordIDs.insert(recordID)
        } else {
            unsavedEditRecordIDs.remove(recordID)
        }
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
        ensureOverlayPanelsCreated()
        let excludedIDs = allOverlayWindowIDs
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

    func cancelCountdown() {
        guard isCountingDown else { return }
        startTask?.cancel()
        startTask = nil
        returnToIdle(error: nil, restoreWindow: didHideMainWindowForRecording)
    }

    func startRecording() {
        guard canStart, let target = selectedTarget else { return }
        errorMessage = nil
        statusMessage = "Preparing capture…"
        phase = .preparing
        preRecordMicMonitor?.stop()
        isPreRecordMicLive = false
        preRecordMicLevel = 0

        let countdown = countdownSeconds
        let shouldAutoHide = autoHideWindowOnRecord

        startTask = Task {
            defer { startTask = nil }
            if let webcamTask {
                await webcamTask.value
            }
            let micGranted = await Permissions.requestMicrophoneAccess()
            guard micGranted else {
                returnToIdle(
                    error: "Microphone permission is required to record narration.",
                    restoreWindow: false
                )
                return
            }

            if shouldAutoHide {
                hideMainWindowForRecording()
            }

            if countdown > 0 {
                if showCaptureBorder {
                    showCaptureBorderOverlay(for: target)
                }
                showCountdownOverlay(for: target)
                for tick in stride(from: countdown, through: 1, by: -1) {
                    phase = .countdown(remaining: tick)
                    do {
                        try await Task.sleep(for: .seconds(1))
                    } catch {
                        returnToIdle(error: nil, restoreWindow: didHideMainWindowForRecording)
                        return
                    }
                }
                countdownPanel?.hide()
            }

            statusMessage = "Preparing capture & local speech model…"
            phase = .preparing
            showRecordingHUD(for: target)

            var frameProcessorFactory: (@Sendable (EncodedDimensions) throws -> (@Sendable (CVPixelBuffer, CMTime) -> CVPixelBuffer))?
            var recordedGeometry: OverlayGeometry?

            if isWebcamEnabled {
                do {
                    try await webcamSource.start(deviceID: selectedCameraID)
                    showOrUpdateOverlayPanel()
                } catch {
                    returnToIdle(
                        error: "Could not start camera: \(error.localizedDescription)",
                        restoreWindow: didHideMainWindowForRecording
                    )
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
                showRecordingHUD(for: target)
                syncCaptureBorderVisibility()
            } catch {
                activeCompositor.withLock { $0 = nil }
                returnToIdle(
                    error: error.localizedDescription,
                    restoreWindow: didHideMainWindowForRecording
                )
            }
        }
    }

    func stopRecording() {
        Task {
            await stopRecordingAndWait()
        }
    }

    func stopRecordingAndWait() async {
        if isCountingDown {
            cancelCountdown()
            return
        }
        if let existingStop = stopTask {
            await existingStop.value
            return
        }
        guard isRecording, let session = activeSession else { return }
        let task = Task { @MainActor in
            phase = .finalizing
            statusMessage = "Finalizing video and transcript…"
            stopElapsedTimer()
            captureBorderPanel?.hide()

            do {
                let result = try await session.stop()
                activeSession = nil
                activeCompositor.withLock { $0 = nil }
                hudPanel?.hide()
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
                restoreMainWindow()
            } catch {
                activeSession = nil
                activeCompositor.withLock { $0 = nil }
                returnToIdle(error: error.localizedDescription, restoreWindow: true)
            }
        }
        stopTask = task
        await task.value
        stopTask = nil
    }

    func shutdown() async {
        if isCountingDown {
            cancelCountdown()
        }
        if let startTask {
            await startTask.value
        }
        await stopRecordingAndWait()
        let pendingExports = Array(activeExportTasks.values)
        for exportTask in pendingExports {
            _ = await exportTask.value
        }
        stopPreRecordMicMonitor()
        countdownPanel?.hide()
        hudPanel?.hide()
        captureBorderPanel?.hide()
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

    func renameRecording(_ record: RecordingRecord, to newTitle: String) {
        guard !isExporting(recordID: record.id) else {
            errorMessage = "Cannot rename a recording while it is exporting."
            return
        }
        guard !hasUnsavedEdits(recordID: record.id) else {
            errorMessage = "Save or reset unsaved edits before renaming."
            return
        }
        do {
            _ = try AtomicFileReplacer(store: store).rename(recording: record, to: newTitle)
            errorMessage = nil
            reloadRecordings()
        } catch {
            errorMessage = "Could not rename recording: \(error.localizedDescription)"
        }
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

    @discardableResult
    func showMainWindow() -> Bool {
        didHideMainWindowForRecording = false
        NSApp.activate(ignoringOtherApps: true)
        guard let mainWindow = mainAppWindow() else { return false }
        mainWindow.makeKeyAndOrderFront(nil)
        return true
    }

    private func hideMainWindowForRecording() {
        let windowsToHide = NSApp.windows.filter { window in
            window.isVisible && window.canBecomeMain && !(window is NSPanel)
        }
        guard !windowsToHide.isEmpty else { return }
        didHideMainWindowForRecording = true
        for window in windowsToHide {
            window.orderOut(nil)
        }
    }

    private func restoreMainWindow() {
        showMainWindow()
    }

    private func mainAppWindow() -> NSWindow? {
        if let mainWindow {
            return mainWindow
        }
        return NSApp.windows.first { window in
            window.canBecomeMain && !(window is NSPanel) && window.identifier?.rawValue.contains("Settings") != true
        }
    }

    private func returnToIdle(error: String?, restoreWindow: Bool) {
        countdownPanel?.hide()
        hudPanel?.hide()
        captureBorderPanel?.hide()
        phase = .idle
        resetMicMeter()
        statusMessage = nil
        errorMessage = error
        if restoreWindow {
            restoreMainWindow()
        }
        if isPreRecordMonitoringActive {
            startPreRecordMicMonitor()
        }
    }

    private func ensureOverlayPanelsCreated() {
        if hudPanel == nil {
            hudPanel = RecordingHUDPanel(controller: self)
        }
        if captureBorderPanel == nil {
            captureBorderPanel = CaptureBorderPanel()
        }
        if countdownPanel == nil {
            countdownPanel = CountdownOverlayPanel(controller: self) { [weak self] in
                self?.cancelCountdown()
            }
        }
    }

    private func showRecordingHUD(for target: SelectedCaptureTarget) {
        ensureOverlayPanelsCreated()
        hudPanel?.show(onTargetRect: target.contentRect)
    }

    private func showCountdownOverlay(for target: SelectedCaptureTarget) {
        ensureOverlayPanelsCreated()
        countdownPanel?.show(centeredOn: target.contentRect)
    }

    private func showCaptureBorderOverlay(for target: SelectedCaptureTarget) {
        ensureOverlayPanelsCreated()
        captureBorderPanel?.show(
            around: target.contentRect,
            isDisplayTarget: target.targetKind == .display
        )
    }

    private func syncCaptureBorderVisibility() {
        guard isRecording || isCountingDown, let target = selectedTarget else {
            captureBorderPanel?.hide()
            return
        }
        if showCaptureBorder {
            showCaptureBorderOverlay(for: target)
        } else {
            captureBorderPanel?.hide()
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
    }

    private func resetMicMeter() {
        micLevel = 0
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
