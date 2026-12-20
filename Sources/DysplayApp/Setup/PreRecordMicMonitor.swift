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
            output.audioSettings = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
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
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var lengthAtOffset = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        let status = CMBlockBufferGetDataPointer(
            blockBuffer,
            atOffset: 0,
            lengthAtOffsetOut: &lengthAtOffset,
            totalLengthOut: nil,
            dataPointerOut: &dataPointer
        )
        guard status == kCMBlockBufferNoErr, let dataPointer, lengthAtOffset >= MemoryLayout<Float>.size else {
            return
        }

        let sampleCount = lengthAtOffset / MemoryLayout<Float>.size
        let floats = UnsafeRawPointer(dataPointer).bindMemory(to: Float.self, capacity: sampleCount)
        var sumSquares: Float = 0
        let strideStep = max(1, sampleCount / 512)
        var counted = 0
        var idx = 0
        while idx < sampleCount {
            let sample = floats[idx]
            sumSquares += sample * sample
            counted += 1
            idx += strideStep
        }
        guard counted > 0 else { return }
        let rms = sqrt(sumSquares / Float(counted))
        let db = 20 * log10(max(rms, 1e-5))
        let normalized = max(0, min(1, (db + 54) / 48))
        onLevel(normalized)
    }
}
