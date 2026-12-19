import AVFoundation
import DysplayCore
import Foundation

struct AudioInputDevice: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

struct VideoInputDevice: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

enum Permissions {
    static func requestMicrophoneAccess() async -> Bool {
        await requestAccess(for: .audio)
    }

    static func requestCameraAccess() async -> Bool {
        await requestAccess(for: .video)
    }

    private static func requestAccess(for mediaType: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: mediaType) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: mediaType)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    static func availableMicrophones() -> [AudioInputDevice] {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        return session.devices.map { AudioInputDevice(id: $0.uniqueID, name: $0.localizedName) }
    }

    static func defaultMicrophoneName() -> String? {
        AVCaptureDevice.default(for: .audio)?.localizedName
    }

    static func availableCameras() -> [VideoInputDevice] {
        WebcamSource.devices.map { VideoInputDevice(id: $0.uniqueID, name: $0.localizedName) }
    }
}
