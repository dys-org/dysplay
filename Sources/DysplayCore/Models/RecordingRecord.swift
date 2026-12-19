import Foundation

public enum CaptureTargetKind: String, Codable, Sendable {
    case display
    case window
}

public struct RecordingRecord: Equatable, Hashable, Codable, Sendable, Identifiable {
    public static let currentSchemaVersion = 1

    public var id: UUID
    public var schemaVersion: Int
    public var title: String
    public var createdAt: Date
    public var updatedAt: Date
    public var outputDirectoryPath: String
    public var baseFilename: String
    public var durationMs: Int64
    public var width: Int
    public var height: Int
    public var preset: QualityPreset
    public var captureTarget: CaptureTargetKind
    public var includesSystemAudio: Bool
    public var includesWebcam: Bool
    public var overlayGeometry: OverlayGeometry?
    public var editState: EditState

    public var outputPaths: OutputPaths {
        OutputPaths(
            directory: URL(fileURLWithPath: outputDirectoryPath, isDirectory: true),
            baseName: baseFilename
        )
    }

    public init(
        id: UUID = UUID(),
        schemaVersion: Int = RecordingRecord.currentSchemaVersion,
        title: String,
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        outputDirectoryPath: String,
        baseFilename: String,
        durationMs: Int64,
        width: Int,
        height: Int,
        preset: QualityPreset,
        captureTarget: CaptureTargetKind,
        includesSystemAudio: Bool = false,
        includesWebcam: Bool = false,
        overlayGeometry: OverlayGeometry? = nil,
        editState: EditState? = nil
    ) {
        let safeDuration = max(0, durationMs)
        self.id = id
        self.schemaVersion = schemaVersion
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.outputDirectoryPath = outputDirectoryPath
        self.baseFilename = baseFilename
        self.durationMs = safeDuration
        self.width = max(0, width)
        self.height = max(0, height)
        self.preset = preset
        self.captureTarget = captureTarget
        self.includesSystemAudio = includesSystemAudio
        self.includesWebcam = includesWebcam
        self.overlayGeometry = overlayGeometry
        self.editState = editState ?? EditState(originalDurationMs: safeDuration)
    }
}
