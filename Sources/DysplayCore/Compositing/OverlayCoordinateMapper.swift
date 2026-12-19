import CoreGraphics
import Foundation

public enum OverlayCoordinateMapper {
    public static func flipY(_ rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryScreenHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    public static func geometry(
        for panelFrame: CGRect,
        in captureRect: CGRect,
        primaryScreenHeight: CGFloat,
        preserving settings: OverlayGeometry = .default
    ) -> OverlayGeometry {
        let global = flipY(panelFrame, primaryScreenHeight: primaryScreenHeight)
        return .fromPixelRect(
            global.offsetBy(dx: -captureRect.minX, dy: -captureRect.minY),
            in: captureRect.size,
            isVisible: settings.isVisible,
            isPreviewMirrored: settings.isPreviewMirrored,
            isRecordingMirrored: settings.isRecordingMirrored
        )
    }

    public static func panelFrame(
        for geometry: OverlayGeometry,
        in captureRect: CGRect,
        primaryScreenHeight: CGFloat
    ) -> CGRect {
        let global = geometry.pixelRect(in: captureRect.size)
            .offsetBy(dx: captureRect.minX, dy: captureRect.minY)
        return flipY(global, primaryScreenHeight: primaryScreenHeight)
    }

    public static func coreImageRect(for geometry: OverlayGeometry, in canvas: CGRect) -> CGRect {
        let rect = geometry.pixelRect(in: canvas.size)
        return flipY(rect, primaryScreenHeight: canvas.height)
            .offsetBy(dx: canvas.minX, dy: canvas.minY)
    }
}
