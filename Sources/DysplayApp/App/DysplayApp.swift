import AppKit
import DysplayCore
import SwiftUI

@main
struct DysplayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("Dysplay") {
            BootstrapView()
                .frame(minWidth: 520, minHeight: 360)
        }
        .windowResizability(.contentMinSize)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

private struct BootstrapView: View {
    @State private var selectedPreset: QualityPreset = .standard

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Dysplay")
                .font(.largeTitle.bold())

            Text("Local-first macOS screen recorder with live transcription and quick cleanup.")
                .foregroundStyle(.secondary)

            Picker("Quality Preset", selection: $selectedPreset) {
                ForEach(QualityPreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 320)

            Text("Codec: \(selectedPreset.codecTag) · \(selectedPreset.frameRate) fps · \(selectedPreset.keyFrameIntervalSeconds, specifier: "%.0f")s GOP")
                .font(.callout)
                .foregroundStyle(.secondary)

            Spacer()
        }
        .padding(24)
    }
}
