import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import Metal
import os

public final class FrameCompositor: @unchecked Sendable {
    public enum Failure: Error {
        case metalUnavailable
        case bufferAllocation(CVReturn)
        case maskCreation
    }

    private let context: CIContext
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let pool: CVPixelBufferPool
    private let canvas: CGRect
    private let placement: OSAllocatedUnfairLock<OverlayGeometry>

    public var geometry: OverlayGeometry {
        get { placement.withLock { $0 } }
        set { placement.withLock { $0 = newValue } }
    }

    public init(dimensions: EncodedDimensions, geometry: OverlayGeometry = .default) throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw Failure.metalUnavailable }
        context = CIContext(mtlDevice: device, options: [
            .cacheIntermediates: false,
            .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
            .outputColorSpace: colorSpace,
        ])
        placement = OSAllocatedUnfairLock(initialState: geometry)
        canvas = CGRect(x: 0, y: 0, width: dimensions.width, height: dimensions.height)
        let attributes: [CFString: Any] = [
            kCVPixelBufferWidthKey: dimensions.width,
            kCVPixelBufferHeightKey: dimensions.height,
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [:],
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var result: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &result)
        guard let result else { throw Failure.bufferAllocation(status) }
        pool = result
    }

    public func composite(screen: CVPixelBuffer, webcam: CVPixelBuffer?) throws -> CVPixelBuffer {
        let geometry = self.geometry
        var image = CIImage(cvPixelBuffer: screen)
        var content = canvas
        if image.extent.size != canvas.size {
            content = AVMakeRect(aspectRatio: image.extent.size, insideRect: canvas)
            let scale = content.width / image.extent.width
            let fit = CGAffineTransform(translationX: content.minX, y: content.minY)
                .scaledBy(x: scale, y: scale)
            image = image.clampedToExtent().transformed(by: fit).cropped(to: content)
                .composited(over: CIImage(color: .black).cropped(to: canvas))
        }

        if geometry.isVisible, let webcam {
            let rect = OverlayCoordinateMapper.coreImageRect(for: geometry, in: content)
            let camera = CIImage(cvPixelBuffer: webcam)
            let minCameraSide = min(camera.extent.width, camera.extent.height)
            if minCameraSide > 0, rect.width > 0 {
                let scale = rect.width / minCameraSide
                let transform = CGAffineTransform(translationX: rect.midX, y: rect.midY)
                    .scaledBy(x: geometry.isRecordingMirrored ? -scale : scale, y: scale)
                    .translatedBy(x: -camera.extent.midX, y: -camera.extent.midY)

                let mask = CIFilter.radialGradient()
                mask.center = CGPoint(x: rect.midX, y: rect.midY)
                mask.radius0 = max(0, Float(rect.width / 2) - 1)
                mask.radius1 = Float(rect.width / 2)
                mask.color0 = .white
                mask.color1 = .clear
                guard let alpha = mask.outputImage else { throw Failure.maskCreation }
                let bubble = camera.clampedToExtent().transformed(by: transform)
                    .applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: alpha])
                    .cropped(to: rect)
                image = bubble.composited(over: image)
            }
        }

        var buffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { throw Failure.bufferAllocation(status) }
        context.render(image, to: buffer, bounds: canvas, colorSpace: colorSpace)
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        return buffer
    }
}
