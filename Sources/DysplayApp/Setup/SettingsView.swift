import AVFoundation
import DysplayCore
import SwiftUI

struct SettingsView: View {
    @Bindable var controller: RecordingController

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsGroupSection(title: "Recording Behavior") {
                settingsRow(
                    title: "Auto-hide window on record",
                    subtitle: "Reopens straight into Editor when you stop"
                ) {
                    Toggle("", isOn: $controller.autoHideWindowOnRecord)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                Divider()

                settingsRow(title: "Countdown") {
                    Picker("Countdown", selection: $controller.countdownSeconds) {
                        Text("Off").tag(0)
                        Text("3s").tag(3)
                        Text("5s").tag(5)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 150)
                }

                Divider()

                settingsRow(
                    title: "Corner-bracket capture border",
                    subtitle: "Subtle non-captured markers at target corners"
                ) {
                    Toggle("", isOn: $controller.showCaptureBorder)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }

            SettingsGroupSection(title: "Output & Audio") {
                settingsRow(title: "Quality Preset") {
                    Picker("Quality Preset", selection: $controller.selectedPreset) {
                        ForEach(QualityPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 175)
                    .disabled(controller.isBusy)
                }

                Divider()

                settingsRow(
                    title: "Output Folder",
                    subtitle: controller.outputDirectory.path
                ) {
                    Button("Choose…") {
                        controller.chooseOutputFolder()
                    }
                    .disabled(controller.isBusy)
                }

                Divider()

                settingsRow(
                    title: "Voice Isolation",
                    subtitle: "macOS Microphone Mode · Currently \(microphoneModeLabel)"
                ) {
                    Button("Mic Mode…") {
                        controller.openSystemMicrophoneModes()
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 470)
        .onAppear {
            controller.refreshDevices()
        }
    }

    private var microphoneModeLabel: String {
        switch controller.activeMicrophoneMode {
        case .standard:
            "Standard"
        case .wideSpectrum:
            "Wide Spectrum"
        case .voiceIsolation:
            "Voice Isolation"
        @unknown default:
            "Standard"
        }
    }

    private func settingsRow<Control: View>(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
