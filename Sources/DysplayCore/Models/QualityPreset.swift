import AVFoundation
import Foundation

public enum OutputResolution: String, Codable, CaseIterable, Sendable, Identifiable {
    case native
    case p1080

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .native:
            "Native"
        case .p1080:
            "1080p"
        }
    }

    public var maxBounds: (width: Double, height: Double)? {
        switch self {
        case .native:
            nil
        case .p1080:
            (1920, 1080)
        }
    }
}

public enum QualityPreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case standard
    case compact

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .standard:
            "Standard (H.264)"
        case .compact:
            "Compact (HEVC)"
        }
    }

    public var codecTag: String {
        switch self {
        case .standard:
            "avc1"
        case .compact:
            "hvc1"
        }
    }

    public var videoCodecType: AVVideoCodecType {
        switch self {
        case .standard:
            .h264
        case .compact:
            .hevc
        }
    }

    public var frameRate: Int { 30 }

    public var keyFrameIntervalSeconds: Double { 2.0 }

    public var keyFrameIntervalFrames: Int {
        Int((Double(frameRate) * keyFrameIntervalSeconds).rounded())
    }

    public var allowFrameReordering: Bool { false }

    public var audioSampleRate: Double { 48_000 }

    public var audioChannelCount: Int { 2 }

    public var audioBitRate: Int { 160_000 }

    public func targetBitRate(width: Int, height: Int) -> Int {
        let pixels = max(1, width * height)
        let reference1080p = 1920 * 1080
        let scale = Double(pixels) / Double(reference1080p)

        let (baseBitRate, minBitRate, maxBitRate): (Double, Int, Int) = switch self {
        case .standard:
            (6_000_000, 2_500_000, 18_000_000)
        case .compact:
            (3_500_000, 1_500_000, 12_000_000)
        }

        let scaled = Int((baseBitRate * pow(scale, 0.75)).rounded())
        return min(max(scaled, minBitRate), maxBitRate)
    }
}
