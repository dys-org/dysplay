import DysplayCore
import SwiftUI

struct StudioView: View {
    @Bindable var controller: RecordingController

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    header

                    VStack(alignment: .leading, spacing: 14) {
                        captureSection
                        cameraSection
                        audioSection
                        outputSection
                    }

                    if let error = controller.errorMessage {
                        StatusBannerView(message: error, isError: true)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }

            Divider()

            stickyActionFooter
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            controller.refreshDevices()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("New Recording")
                .font(.title2.weight(.semibold))
            Text("Capture your screen or a single window with automatic local transcription.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var stickyActionFooter: some View {
        VStack(spacing: 10) {
            if controller.isRecording || controller.phase == .finalizing {
                HStack(spacing: 12) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(.red)
                            .frame(width: 9, height: 9)
                        Text(controller.phase == .finalizing ? "Finalizing…" : TimeFormatting.clock(controller.elapsedSeconds))
                            .font(.title3.weight(.semibold).monospacedDigit())
                    }

                    MicLevelMeterView(
                        level: controller.micLevel,
                        history: controller.micLevelHistory
                    )

                    Button(role: .destructive) {
                        controller.stopRecording()
                    } label: {
                        Label("Stop Recording", systemImage: "stop.circle.fill")
                            .frame(minWidth: 144)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.large)
                    .disabled(controller.phase == .finalizing)
                    .keyboardShortcut(".", modifiers: .command)
                }
            } else {
                HStack(spacing: 14) {
                    HStack(spacing: 8) {
                        Image(systemName: controller.selectedTarget == nil ? "circle.dashed" : "checkmark.circle.fill")
                            .foregroundStyle(controller.selectedTarget == nil ? Color.secondary : Color.green)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(footerHeadline)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                            if let subtitle = footerSubtitle {
                                Text(subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }

                    Spacer(minLength: 8)

                    Button {
                        controller.startRecording()
                    } label: {
                        Label(
                            controller.phase == .preparing ? "Starting…" : "Start Recording",
                            systemImage: "record.circle"
                        )
                        .frame(minWidth: 152)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!controller.canStart)
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
    }

    private var footerHeadline: String {
        if let target = controller.selectedTarget {
            return "Ready to record \(target.summary)"
        }
        return "Select a screen or window to begin"
    }

    private var footerSubtitle: String? {
        if let dims = controller.resolvedOutputDimensions {
            return "Output \(dims.width)×\(dims.height) · 30 fps · \(controller.selectedPreset.displayName)"
        }
        return controller.statusMessage
    }

    private var captureSection: some View {
        settingsGroup("Capture") {
            HStack(spacing: 12) {
                Image(systemName: controller.selectedTarget?.targetKind == .window ? "macwindow" : "display")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(controller.selectedTarget == nil ? .secondary : Color.accentColor)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text(controller.selectedTarget?.summary ?? "No screen or window selected")
                        .font(.body.weight(controller.selectedTarget == nil ? .regular : .medium))
                        .foregroundStyle(controller.selectedTarget == nil ? .secondary : .primary)
                    Text(controller.selectedTarget == nil
                         ? "Choose a display or single application window to record."
                         : "30 fps constant frame rate · cursor visible")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                Button(controller.selectedTarget == nil ? "Select Source…" : "Change…") {
                    controller.pickCaptureTarget()
                }
                .disabled(controller.isBusy)
            }
        }
    }

    private var cameraSection: some View {
        let hasCamera = !controller.availableCameras.isEmpty
        return settingsGroup("Camera Overlay") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Toggle(isOn: Binding(
                        get: { controller.isWebcamEnabled },
                        set: { controller.setWebcamEnabled($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Floating circular webcam")
                                .font(.body)
                            Text(hasCamera
                                 ? "Drag to reposition anywhere; hover edges to resize even while recording."
                                 : "No camera detected. Connect a camera or enable Continuity Camera.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.switch)
                    .disabled(controller.isBusy || (!hasCamera && !controller.isWebcamEnabled))

                    if !hasCamera {
                        Button("Refresh") {
                            controller.refreshDevices()
                        }
                        .controlSize(.small)
                    }
                }

                if controller.isWebcamEnabled {
                    Divider()
                    HStack(spacing: 12) {
                        Picker("Camera", selection: Binding(
                            get: { controller.selectedCameraID },
                            set: { controller.selectCamera($0) }
                        )) {
                            Text(defaultCameraLabel).tag(String?.none)
                            ForEach(controller.availableCameras) { camera in
                                Text(camera.name).tag(Optional(camera.id))
                            }
                        }
                        .disabled(controller.isBusy)

                        Spacer(minLength: 8)

                        Button("Reset Bubble") {
                            controller.resetOverlayPosition()
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private var audioSection: some View {
        settingsGroup("Audio") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Microphone", selection: $controller.selectedMicrophoneID) {
                    Text(defaultMicLabel).tag(String?.none)
                    ForEach(controller.availableMicrophones) { mic in
                        Text(mic.name).tag(Optional(mic.id))
                    }
                }
                .disabled(controller.isBusy)

                Divider()

                Toggle(isOn: $controller.includesSystemAudio) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Include system audio")
                        Text("Mixes app audio with your microphone into one 48 kHz AAC track.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .disabled(controller.isBusy)
            }
        }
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

    private var outputSection: some View {
        settingsGroup("Output") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    Text("Resolution")
                    Spacer(minLength: 8)
                    Picker("Resolution", selection: $controller.selectedResolution) {
                        ForEach(OutputResolution.allCases) { resolution in
                            Text(resolution.displayName).tag(resolution)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                    .disabled(controller.isBusy)
                }

                Text(resolutionHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Divider()

                HStack(alignment: .center, spacing: 12) {
                    Text("Quality")
                    Spacer(minLength: 8)
                    Picker("Quality", selection: $controller.selectedPreset) {
                        ForEach(QualityPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                    .disabled(controller.isBusy)
                }

                Text(controller.selectedPreset == .standard
                     ? "H.264 (avc1) · broadest playback compatibility across browsers and chat apps."
                     : "HEVC (hvc1) · smaller files for Dropbox and long demos on Apple Silicon.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Divider()

                HStack(spacing: 10) {
                    Image(systemName: "folder")
                        .foregroundStyle(.secondary)
                    Text(controller.outputDirectory.path)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Button("Choose…") {
                        controller.chooseOutputFolder()
                    }
                    .disabled(controller.isBusy)
                }
            }
        }
    }

    private var resolutionHint: String {
        if let dims = controller.resolvedOutputDimensions {
            return controller.selectedResolution == .p1080
                ? "Capped to 1080p · records at \(dims.width)×\(dims.height) for much smaller files."
                : "Native source resolution · records at \(dims.width)×\(dims.height)."
        }
        return controller.selectedResolution == .p1080
            ? "Caps output at 1920×1080 (aspect ratio preserved) to keep file sizes small."
            : "Matches your captured display or window resolution."
    }

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .surfacePanel()
        }
    }
}
