import AVFoundation
import os

public final class WebcamSource: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    public enum Failure: Error, LocalizedError, Sendable {
        case noCamera
        case unsupportedConfiguration
        case failedToStart

        public var errorDescription: String? {
            switch self {
            case .noCamera:
                "No camera is connected. Connect a camera or enable Continuity Camera to use the webcam overlay."
            case .unsupportedConfiguration:
                "The selected camera could not be configured for capture."
            case .failedToStart:
                "The selected camera failed to start."
            }
        }
    }

    public static var devices: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        ).devices
    }

    public let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "Dysplay.Webcam", qos: .userInitiated)
    private let frame = OSAllocatedUnfairLock<CVPixelBuffer?>(uncheckedState: nil)
    private var activeOutput: AVCaptureVideoDataOutput?

    public var latestFrame: CVPixelBuffer? {
        frame.withLockUnchecked { $0 }
    }

    public func start(deviceID: String? = nil) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                continuation.resume(with: Result { try self.configure(deviceID: deviceID) })
            }
        }
    }

    public func stop() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.reset()
                continuation.resume()
            }
        }
    }

    private func reset() {
        guard activeOutput != nil else { return }
        session.stopRunning()
        activeOutput?.setSampleBufferDelegate(nil, queue: nil)
        activeOutput = nil
        frame.withLockUnchecked { $0 = nil }
        session.beginConfiguration()
        for output in session.outputs { session.removeOutput(output) }
        for input in session.inputs { session.removeInput(input) }
        session.commitConfiguration()
    }

    private func configure(deviceID: String?) throws {
        guard let device = Self.devices.first(where: { deviceID == nil || $0.uniqueID == deviceID }) else {
            throw Failure.noCamera
        }
        if session.isRunning, (session.inputs.first as? AVCaptureDeviceInput)?.device == device { return }
        let input = try AVCaptureDeviceInput(device: device)
        reset()
        activeOutput = try install(input)
        session.startRunning()
        guard session.isRunning else {
            reset()
            throw Failure.failedToStart
        }
    }

    private func install(_ input: AVCaptureDeviceInput) throws -> AVCaptureVideoDataOutput {
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .high
        guard session.canAddInput(input) else { throw Failure.unsupportedConfiguration }
        session.addInput(input)
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        guard session.canAddOutput(output) else {
            session.removeInput(input)
            throw Failure.unsupportedConfiguration
        }
        session.addOutput(output)
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
        return output
    }

    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard output === activeOutput else { return }
        frame.withLockUnchecked { $0 = sampleBuffer.imageBuffer }
    }
}
