import AppKit
import Foundation
import SwiftUI

enum TimeFormatting {
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    static func durationMs(_ ms: Int64) -> String {
        clock(Double(max(0, ms)) / 1_000.0)
    }

    static func preciseMs(_ ms: Int64) -> String {
        let clamped = max(0, ms)
        let minutes = clamped / 60_000
        let seconds = (clamped % 60_000) / 1_000
        let tenths = (clamped % 1_000) / 100
        return String(format: "%02lld:%02lld.%lld", minutes, seconds, tenths)
    }

    static func fileSize(at url: URL) -> String? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }
}

struct ShareFileButton: View {
    let urls: [URL]
    var label: String = "Share"

    @State private var anchorView: NSView?

    var body: some View {
        Button {
            presentPicker()
        } label: {
            Label(label, systemImage: "square.and.arrow.up")
        }
        .background(AnchorViewRepresentable(anchorView: $anchorView))
        .disabled(urls.isEmpty)
    }

    private func presentPicker() {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty, let view = anchorView else { return }
        let picker = NSSharingServicePicker(items: existing)
        picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }
}

private struct AnchorViewRepresentable: NSViewRepresentable {
    @Binding var anchorView: NSView?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            anchorView = view
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct StatusBannerView: View {
    let message: String
    let isError: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .red : .green)
            Text(message)
                .font(.callout)
                .foregroundStyle(isError ? .red : .secondary)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background((isError ? Color.red : Color.green).opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

extension View {
    func surfacePanel(cornerRadius: CGFloat = 10) -> some View {
        self
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
            )
    }
}

struct SettingsGroupSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                content()
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
            )
        }
    }
}

struct SettingsToolbarButton: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button {
            openSettings()
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 14, weight: .medium))
        }
        .buttonStyle(.borderless)
        .help("Settings (⌘,)")
        .accessibilityLabel("Settings")
    }
}
