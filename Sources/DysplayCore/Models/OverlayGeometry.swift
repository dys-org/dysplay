import CoreGraphics
import Foundation

public struct OverlayGeometry: Equatable, Hashable, Codable, Sendable {
    public static let minDiameterFraction: Double = 0.08
    public static let maxDiameterFraction: Double = 0.60

    public var centerX: Double
    public var centerY: Double
    public var diameterFraction: Double
    public var isVisible: Bool
    public var isPreviewMirrored: Bool
    public var isRecordingMirrored: Bool

    public static let `default` = OverlayGeometry(
        centerX: 0.86,
        centerY: 0.82,
        diameterFraction: 0.20,
        isVisible: true,
        isPreviewMirrored: true,
        isRecordingMirrored: false
    )

    public init(
        centerX: Double,
        centerY: Double,
        diameterFraction: Double,
        isVisible: Bool = true,
        isPreviewMirrored: Bool = true,
        isRecordingMirrored: Bool = false
    ) {
        self.centerX = centerX
        self.centerY = centerY
        self.diameterFraction = diameterFraction
        self.isVisible = isVisible
        self.isPreviewMirrored = isPreviewMirrored
        self.isRecordingMirrored = isRecordingMirrored
    }

    public func clamped(for canvasSize: CGSize) -> OverlayGeometry {
        guard canvasSize.width > 0, canvasSize.height > 0 else {
            return OverlayGeometry(
                centerX: min(max(centerX, 0), 1),
                centerY: min(max(centerY, 0), 1),
                diameterFraction: min(max(diameterFraction, Self.minDiameterFraction), Self.maxDiameterFraction),
                isVisible: isVisible,
                isPreviewMirrored: isPreviewMirrored,
                isRecordingMirrored: isRecordingMirrored
            )
        }

        let clampedFraction = min(max(diameterFraction, Self.minDiameterFraction), Self.maxDiameterFraction)
        let minDimension = min(canvasSize.width, canvasSize.height)
        let diameter = clampedFraction * minDimension
        let halfWidthNorm = (diameter / 2.0) / canvasSize.width
        let halfHeightNorm = (diameter / 2.0) / canvasSize.height

        return OverlayGeometry(
            centerX: min(max(centerX, halfWidthNorm), 1.0 - halfWidthNorm),
            centerY: min(max(centerY, halfHeightNorm), 1.0 - halfHeightNorm),
            diameterFraction: clampedFraction,
            isVisible: isVisible,
            isPreviewMirrored: isPreviewMirrored,
            isRecordingMirrored: isRecordingMirrored
        )
    }

    public func pixelRect(in canvasSize: CGSize) -> CGRect {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return .zero }

        let safe = clamped(for: canvasSize)
        let minDimension = min(canvasSize.width, canvasSize.height)
        let diameter = safe.diameterFraction * minDimension
        let x = safe.centerX * canvasSize.width - diameter / 2.0
        let y = safe.centerY * canvasSize.height - diameter / 2.0
        return CGRect(x: x, y: y, width: diameter, height: diameter)
    }

    public static func fromPixelRect(
        _ rect: CGRect,
        in canvasSize: CGSize,
        isVisible: Bool = true,
        isPreviewMirrored: Bool = true,
        isRecordingMirrored: Bool = false
    ) -> OverlayGeometry {
        guard canvasSize.width > 0, canvasSize.height > 0 else {
            return OverlayGeometry(
                centerX: Self.default.centerX,
                centerY: Self.default.centerY,
                diameterFraction: Self.default.diameterFraction,
                isVisible: isVisible,
                isPreviewMirrored: isPreviewMirrored,
                isRecordingMirrored: isRecordingMirrored
            )
        }

        let minDimension = min(canvasSize.width, canvasSize.height)
        let diameter = min(rect.width, rect.height)
        let raw = OverlayGeometry(
            centerX: rect.midX / canvasSize.width,
            centerY: rect.midY / canvasSize.height,
            diameterFraction: diameter / minDimension,
            isVisible: isVisible,
            isPreviewMirrored: isPreviewMirrored,
            isRecordingMirrored: isRecordingMirrored
        )
        return raw.clamped(for: canvasSize)
    }
}
