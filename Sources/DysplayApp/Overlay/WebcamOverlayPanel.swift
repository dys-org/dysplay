import AppKit
import AVFoundation
import DysplayCore

final class WebcamOverlayPanel: NSPanel {
    private let bubble: CircularPreviewView
    private var captureRect: CGRect
    private(set) var geometry: OverlayGeometry
    private let onChange: (OverlayGeometry) -> Void

    var overlayWindowID: CGWindowID { CGWindowID(windowNumber) }

    private var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    init(
        session: AVCaptureSession,
        captureRect: CGRect = NSScreen.screens.first?.frame ?? .zero,
        geometry: OverlayGeometry = .default,
        onChange: @escaping (OverlayGeometry) -> Void
    ) {
        bubble = CircularPreviewView(session: session)
        self.captureRect = captureRect
        self.geometry = geometry
        self.onChange = onChange
        super.init(
            contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered, defer: false
        )
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        sharingType = .none
        isReleasedWhenClosed = false
        contentView = bubble
        bubble.onDrag = { [weak self] frame in
            guard let self else { return }
            let updated = OverlayCoordinateMapper.geometry(
                for: frame, in: self.captureRect, primaryScreenHeight: self.primaryHeight,
                preserving: self.geometry
            )
            self.update(geometry: updated, captureRect: self.captureRect)
        }
        update(geometry: geometry, captureRect: captureRect)
    }

    func update(geometry: OverlayGeometry, captureRect: CGRect) {
        self.captureRect = captureRect
        var placement = geometry.clamped(for: captureRect.size)
        if captureRect.isEmpty {
            placement.isVisible = false
        } else {
            let circle = OverlayCoordinateMapper.panelFrame(
                for: placement, in: captureRect, primaryScreenHeight: primaryHeight
            )
            bubble.mirrored = placement.isPreviewMirrored
            setFrame(circle.insetBy(dx: -bubble.padding, dy: -bubble.padding), display: true)
        }
        if placement.isVisible != isVisible {
            if placement.isVisible { orderFrontRegardless() } else { orderOut(nil) }
        }
        if self.geometry != placement {
            self.geometry = placement
            onChange(placement)
        }
    }
}

private final class CircularPreviewView: NSView {
    private let preview: AVCaptureVideoPreviewLayer
    private let handles = [CALayer(), CALayer()]
    private var drag: (origin: CGPoint, circle: CGRect, side: CGFloat)?
    var onDrag: ((CGRect) -> Void)?
    let padding: CGFloat = 10
    var mirrored = true {
        didSet { if mirrored != oldValue { applyMirroring() } }
    }

    init(session: AVCaptureSession) {
        preview = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        preview.videoGravity = .resizeAspectFill
        preview.masksToBounds = true
        preview.borderColor = NSColor.white.withAlphaComponent(0.75).cgColor
        preview.borderWidth = 1.5
        preview.backgroundColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 4
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        layer?.addSublayer(preview)
        for handle in handles {
            handle.backgroundColor = NSColor.white.cgColor
            handle.borderColor = NSColor.black.withAlphaComponent(0.45).cgColor
            handle.borderWidth = 1
            handle.cornerRadius = 5
            handle.isHidden = true
            layer?.addSublayer(handle)
        }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
            owner: self, userInfo: nil
        ))
        NotificationCenter.default.addObserver(
            self, selector: #selector(sessionStarted), name: AVCaptureSession.didStartRunningNotification,
            object: session
        )
        applyMirroring()
    }

    required init?(coder: NSCoder) { nil }

    @objc nonisolated private func sessionStarted() {
        Task { @MainActor [weak self] in self?.applyMirroring() }
    }

    private func applyMirroring() {
        guard let connection = preview.connection, connection.isVideoMirroringSupported else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = mirrored
    }

    override func layout() {
        super.layout()
        let circle = bounds.insetBy(dx: padding, dy: padding)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preview.frame = circle
        preview.cornerRadius = circle.width / 2
        layer?.shadowPath = CGPath(ellipseIn: circle, transform: nil)
        for (handle, x) in zip(handles, [circle.minX, circle.maxX]) {
            handle.frame = CGRect(x: x - 5, y: circle.midY - 5, width: 10, height: 10)
        }
        CATransaction.commit()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) {
        for handle in handles { handle.isHidden = false }
    }

    override func mouseExited(with event: NSEvent) {
        for handle in handles { handle.isHidden = true }
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let point = convert(event.locationInWindow, from: nil)
        let handle = handles.firstIndex { $0.frame.insetBy(dx: -6, dy: -6).contains(point) }
        guard handle != nil || NSBezierPath(ovalIn: preview.frame).contains(point) else { return }
        let side: CGFloat = handle.map { $0 == 0 ? -1 : 1 } ?? 0
        drag = (NSEvent.mouseLocation, window.frame.insetBy(dx: padding, dy: padding), side)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let point = NSEvent.mouseLocation
        let dx = point.x - drag.origin.x
        if drag.side == 0 {
            onDrag?(drag.circle.offsetBy(dx: dx, dy: point.y - drag.origin.y))
        } else {
            let delta = max(-drag.circle.width / 2, dx * drag.side)
            onDrag?(drag.circle.insetBy(dx: -delta, dy: -delta))
        }
    }

    override func mouseUp(with event: NSEvent) { drag = nil }
}
