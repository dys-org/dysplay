import AppKit
import DysplayCore
import Foundation
import Observation

enum RecordingPhase: Equatable {
    case idle
    case preparing
    case recording(startedAt: Date)
    case finalizing
}

@MainActor
@Observable
final class RecordingController {
    var selectedTarget: SelectedCaptureTarget?
    var availableMicrophones: [AudioInputDevice] = []
    var selectedMicrophoneID: String?
    var includesSystemAudio = false
    var selectedPreset: QualityPreset = .standard
    var outputDirectory: URL
    var phase: RecordingPhase = .idle
    var elapsedSeconds: TimeInterval = 0
    var statusMessage: String?
    var errorMessage: String?
    var lastResult: CaptureResult?

    private let picker = ScreenCapturePicker()
    private var activeSession: CaptureSession?
    private var elapsedTask: Task<Void, Never>?

    init() {
        let movies = FileManager.default
            .urls(for: .moviesDirectory, in: .userDomainMask)
            .first ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Movies", isDirectory: true)
        self.outputDirectory = movies.appendingPathComponent("Dysplay", isDirectory: true)
        self.availableMicrophones = Permissions.availableMicrophones()
    }

    var isRecording: Bool {
        if case .recording = phase { return true }
        return false
    }

    var canStart: Bool {
        phase == .idle && selectedTarget != nil
    }

    func refreshDevices() {
        availableMicrophones = Permissions.availableMicrophones()
        if let selectedMicrophoneID,
           !availableMicrophones.contains(where: { $0.id == selectedMicrophoneID }) {
            self.selectedMicrophoneID = nil
        }
    }

    func pickCaptureTarget() {
        errorMessage = nil
        Task {
            do {
                let target = try await picker.pick()
                selectedTarget = target
                statusMessage = "Selected \(target.summary)"
            } catch ScreenCapturePickerError.cancelled {
                statusMessage = "Selection cancelled."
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
        statusMessage = "Preparing recording & speech model…"
        phase = .preparing

        Task {
            let micGranted = await Permissions.requestMicrophoneAccess()
            guard micGranted else {
                phase = .idle
                statusMessage = nil
                errorMessage = "Microphone permission is required to record narration."
                return
            }

            let config = CaptureConfiguration(
                target: target,
                outputDirectory: outputDirectory,
                preset: selectedPreset,
                microphoneDeviceID: selectedMicrophoneID,
                includesSystemAudio: includesSystemAudio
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
                statusMessage = "Recording to \(paths.videoURL.lastPathComponent)"
                startElapsedTimer(since: startedAt)
            } catch {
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
        guard isRecording, let session = activeSession else { return }
        phase = .finalizing
        statusMessage = "Finalizing MP4 and transcript…"
        stopElapsedTimer()

        do {
            let result = try await session.stop()
            activeSession = nil
            lastResult = result
            phase = .idle
            let wordCount = result.transcript.words.count
            statusMessage = "Saved \(result.record.outputPaths.videoURL.lastPathComponent) (\(wordCount) words transcribed)"
            if let warning = result.transcriptionWarning {
                errorMessage = "Transcription unavailable: \(warning)"
            }
        } catch {
            activeSession = nil
            phase = .idle
            statusMessage = nil
            errorMessage = error.localizedDescription
        }
    }

    func revealLastRecordingInFinder() {
        guard let url = lastResult?.record.outputPaths.videoURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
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
