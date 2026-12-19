import Foundation
@preconcurrency import ScreenCaptureKit

public struct SelectedCaptureTarget: @unchecked Sendable {
    public let filter: SCContentFilter
    public let targetKind: CaptureTargetKind
    public let contentRect: CGRect
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let summary: String

    public init(filter: SCContentFilter) {
        self.filter = filter
        let rect = filter.contentRect
        self.contentRect = rect
        let scale = max(1.0, CGFloat(filter.pointPixelScale))
        self.pixelWidth = max(2, Int((rect.width * scale).rounded()))
        self.pixelHeight = max(2, Int((rect.height * scale).rounded()))

        switch filter.style {
        case .window:
            self.targetKind = .window
            self.summary = "Window (\(self.pixelWidth)×\(self.pixelHeight))"
        default:
            self.targetKind = .display
            self.summary = "Display (\(self.pixelWidth)×\(self.pixelHeight))"
        }
    }
}

public enum ScreenCapturePickerError: Error, LocalizedError, Sendable {
    case cancelled
    case pickerFailed(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled:
            "Screen or window selection was cancelled."
        case let .pickerFailed(message):
            "Screen picker failed: \(message)"
        }
    }
}

@MainActor
public final class ScreenCapturePicker: NSObject, SCContentSharingPickerObserver {
    private var continuation: CheckedContinuation<SelectedCaptureTarget, Error>?

    public override init() {
        super.init()
    }

    public func pick(excludedWindowIDs: [CGWindowID] = []) async throws -> SelectedCaptureTarget {
        if let existing = continuation {
            continuation = nil
            existing.resume(throwing: ScreenCapturePickerError.cancelled)
        }

        let picker = SCContentSharingPicker.shared
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = [.singleDisplay, .singleWindow]
        configuration.allowsChangingSelectedContent = true
        configuration.excludedWindowIDs = excludedWindowIDs.map { Int($0) }
        if let bundleID = Bundle.main.bundleIdentifier {
            configuration.excludedBundleIDs = [bundleID]
        }

        picker.defaultConfiguration = configuration
        picker.isActive = true
        picker.add(self)

        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            picker.present()
        }
    }

    public nonisolated func contentSharingPicker(
        _ picker: SCContentSharingPicker,
        didUpdateWith filter: SCContentFilter,
        for stream: SCStream?
    ) {
        Task { @MainActor in
            picker.remove(self)
            guard let continuation = self.continuation else { return }
            self.continuation = nil
            continuation.resume(returning: SelectedCaptureTarget(filter: filter))
        }
    }

    public nonisolated func contentSharingPicker(
        _ picker: SCContentSharingPicker,
        didCancelFor stream: SCStream?
    ) {
        Task { @MainActor in
            picker.remove(self)
            guard let continuation = self.continuation else { return }
            self.continuation = nil
            continuation.resume(throwing: ScreenCapturePickerError.cancelled)
        }
    }

    public nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Task { @MainActor in
            SCContentSharingPicker.shared.remove(self)
            guard let continuation = self.continuation else { return }
            self.continuation = nil
            continuation.resume(throwing: ScreenCapturePickerError.pickerFailed(error.localizedDescription))
        }
    }
}
