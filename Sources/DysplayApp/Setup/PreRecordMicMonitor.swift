import AVFoundation
import CoreMedia
import Foundation

final class PreRecordMicMonitor: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.dysplay.prerecord.mic", qos: .utility)
    private var session: AVCaptureSession?
    private var currentDeviceID: String?
    private let onLevel: @Sendable (Float) -> Void
    private let onRunningChanged: @Sendable (Bool) -> Void

    init(
        onLevel: @escaping @Sendable (Float) -> Void,
        onRunningChanged: @escaping @Sendable (Bool) -> Void
    ) {
        self.onLevel = onLevel
        self.onRunningChanged = onRunningChanged
        super.init()
    }

    func start(deviceID: String?) {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            onRunningChanged(false)
            onLevel(0)
            return
        }
        queue.async { [weak self] in
            guard let self else { return }
            if self.session?.isRunning == true, self.currentDeviceID == deviceID {
                self.onRunningChanged(true)
                return
            }
            self.stopOnQueue()

            let device: AVCaptureDevice?
            if let deviceID {
                device = AVCaptureDevice(uniqueID: deviceID) ?? AVCaptureDevice.default(for: .audio)
            } else {
                device = AVCaptureDevice.default(for: .audio)
            }
            guard let device, let input = try? AVCaptureDeviceInput(device: device) else {
                self.onRunningChanged(false)
                self.onLevel(0)
                return
            }

            let session = AVCaptureSession()
            session.beginConfiguration()
            guard session.canAddInput(input) else {
                session.commitConfiguration()
                self.onRunningChanged(false)
                return
            }
            session.addInput(input)

            let output = AVCaptureAudioDataOutput()
            output.setSampleBufferDelegate(self, queue: self.queue)
            guard session.canAddOutput(output) else {
                session.commitConfiguration()
                self.onRunningChanged(false)
                return
            }
            session.addOutput(output)
            session.commitConfiguration()
            session.startRunning()

            self.session = session
            self.currentDeviceID = deviceID
            self.onRunningChanged(session.isRunning)
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopOnQueue()
        }
    }

    private func stopOnQueue() {
        session?.stopRunning()
        session = nil
        currentDeviceID = nil
        onRunningChanged(false)
        onLevel(0)
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let channels = connection.audioChannels
        guard !channels.isEmpty else { return }
        let peakDB = channels.map(\.averagePowerLevel).max() ?? -60
        let normalized = max(0, min(1, (peakDB + 54) / 48))
        onLevel(normalized)
    }
}
