import SwiftUI

struct CompactMicBarsView: View {
    let level: Float
    var barCount: Int = 5

    private static let weights: [Float] = [0.55, 0.88, 1.0, 0.78, 0.62]

    var body: some View {
        GeometryReader { proxy in
            let maxHeight = max(4, proxy.size.height)
            HStack(alignment: .center, spacing: 2.5) {
                ForEach(0..<barCount, id: \.self) { index in
                    let weight = Self.weights[index % Self.weights.count]
                    let scaled = max(0, min(1, level * weight * 1.15))
                    let barHeight = max(3, CGFloat(scaled) * maxHeight)
                    Capsule(style: .continuous)
                        .fill(barColor(for: scaled))
                        .frame(width: 2.5, height: barHeight)
                        .animation(.linear(duration: 0.08), value: scaled)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .accessibilityLabel("Microphone input level")
        .accessibilityValue("\(Int((max(0, min(1, level)) * 100).rounded())) percent")
    }

    private func barColor(for sample: Float) -> Color {
        if sample > 0.85 { return .red }
        if sample > 0.62 { return .orange }
        if sample > 0.05 { return .green }
        return Color.secondary.opacity(0.45)
    }
}
