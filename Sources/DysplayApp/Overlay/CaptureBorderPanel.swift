import AppKit
import Foundation

final class CaptureBorderPanel: NSPanel {
    private let borderView = CornerBracketsView()
    private let outwardPadding: CGFloat = 6

    var overlayWindowID: CGWindowID { CGWindowID(windowNumber) }

    init() {
        super.init(
            contentRect: .zero,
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
        ignoresMouseEvents = true
        sharingType = .none
        isReleasedWhenClosed = false
        contentView = borderView
    }

    func show(around captureRect: CGRect, isDisplayTarget: Bool) {
        guard !captureRect.isEmpty else {
            orderOut(nil)
            return
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let appKitRect = CGRect(
            x: captureRect.origin.x,
            y: primaryHeight - captureRect.maxY,
            width: captureRect.width,
            height: captureRect.height
        )
        let frameRect = isDisplayTarget
            ? appKitRect.insetBy(dx: 8, dy: 8)
            : appKitRect.insetBy(dx: -outwardPadding, dy: -outwardPadding)

        setFrame(frameRect, display: true)
        borderView.needsDisplay = true
        if !isVisible {
            orderFrontRegardless()
        }
    }

    func hide() {
        if isVisible {
            orderOut(nil)
        }
    }
}

private final class CornerBracketsView: NSView {
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill()

        let rect = bounds.insetBy(dx: 2, dy: 2)
        guard rect.width > 24, rect.height > 24 else { return }

        let arm: CGFloat = min(22, min(rect.width, rect.height) * 0.18)
        let radius: CGFloat = 6

        let path = NSBezierPath()
        path.lineWidth = 2.5
        path.lineCapStyle = .round
        path.lineJoinStyle = .round

        path.move(to: CGPoint(x: rect.minX, y: rect.minY + arm))
        path.line(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.appendArc(from: CGPoint(x: rect.minX, y: rect.minY), to: CGPoint(x: rect.minX + radius, y: rect.minY), radius: radius)
        path.line(to: CGPoint(x: rect.minX + arm, y: rect.minY))

        path.move(to: CGPoint(x: rect.maxX - arm, y: rect.minY))
        path.line(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
        path.appendArc(from: CGPoint(x: rect.maxX, y: rect.minY), to: CGPoint(x: rect.maxX, y: rect.minY + radius), radius: radius)
        path.line(to: CGPoint(x: rect.maxX, y: rect.minY + arm))

        path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - arm))
        path.line(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
        path.appendArc(from: CGPoint(x: rect.maxX, y: rect.maxY), to: CGPoint(x: rect.maxX - radius, y: rect.maxY), radius: radius)
        path.line(to: CGPoint(x: rect.maxX - arm, y: rect.maxY))

        path.move(to: CGPoint(x: rect.minX + arm, y: rect.maxY))
        path.line(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
        path.appendArc(from: CGPoint(x: rect.minX, y: rect.maxY), to: CGPoint(x: rect.minX, y: rect.maxY - radius), radius: radius)
        path.line(to: CGPoint(x: rect.minX, y: rect.maxY - arm))

        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.5)
        shadow.shadowBlurRadius = 4
        shadow.shadowOffset = .zero
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        NSColor.systemRed.withAlphaComponent(0.92).setStroke()
        path.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }
}
