import AVFoundation

public struct EditedComposition {
    public let composition: AVMutableComposition
    public let expectedDuration: CMTime
    public let hasAudio: Bool

    public var expectedDurationMs: Int64 {
        expectedDuration.convertScale(1_000, method: .roundHalfAwayFromZero).value
    }
}

public enum CompositionBuilder {
    public static func build(asset: sending AVAsset, edits: EditState) async throws -> sending EditedComposition {
        let duration = try await asset.load(.duration)
        guard duration.isNumeric, duration > .zero else { throw VideoExportError.invalidDuration }
        let bounds = CMTimeRange(start: .zero, duration: duration)
        let ranges = edits.keptRanges.map { $0.timeRange.intersection(bounds) }.filter { !$0.isEmpty && $0.isValid }
        guard !ranges.isEmpty else { throw VideoExportError.emptyEdit }
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoExportError.missingTrack(.video)
        }
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let composition = AVMutableComposition()
        for source in [video] + audio {
            guard let track = composition.addMutableTrack(
                withMediaType: source.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid
            ) else { throw VideoExportError.missingTrack(source.mediaType) }
            if source === video { track.preferredTransform = try await source.load(.preferredTransform) }
            let available = try await source.load(.timeRange)
            var cursor = CMTime.zero
            for range in ranges {
                let overlap = range.intersection(available)
                if overlap.isValid, !overlap.isEmpty {
                    try track.insertTimeRange(overlap, of: source, at: cursor + (overlap.start - range.start))
                }
                cursor = cursor + range.duration
            }
        }
        return EditedComposition(
            composition: composition, expectedDuration: ranges.reduce(.zero) { $0 + $1.duration }, hasAudio: !audio.isEmpty
        )
    }
}
