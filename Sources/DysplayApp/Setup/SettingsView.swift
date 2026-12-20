import AVFoundation
import DysplayCore
import SwiftUI

struct SettingsView: View {
    @Bindable var controller: RecordingController

    var body: some View {
        Form {
            Section("Recording Behavior") {
                Toggle(isOn: $controller.autoHideWindowOnRecord) {
                    Text("Auto-hide window on record")
                    Text("Reopens straight into Editor when you stop")
                }

                Picker("Countdown", selection: $controller.countdownSeconds) {
                    Text("Off").tag(0)
                    Text("3s").tag(3)
                    Text("5s").tag(5)
                }
                .pickerStyle(.segmented)

                Toggle(isOn: $controller.showCaptureBorder) {
                    Text("Corner-bracket capture border")
                    Text("Subtle non-captured markers at target corners")
                }
            }

            Section("Output & Audio") {
                Picker("Quality Preset", selection: $controller.selectedPreset) {
                    ForEach(QualityPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                .disabled(controller.isBusy)

                LabeledContent {
                    Button("Choose…") {
                        controller.chooseOutputFolder()
                    }
                    .disabled(controller.isBusy)
                } label: {
                    Text("Output Folder")
                    Text(controller.outputDirectory.path)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                LabeledContent {
                    Button("Mic Mode…") {
                        controller.openSystemMicrophoneModes()
                    }
                } label: {
                    Text("Voice Isolation")
                    Text("macOS Microphone Mode · Currently \(microphoneModeLabel)")
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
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
}
