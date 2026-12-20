import AppKit
import DysplayCore
import SwiftUI

@main
struct DysplayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var controller = RecordingController()

    var body: some Scene {
        WindowGroup("Dysplay", id: "main") {
            MainShellView(controller: controller)
                .frame(minWidth: 880, minHeight: 560)
                .onAppear {
                    appDelegate.controller = controller
                }
        }
        .defaultSize(width: 960, height: 600)
        .windowResizability(.contentMinSize)

        Settings {
            SettingsView(controller: controller)
        }

        MenuBarExtra {
            MenuBarContentView(controller: controller)
        } label: {
            if case let .countdown(remaining) = controller.phase {
                HStack(spacing: 4) {
                    Image(systemName: "record.circle")
                        .foregroundStyle(.red)
                    Text("\(remaining)")
                        .monospacedDigit()
                }
            } else if controller.isRecording {
                HStack(spacing: 4) {
                    Image(systemName: "record.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.red, .primary)
                    Text(TimeFormatting.clock(controller.elapsedSeconds))
                        .monospacedDigit()
                }
            } else if controller.phase == .finalizing {
                Label("Finalizing…", systemImage: "ellipsis.circle")
            } else {
                Image(systemName: "record.circle")
            }
        }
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
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller else {
            return .terminateNow
        }
        Task { @MainActor in
            await controller.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

private struct MainShellView: View {
    @Bindable var controller: RecordingController

    var body: some View {
        NavigationSplitView {
            RecordingsSidebarView(controller: controller)
        } detail: {
            if let record = controller.selectedRecording {
                EditorView(record: record, controller: controller)
            } else {
                StudioView(controller: controller)
            }
        }
        .background(MainWindowAccessor { window in
            controller.mainWindow = window
        })
    }
}

private struct MainWindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                onWindow(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window {
            onWindow(window)
        }
    }
}

private struct MenuBarContentView: View {
    @Bindable var controller: RecordingController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if case let .countdown(remaining) = controller.phase {
            Text("Starting in \(remaining)…")
                .font(.caption.monospacedDigit())
            Button("Cancel Countdown") {
                controller.cancelCountdown()
            }
        } else if controller.isRecording {
            Text("Recording · \(TimeFormatting.clock(controller.elapsedSeconds))")
                .font(.caption.monospacedDigit())
            Button("Stop Recording") {
                controller.stopRecording()
            }
            .keyboardShortcut(".", modifiers: .command)
        } else if controller.phase == .finalizing {
            Text("Finalizing video and transcript…")
        } else {
            if controller.canStart {
                Button("Start Recording") {
                    controller.startRecording()
                }
            } else {
                Text("Select a screen or window in Dysplay")
            }
        }

        Divider()

        Button("Show Dysplay") {
            if !controller.showMainWindow() {
                openWindow(id: "main")
            }
        }

        Button("Quit Dysplay") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }
}
