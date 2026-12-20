import AppKit
import SwiftUI

final class CountdownOverlayPanel: NSPanel {
    private var localKeyMonitor: Any?
    private var globalKeyMonitor: Any?
    private let onCancel: @MainActor () -> Void

    var overlayWindowID: CGWindowID { CGWindowID(windowNumber) }

    init(controller: RecordingController, onCancel: @escaping @MainActor () -> Void) {
        self.onCancel = onCancel
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 320, height: 180),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        sharingType = .none
        isReleasedWhenClosed = false

        let host = NSHostingView(rootView: CountdownOverlayContentView(controller: controller, onCancel: onCancel))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        contentView = host
    }

    func show(centeredOn captureRect: CGRect?) {
        let size = CGSize(width: 340, height: 184)
        let center: CGPoint
        if let captureRect, !captureRect.isEmpty,
           let primaryHeight = NSScreen.screens.first?.frame.height {
            center = CGPoint(x: captureRect.midX, y: primaryHeight - captureRect.midY)
        } else if let screen = NSScreen.main ?? NSScreen.screens.first {
            center = CGPoint(x: screen.frame.midX, y: screen.frame.midY)
        } else {
            center = CGPoint(x: 720, y: 450)
        }

        let origin = CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2)
        setFrame(CGRect(origin: origin, size: size), display: true)
        installEscapeMonitors()
        if !isVisible {
            orderFrontRegardless()
        }
    }

    func hide() {
        removeEscapeMonitors()
        if isVisible {
            orderOut(nil)
        }
    }

    private func installEscapeMonitors() {
        removeEscapeMonitors()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                Task { @MainActor in self?.onCancel() }
                return nil
            }
            return event
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                Task { @MainActor in self?.onCancel() }
            }
        }
    }

    private func removeEscapeMonitors() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let globalKeyMonitor {
            NSEvent.removeMonitor(globalKeyMonitor)
            self.globalKeyMonitor = nil
        }
    }

    isolated deinit {
        removeEscapeMonitors()
    }
}

private struct CountdownOverlayContentView: View {
    @Bindable var controller: RecordingController
    let onCancel: @MainActor () -> Void

    private var remaining: Int {
        if case let .countdown(value) = controller.phase {
            return value
        }
        return 0
    }

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Color(nsColor: NSColor(calibratedWhite: 0.1, alpha: 0.9)))
                    .frame(width: 112, height: 112)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 1.5)
                    )
                    .shadow(color: .black.opacity(0.55), radius: 22, y: 8)

                Text("\(max(1, remaining))")
                    .font(.system(size: 52, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
            }

            HStack(spacing: 10) {
                Text(controller.selectedTarget.map { "Recording \($0.summary)" } ?? "Starting recording…")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.82))
                    .lineLimit(1)

                Button("Cancel (Esc)") {
                    onCancel()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.14), in: Capsule(style: .continuous))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                )
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(Color(nsColor: NSColor(calibratedWhite: 0.1, alpha: 0.88)))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
