import SwiftUI

struct MicLevelMeterView: View {
    let level: Float
    let history: [Float]

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: level > 0.04 ? "mic.fill" : "mic")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(level > 0.04 ? .primary : .secondary)
                .frame(width: 16)

            GeometryReader { proxy in
                let count = max(1, history.count)
                let spacing: CGFloat = 2.5
                let barWidth = max(2, (proxy.size.width - CGFloat(count - 1) * spacing) / CGFloat(count))
                let maxHeight = proxy.size.height

                HStack(alignment: .center, spacing: spacing) {
                    ForEach(Array(history.enumerated()), id: \.offset) { _, sample in
                        let clamped = CGFloat(max(0, min(1, sample)))
                        let barHeight = max(3, clamped * maxHeight)
                        Capsule(style: .continuous)
                            .fill(barColor(for: sample))
                            .frame(width: barWidth, height: barHeight)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 22)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
        )
        .accessibilityLabel("Microphone input level")
        .accessibilityValue("\(Int((max(0, min(1, level)) * 100).rounded())) percent")
    }

    private func barColor(for sample: Float) -> Color {
        if sample > 0.85 { return .red }
        if sample > 0.62 { return .orange }
        if sample > 0.05 { return .green }
        return Color(nsColor: .tertiaryLabelColor).opacity(0.5)
    }
}
