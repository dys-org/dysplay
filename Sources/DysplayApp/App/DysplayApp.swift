import AppKit
import DysplayCore
import SwiftUI

@main
struct DysplayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var controller = RecordingController()

    var body: some Scene {
        WindowGroup("Dysplay") {
            RecordingHarnessView(controller: controller)
                .frame(minWidth: 540, minHeight: 440)
                .onAppear {
                    appDelegate.controller = controller
                }
        }
        .windowResizability(.contentMinSize)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var controller: RecordingController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller, controller.isRecording else {
            return .terminateNow
        }
        Task { @MainActor in
            await controller.stopRecordingAndWait()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

private struct RecordingHarnessView: View {
    @Bindable var controller: RecordingController

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Dysplay")
                        .font(.title.bold())
                    Text("Phase 1 Recording Spine")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if controller.isRecording {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(.red)
                            .frame(width: 10, height: 10)
                        Text(formatDuration(controller.elapsedSeconds))
                            .font(.title3.monospacedDigit())
                    }
                }
            }

            Form {
                LabeledContent("Capture Source") {
                    HStack {
                        Text(controller.selectedTarget?.summary ?? "None selected")
                            .foregroundStyle(controller.selectedTarget == nil ? .secondary : .primary)
                        Spacer()
                        Button("Pick Screen or Window…") {
                            controller.pickCaptureTarget()
                        }
                        .disabled(controller.phase != .idle)
                    }
                }

                Picker("Microphone", selection: $controller.selectedMicrophoneID) {
                    Text("System Default").tag(String?.none)
                    ForEach(controller.availableMicrophones) { mic in
                        Text(mic.name).tag(Optional(mic.id))
                    }
                }
                .disabled(controller.phase != .idle)

                Toggle("Include System Audio", isOn: $controller.includesSystemAudio)
                    .disabled(controller.phase != .idle)

                Picker("Quality Preset", selection: $controller.selectedPreset) {
                    ForEach(QualityPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(controller.phase != .idle)

                LabeledContent("Output Folder") {
                    HStack {
                        Text(controller.outputDirectory.path)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Choose…") {
                            controller.chooseOutputFolder()
                        }
                        .disabled(controller.phase != .idle)
                    }
                }
            }
            .formStyle(.grouped)

            HStack(spacing: 12) {
                if controller.isRecording {
                    Button(role: .destructive) {
                        controller.stopRecording()
                    } label: {
                        Label("Stop Recording", systemImage: "stop.circle.fill")
                    }
                    .controlSize(.large)
                } else {
                    Button {
                        controller.startRecording()
                    } label: {
                        Label(
                            controller.phase == .preparing ? "Starting…" : "Start Recording",
                            systemImage: "record.circle"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!controller.canStart)
                }

                if controller.lastResult != nil {
                    Button("Reveal in Finder") {
                        controller.revealLastRecordingInFinder()
                    }
                }
            }

            if let status = controller.statusMessage {
                Text(status)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let error = controller.errorMessage {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            if let result = controller.lastResult {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Last Recording")
                        .font(.headline)
                    Text("Video: \(result.record.outputPaths.videoURL.lastPathComponent) (\(result.record.width)×\(result.record.height), \(result.writerStats.videoFramesWritten) frames)")
                        .font(.caption)
                    Text("Transcript: \(result.transcript.plainText.isEmpty ? "(empty)" : result.transcript.plainText)")
                        .font(.caption)
                        .lineLimit(3)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            }

            Spacer()
        }
        .padding(20)
        .onAppear {
            controller.refreshDevices()
        }
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let minutes = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", minutes, secs)
    }
}
