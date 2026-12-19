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
                .frame(minWidth: 880, minHeight: 600)
                .onAppear {
                    appDelegate.controller = controller
                }
        }
        .defaultSize(width: 1060, height: 720)
        .windowResizability(.contentMinSize)

        MenuBarExtra {
            MenuBarContentView(controller: controller)
        } label: {
            if controller.isRecording {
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
    }
}

private struct MenuBarContentView: View {
    @Bindable var controller: RecordingController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if controller.isRecording {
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
            NSApp.activate(ignoringOtherApps: true)
            if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
                window.makeKeyAndOrderFront(nil)
            } else {
                openWindow(id: "main")
            }
        }

        Button("Quit Dysplay") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }
}
