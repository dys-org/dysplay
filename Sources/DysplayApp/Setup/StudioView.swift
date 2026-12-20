import DysplayCore
import SwiftUI

struct StudioView: View {
    @Bindable var controller: RecordingController

    var body: some View {
        VStack(spacing: 0) {
            detailToolbar
            Divider()

            Form {
                Section {
                    sourcePreviewRow
                }

                Section("Camera & Video") {
                    cameraRows

                    Picker("Output Resolution", selection: $controller.selectedResolution) {
                        Text("1080p").tag(OutputResolution.p1080)
                        Text("Native").tag(OutputResolution.native)
                    }
                    .pickerStyle(.segmented)
                    .disabled(controller.isBusy)
                }

                Section("Audio") {
                    Picker("Microphone", selection: $controller.selectedMicrophoneID) {
                        Text(defaultMicLabel).tag(String?.none)
                        ForEach(controller.availableMicrophones) { mic in
                            Text(mic.name).tag(Optional(mic.id))
                        }
                    }
                    .disabled(controller.isBusy)

                    Toggle("Include System Audio", isOn: $controller.includesSystemAudio)
                        .disabled(controller.isBusy)
                }

                if let error = controller.errorMessage {
                    Section {
                        StatusBannerView(message: error, isError: true)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()
            stickyFooter
        }
        .onAppear {
            controller.refreshDevices()
            controller.startPreRecordMicMonitor()
        }
        .onDisappear {
            controller.stopPreRecordMicMonitor()
        }
    }

    private var detailToolbar: some View {
        HStack {
            Text("New Recording")
                .font(.headline)
            Spacer()
            SettingsToolbarButton()
        }
        .padding(.horizontal, 20)
        .frame(height: 44)
    }

    private var sourcePreviewRow: some View {
        HStack(spacing: 14) {
            sourceSchematic
                .frame(width: 86, height: 54)

            VStack(alignment: .leading, spacing: 3) {
                Text(controller.selectedTarget?.summary ?? "No screen or window selected")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(controller.selectedTarget == nil ? .secondary : .primary)
                    .lineLimit(1)

                Text(sourceSpecsLine)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button(controller.selectedTarget == nil ? "Select Source…" : "Change Source…") {
                controller.pickCaptureTarget()
            }
            .disabled(controller.isBusy)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var cameraRows: some View {
        let hasCamera = !controller.availableCameras.isEmpty
        Toggle(isOn: Binding(
            get: { controller.isWebcamEnabled },
            set: { controller.setWebcamEnabled($0) }
        )) {
            Text("Floating Circular Webcam")
            if !hasCamera {
                Text("No camera detected")
            }
        }
        .disabled(controller.isBusy || (!hasCamera && !controller.isWebcamEnabled))

        if hasCamera {
            LabeledContent("Camera") {
                HStack(spacing: 8) {
                    Picker("Camera", selection: Binding(
                        get: { controller.selectedCameraID },
                        set: { controller.selectCamera($0) }
                    )) {
                        Text(defaultCameraLabel).tag(String?.none)
                        ForEach(controller.availableCameras) { camera in
                            Text(camera.name).tag(Optional(camera.id))
                        }
                    }
                    .labelsHidden()
                    .disabled(controller.isBusy)

                    if controller.isWebcamEnabled {
                        Button("Reset") {
                            controller.resetOverlayPosition()
                        }
                        .controlSize(.small)
                        .help("Reset webcam bubble position")
                    }
                }
            }
        } else {
            LabeledContent("Camera") {
                Button("Refresh") {
                    controller.refreshDevices()
                }
                .controlSize(.small)
            }
        }
    }

    private var sourceSchematic: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color.accentColor.opacity(controller.selectedTarget == nil ? 0.08 : 0.22),
                            Color(nsColor: .windowBackgroundColor).opacity(0.9),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.8), lineWidth: 1)
                )
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 4) {
                        if controller.selectedTarget?.targetKind == .display {
                            Image(systemName: "display")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.secondary)
                        } else {
                            RoundedRectangle(cornerRadius: 1.5).fill(Color.primary.opacity(0.28)).frame(width: 30, height: 3)
                            RoundedRectangle(cornerRadius: 1.5).fill(Color.primary.opacity(0.18)).frame(width: 54, height: 3)
                            RoundedRectangle(cornerRadius: 1.5).fill(Color.primary.opacity(0.14)).frame(width: 44, height: 3)
                            RoundedRectangle(cornerRadius: 1.5).fill(Color.primary.opacity(0.12)).frame(width: 36, height: 3)
                        }
                    }
                    .padding(7)
                }

            if controller.isWebcamEnabled {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 14, height: 14)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1.25))
                    .padding(4)
            }
        }
    }

    private var sourceSpecsLine: String {
        let kind: String
        if let target = controller.selectedTarget {
            kind = target.targetKind == .window ? "Window" : "Display"
        } else {
            kind = "Source"
        }
        let dimsText = controller.resolvedOutputDimensions.map { "\($0.width)×\($0.height)" }
            ?? controller.selectedResolution.displayName
        let countdownText = controller.countdownSeconds > 0
            ? "\(controller.countdownSeconds)s countdown"
            : "instant start"
        return "\(kind) · \(dimsText) · 30 fps · \(controller.selectedPreset.displayName) · \(countdownText)"
    }

    private var stickyFooter: some View {
        HStack(spacing: 12) {
            if controller.isRecording || controller.phase == .finalizing {
                HStack(spacing: 8) {
                    Circle()
                        .fill(.red)
                        .frame(width: 8, height: 8)
                    Text(controller.phase == .finalizing ? "Finalizing…" : TimeFormatting.clock(controller.elapsedSeconds))
                        .font(.callout.weight(.semibold).monospacedDigit())
                }

                CompactMicBarsView(level: controller.micLevel, barCount: 5)
                    .frame(width: 26, height: 14)

                Spacer()

                Button(role: .destructive) {
                    controller.stopRecording()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(controller.phase == .finalizing)
                .keyboardShortcut(".", modifiers: .command)
            } else if case let .countdown(remaining) = controller.phase {
                Text("Starting in \(remaining)…")
                    .font(.callout.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)

                Spacer()

                Button("Cancel") {
                    controller.cancelCountdown()
                }
            } else {
                if controller.isPreRecordMicLive {
                    HStack(spacing: 7) {
                        Image(systemName: controller.preRecordMicLevel > 0.04 ? "mic.fill" : "mic")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text("Mic live")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        CompactMicBarsView(level: controller.preRecordMicLevel, barCount: 5)
                            .frame(width: 24, height: 12)
                    }
                } else {
                    Button {
                        controller.enablePreRecordMicMonitor()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "mic")
                                .font(.system(size: 12, weight: .medium))
                            Text("Test mic")
                                .font(.caption)
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Enable live microphone level preview")
                }

                Spacer()

                Button {
                    controller.startRecording()
                } label: {
                    Label(
                        controller.phase == .preparing ? "Starting…" : "Record",
                        systemImage: "record.circle.fill"
                    )
                    .font(.body.weight(.semibold))
                    .frame(minWidth: 92)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)
                .disabled(!controller.canStart)
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .help("Start Recording (⇧⌘R)")
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 54)
        .background(.bar)
    }

    private var defaultCameraLabel: String {
        if let name = controller.defaultCameraName {
            return "Default Camera (\(name))"
        }
        return "Default Camera"
    }

    private var defaultMicLabel: String {
        if let name = controller.defaultMicrophoneName {
            return "System Default (\(name))"
        }
        return "System Default"
    }
}
