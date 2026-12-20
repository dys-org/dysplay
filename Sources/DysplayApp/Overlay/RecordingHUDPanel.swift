import AppKit
import SwiftUI

final class RecordingHUDPanel: NSPanel {
    var overlayWindowID: CGWindowID { CGWindowID(windowNumber) }

    init(controller: RecordingController) {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 280, height: 38),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        sharingType = .none
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false

        let host = NSHostingView(rootView: RecordingHUDContentView(controller: controller))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        contentView = host
    }

    func show(onTargetRect captureRect: CGRect?) {
        let screen = Self.preferredScreen(for: captureRect) ?? NSScreen.main ?? NSScreen.screens.first
        let size = contentView?.fittingSize ?? CGSize(width: 268, height: 38)
        let width = max(240, size.width)
        let height = max(36, size.height)

        if let screen {
            let visible = screen.visibleFrame
            let x = visible.midX - width / 2
            let y = visible.maxY - height - 10
            setFrame(CGRect(x: x, y: y, width: width, height: height), display: true)
        }
        if !isVisible {
            orderFrontRegardless()
        }
    }

    func hide() {
        if isVisible {
            orderOut(nil)
        }
    }

    private static func preferredScreen(for captureRect: CGRect?) -> NSScreen? {
        guard let captureRect, !captureRect.isEmpty,
              let primaryHeight = NSScreen.screens.first?.frame.height else {
            return nil
        }
        let appKitCenter = CGPoint(
            x: captureRect.midX,
            y: primaryHeight - captureRect.midY
        )
        return NSScreen.screens.first { $0.frame.contains(appKitCenter) }
    }
}

private struct RecordingHUDContentView: View {
    @Bindable var controller: RecordingController
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(controller.phase == .preparing ? Color.orange : Color.red)
                .frame(width: 8, height: 8)
                .opacity(pulse ? 0.35 : 1.0)
                .animation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: pulse)
                .onAppear { pulse = true }

            Text(hudStatusLabel)
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(minWidth: 42, alignment: .leading)

            CompactMicBarsView(level: controller.micLevel, barCount: 5)
                .frame(width: 24, height: 14)

            Button {
                controller.toggleCaptureBorder()
            } label: {
                Image(systemName: "viewfinder")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(controller.showCaptureBorder ? Color.white : Color.white.opacity(0.45))
                    .frame(width: 22, height: 22)
                    .background(
                        controller.showCaptureBorder ? Color.white.opacity(0.14) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .help(controller.showCaptureBorder ? "Hide capture border" : "Show capture border")

            Button {
                controller.stopRecording()
            } label: {
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Color.white)
                        .frame(width: 8, height: 8)
                    Text("Stop")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.red, in: Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(!controller.isRecording)
            .help("Stop Recording (⌘.)")
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(
            Capsule(style: .continuous)
                .fill(Color(nsColor: NSColor(calibratedWhite: 0.11, alpha: 0.9)))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        )
        .fixedSize()
    }

    private var hudStatusLabel: String {
        switch controller.phase {
        case .preparing:
            "Starting…"
        case .finalizing:
            "Saving…"
        default:
            TimeFormatting.clock(controller.elapsedSeconds)
        }
    }
}
