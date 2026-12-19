import DysplayCore
import SwiftUI

struct TimelineView: View {
    let durationMs: Int64
    let editState: EditState
    let playheadSourceMs: Int64
    @Binding var cutSelection: ClosedRange<Int64>?

    let onSeekSourceMs: (Int64) -> Void
    let onCommitTrim: (Int64, Int64) -> Void

    @State private var dragTrimStartMs: Int64?
    @State private var dragTrimEndMs: Int64?

    private let trackHeight: CGFloat = 46
    private let handleWidth: CGFloat = 12

    private var activeTrimStartMs: Int64 {
        dragTrimStartMs ?? editState.keptRanges.first?.startMs ?? 0
    }

    private var activeTrimEndMs: Int64 {
        dragTrimEndMs ?? editState.keptRanges.last?.endMs ?? durationMs
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { proxy in
                let width = max(1, proxy.size.width)
                let trackRect = CGRect(x: 0, y: 6, width: width, height: trackHeight)

                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.28))
                        .frame(width: trackRect.width, height: trackRect.height)
                        .offset(y: trackRect.minY)

                    ForEach(Array(editState.keptRanges.enumerated()), id: \.offset) { _, range in
                        let clampedStart = max(range.startMs, activeTrimStartMs)
                        let clampedEnd = min(range.endMs, activeTrimEndMs)
                        if clampedEnd > clampedStart {
                            let x0 = xPosition(for: clampedStart, width: width)
                            let x1 = xPosition(for: clampedEnd, width: width)
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.accentColor.opacity(0.28))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1)
                                )
                                .frame(width: max(2, x1 - x0), height: trackRect.height - 4)
                                .offset(x: x0, y: trackRect.minY + 2)
                        }
                    }

                    if let cut = cutSelection {
                        let x0 = xPosition(for: cut.lowerBound, width: width)
                        let x1 = xPosition(for: cut.upperBound, width: width)
                        cutOverlay(x0: x0, x1: x1, width: width, trackRect: trackRect, cut: cut)
                    }

                    trimHandle(isStart: true, height: trackRect.height)
                        .position(
                            x: clampHandleX(xPosition(for: activeTrimStartMs, width: width), width: width),
                            y: trackRect.midY
                        )
                        .gesture(
                            DragGesture(minimumDistance: 1)
                                .onChanged { value in
                                    let candidate = ms(for: value.location.x, width: width)
                                    let maxStart = max(0, activeTrimEndMs - 250)
                                    dragTrimStartMs = max(0, min(candidate, maxStart))
                                }
                                .onEnded { _ in
                                    let start = activeTrimStartMs
                                    let end = activeTrimEndMs
                                    dragTrimStartMs = nil
                                    onCommitTrim(start, end)
                                }
                        )

                    trimHandle(isStart: false, height: trackRect.height)
                        .position(
                            x: clampHandleX(xPosition(for: activeTrimEndMs, width: width), width: width),
                            y: trackRect.midY
                        )
                        .gesture(
                            DragGesture(minimumDistance: 1)
                                .onChanged { value in
                                    let candidate = ms(for: value.location.x, width: width)
                                    let minEnd = min(durationMs, activeTrimStartMs + 250)
                                    dragTrimEndMs = max(minEnd, min(candidate, durationMs))
                                }
                                .onEnded { _ in
                                    let start = activeTrimStartMs
                                    let end = activeTrimEndMs
                                    dragTrimEndMs = nil
                                    onCommitTrim(start, end)
                                }
                        )

                    let playX = xPosition(for: playheadSourceMs, width: width)
                    VStack(spacing: 0) {
                        Circle()
                            .fill(Color.primary)
                            .frame(width: 8, height: 8)
                        Rectangle()
                            .fill(Color.primary)
                            .frame(width: 1.5, height: trackRect.height + 4)
                    }
                    .position(x: max(4, min(width - 4, playX)), y: trackRect.midY)
                    .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let targetMs = ms(for: value.location.x, width: width)
                            onSeekSourceMs(targetMs)
                        }
                )
            }
            .frame(height: trackHeight + 14)

            HStack {
                Text(TimeFormatting.preciseMs(activeTrimStartMs))
                Spacer()
                if dragTrimStartMs != nil || dragTrimEndMs != nil {
                    Text("Trim: \(TimeFormatting.preciseMs(activeTrimStartMs)) – \(TimeFormatting.preciseMs(activeTrimEndMs))")
                        .foregroundStyle(Color.accentColor)
                }
                Spacer()
                Text(TimeFormatting.preciseMs(activeTrimEndMs))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func cutOverlay(
        x0: CGFloat,
        x1: CGFloat,
        width: CGFloat,
        trackRect: CGRect,
        cut: ClosedRange<Int64>
    ) -> some View {
        let boxWidth = max(12, x1 - x0)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Color.red.opacity(0.24))
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Color.red.opacity(0.85), lineWidth: 1.5)
                )
                .frame(width: boxWidth, height: trackRect.height)
                .offset(x: x0, y: trackRect.minY)

            cutEdgeHandle()
                .position(x: max(5, min(width - 5, x0)), y: trackRect.midY)
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { value in
                            let proposed = ms(for: value.location.x, width: width)
                            let upper = cut.upperBound
                            let clamped = max(0, min(proposed, upper - 150))
                            cutSelection = clamped...upper
                        }
                )

            cutEdgeHandle()
                .position(x: max(5, min(width - 5, x1)), y: trackRect.midY)
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { value in
                            let proposed = ms(for: value.location.x, width: width)
                            let lower = cut.lowerBound
                            let clamped = max(lower + 150, min(proposed, durationMs))
                            cutSelection = lower...clamped
                        }
                )
        }
    }

    private func trimHandle(isStart: Bool, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(Color.accentColor)
            .frame(width: handleWidth, height: height + 2)
            .overlay(
                Capsule()
                    .fill(Color.white.opacity(0.85))
                    .frame(width: 2, height: 16)
            )
            .accessibilityLabel(isStart ? "Trim start" : "Trim end")
    }

    private func cutEdgeHandle() -> some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(Color.red)
            .frame(width: 10, height: trackHeight - 6)
            .overlay(
                Capsule()
                    .fill(Color.white.opacity(0.9))
                    .frame(width: 2, height: 14)
            )
    }

    private func xPosition(for ms: Int64, width: CGFloat) -> CGFloat {
        guard durationMs > 0 else { return 0 }
        let fraction = Double(max(0, min(ms, durationMs))) / Double(durationMs)
        return CGFloat(fraction) * width
    }

    private func ms(for x: CGFloat, width: CGFloat) -> Int64 {
        guard width > 0, durationMs > 0 else { return 0 }
        let fraction = max(0, min(1, Double(x / width)))
        return Int64((fraction * Double(durationMs)).rounded())
    }

    private func clampHandleX(_ x: CGFloat, width: CGFloat) -> CGFloat {
        let half = handleWidth / 2
        return max(half, min(width - half, x))
    }
}
