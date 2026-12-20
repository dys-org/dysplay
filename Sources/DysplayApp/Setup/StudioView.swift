import DysplayCore
import SwiftUI

struct StudioView: View {
    @Bindable var controller: RecordingController

    var body: some View {
        VStack(spacing: 0) {
            detailToolbar
            Divider()

            VStack(alignment: .leading, spacing: 18) {
                sourcePreviewCard
                cameraAndVideoGroup
                audioGroup

                if let error = controller.errorMessage {
                    StatusBannerView(message: error, isError: true)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 16)
            .frame(maxWidth: 680, maxHeight: .infinity, alignment: .topLeading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            Divider()
            stickyFooter
        }
        .background(Color(nsColor: .windowBackgroundColor))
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

    private var sourcePreviewCard: some View {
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
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
        )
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

    private var cameraAndVideoGroup: some View {
        let hasCamera = !controller.availableCameras.isEmpty
        return SettingsGroupSection(title: "Camera & Video") {
            HStack(spacing: 10) {
                Text("Floating Circular Webcam")
                    .font(.body)
                Spacer(minLength: 8)

                if hasCamera {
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
                    .frame(maxWidth: 210)
                    .disabled(controller.isBusy)

                    if controller.isWebcamEnabled {
                        Button("Reset") {
                            controller.resetOverlayPosition()
                        }
                        .controlSize(.small)
                        .help("Reset webcam bubble position")
                    }
                } else {
                    Text("No camera")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Refresh") {
                        controller.refreshDevices()
                    }
                    .controlSize(.small)
                }

                Toggle("", isOn: Binding(
                    get: { controller.isWebcamEnabled },
                    set: { controller.setWebcamEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(controller.isBusy || (!hasCamera && !controller.isWebcamEnabled))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            HStack(spacing: 12) {
                Text("Output Resolution")
                    .font(.body)
                Spacer(minLength: 8)
                Picker("Output Resolution", selection: $controller.selectedResolution) {
                    Text("1080p").tag(OutputResolution.p1080)
                    Text("Native").tag(OutputResolution.native)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 160)
                .disabled(controller.isBusy)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private var audioGroup: some View {
        SettingsGroupSection(title: "Audio") {
            HStack(spacing: 12) {
                Text("Microphone")
                    .font(.body)
                Spacer(minLength: 8)
                Picker("Microphone", selection: $controller.selectedMicrophoneID) {
                    Text(defaultMicLabel).tag(String?.none)
                    ForEach(controller.availableMicrophones) { mic in
                        Text(mic.name).tag(Optional(mic.id))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 240)
                .disabled(controller.isBusy)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            HStack(spacing: 12) {
                Text("Include System Audio")
                    .font(.body)
                Spacer(minLength: 8)
                Toggle("", isOn: $controller.includesSystemAudio)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(controller.isBusy)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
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
                HStack(spacing: 7) {
                    Image(systemName: controller.preRecordMicLevel > 0.04 ? "mic.fill" : "mic")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(controller.isPreRecordMicLive ? .secondary : .tertiary)
                    Text(controller.isPreRecordMicLive ? "Mic live" : "Mic ready")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if controller.isPreRecordMicLive {
                        CompactMicBarsView(level: controller.preRecordMicLevel, barCount: 5)
                            .frame(width: 24, height: 12)
                    }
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
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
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
