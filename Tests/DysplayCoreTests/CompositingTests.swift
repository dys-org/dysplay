import CoreGraphics
import CoreVideo
import DysplayCore
import Testing

@Suite("Webcam compositing")
struct CompositingTests {
    private typealias Mapper = OverlayCoordinateMapper

    @Test func primaryDisplayAndRetinaCanvas() {
        let display = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let panel = CGRect(x: 300, y: 650, width: 200, height: 200)
        let geometry = Mapper.geometry(for: panel, in: display, primaryScreenHeight: 1000)
        #expect(geometry == OverlayGeometry(centerX: 0.25, centerY: 0.25, diameterFraction: 0.2))
        let canvas = CGRect(x: 0, y: 0, width: 3200, height: 2000)
        #expect(geometry.pixelRect(in: canvas.size) == CGRect(x: 600, y: 300, width: 400, height: 400))
        #expect(Mapper.coreImageRect(for: geometry, in: canvas) == CGRect(x: 600, y: 1300, width: 400, height: 400))
    }

    @Test func secondaryDisplayRoundTrip() {
        let capture = CGRect(x: -1600, y: -400, width: 1600, height: 1000)
        let geometry = OverlayGeometry(
            centerX: 0.75, centerY: 0.25, diameterFraction: 0.2,
            isVisible: false, isPreviewMirrored: false, isRecordingMirrored: true
        )
        let frame = Mapper.panelFrame(for: geometry, in: capture, primaryScreenHeight: 900)
        #expect(frame == CGRect(x: -500, y: 950, width: 200, height: 200))
        #expect(Mapper.geometry(for: frame, in: capture, primaryScreenHeight: 900, preserving: geometry) == geometry)
    }

    @Test func windowClampsSizeAndPosition() {
        let window = CGRect(x: 100, y: 150, width: 800, height: 500)
        for (requested, expected) in [(1, 40), (900, 300)] {
            let outside = CGRect(x: 1200, y: -1000, width: requested, height: requested)
            let geometry = Mapper.geometry(for: outside, in: window, primaryScreenHeight: 900)
            let frame = Mapper.panelFrame(for: geometry, in: window, primaryScreenHeight: 900)
            #expect(frame == CGRect(x: 900 - expected, y: 250, width: expected, height: expected))
        }
    }

    private let blue: UInt32 = 0xff0000ff
    private let red: UInt32 = 0xffff0000
    private let green: UInt32 = 0xff00ff00

    private func buffer(width: Int, height: Int, color: (Int) -> UInt32) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &result)
        let buffer = try #require(result)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        for y in 0..<height {
            let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt32.self)
            for x in 0..<width { row[x] = color(x) }
        }
        return buffer
    }

    private func pixel(_ buffer: CVPixelBuffer, _ x: Int, _ y: Int) -> UInt32 {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        return CVPixelBufferGetBaseAddress(buffer)!.load(
            fromByteOffset: y * CVPixelBufferGetBytesPerRow(buffer) + x * 4, as: UInt32.self
        )
    }

    @Test func liveCameraPlacementAndMirroring() throws {
        let dimensions = try EncodedDimensions.resolved(sourceWidth: 200, sourceHeight: 100, preset: .standard)
        let compositor = try FrameCompositor(
            dimensions: dimensions,
            geometry: OverlayGeometry(centerX: 0.25, centerY: 0.25, diameterFraction: 0.4)
        )
        let screen = try buffer(width: 400, height: 200) { _ in blue }
        let camera = try buffer(width: 160, height: 80) { x in
            if x < 40 || x >= 120 { return blue }
            return x < 80 ? red : green
        }
        let output = try compositor.composite(screen: screen, webcam: camera)
        #expect(CVPixelBufferGetIOSurface(output) != nil)
        #expect(CVPixelBufferGetWidth(output) == 200)
        #expect(CVPixelBufferGetHeight(output) == 100)
        #expect(CVPixelBufferGetPixelFormatType(output) == kCVPixelFormatType_32BGRA)
        #expect(pixel(output, 35, 25) == red)
        #expect(pixel(output, 65, 25) == green)
        #expect(pixel(output, 32, 7) == blue)
        #expect(pixel(output, 68, 43) == blue)

        compositor.geometry.isRecordingMirrored = true
        let mirrored = try compositor.composite(screen: screen, webcam: camera)
        #expect(pixel(mirrored, 35, 25) == green)
        #expect(pixel(mirrored, 65, 25) == red)

        compositor.geometry.centerX = 0.75
        let moved = try compositor.composite(screen: screen, webcam: camera)
        #expect(pixel(moved, 35, 25) == blue)
        #expect(pixel(moved, 135, 25) == green)

        let missing = try compositor.composite(screen: screen, webcam: nil)
        #expect(pixel(missing, 135, 25) == blue)
        compositor.geometry.isVisible = false
        let hidden = try compositor.composite(screen: screen, webcam: camera)
        #expect(pixel(hidden, 135, 25) == blue)
    }
}
