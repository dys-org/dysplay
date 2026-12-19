import CoreMedia
import Foundation

public struct KeptRange: Equatable, Hashable, Codable, Sendable {
    public var startMs: Int64
    public var endMs: Int64

    public var durationMs: Int64 {
        max(0, endMs - startMs)
    }

    public var timeRange: CMTimeRange {
        CMTimeRange(
            start: CMTime(value: startMs, timescale: 1_000),
            duration: CMTime(value: durationMs, timescale: 1_000)
        )
    }

    public init(startMs: Int64, endMs: Int64) {
        let clampedStart = max(0, startMs)
        self.startMs = clampedStart
        self.endMs = max(clampedStart, endMs)
    }
}

public struct EditState: Equatable, Hashable, Codable, Sendable {
    public let originalDurationMs: Int64
    public private(set) var keptRanges: [KeptRange]

    public var editedDurationMs: Int64 {
        keptRanges.reduce(0) { $0 + $1.durationMs }
    }

    public var hasEdits: Bool {
        if originalDurationMs == 0 {
            return !keptRanges.isEmpty
        }
        return keptRanges != [KeptRange(startMs: 0, endMs: originalDurationMs)]
    }

    public init(originalDurationMs: Int64, keptRanges: [KeptRange]? = nil) {
        let clampedDuration = max(0, originalDurationMs)
        self.originalDurationMs = clampedDuration
        if let keptRanges {
            self.keptRanges = Self.normalize(keptRanges, maxDurationMs: clampedDuration)
        } else if clampedDuration > 0 {
            self.keptRanges = [KeptRange(startMs: 0, endMs: clampedDuration)]
        } else {
            self.keptRanges = []
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let duration = try container.decode(Int64.self, forKey: .originalDurationMs)
        let ranges = try container.decode([KeptRange].self, forKey: .keptRanges)
        self.init(originalDurationMs: duration, keptRanges: ranges)
    }

    public mutating func trim(startMs: Int64, endMs: Int64) {
        let trimStart = max(0, min(startMs, originalDurationMs))
        let trimEnd = max(trimStart, min(endMs, originalDurationMs))
        guard trimEnd > trimStart else {
            keptRanges = []
            return
        }

        var trimmed: [KeptRange] = []
        for range in keptRanges {
            let intersectionStart = max(range.startMs, trimStart)
            let intersectionEnd = min(range.endMs, trimEnd)
            if intersectionEnd > intersectionStart {
                trimmed.append(KeptRange(startMs: intersectionStart, endMs: intersectionEnd))
            }
        }
        keptRanges = Self.normalize(trimmed, maxDurationMs: originalDurationMs)
    }

    public mutating func removeRange(startMs: Int64, endMs: Int64) {
        let cutStart = max(0, min(startMs, originalDurationMs))
        let cutEnd = max(cutStart, min(endMs, originalDurationMs))
        guard cutEnd > cutStart else { return }

        var remaining: [KeptRange] = []
        for range in keptRanges {
            if range.endMs <= cutStart || range.startMs >= cutEnd {
                remaining.append(range)
            } else {
                if range.startMs < cutStart {
                    remaining.append(KeptRange(startMs: range.startMs, endMs: cutStart))
                }
                if range.endMs > cutEnd {
                    remaining.append(KeptRange(startMs: cutEnd, endMs: range.endMs))
                }
            }
        }
        keptRanges = Self.normalize(remaining, maxDurationMs: originalDurationMs)
    }

    public func mapOriginalToEdited(_ originalMs: Int64) -> Int64? {
        guard !keptRanges.isEmpty else { return nil }

        var offset: Int64 = 0
        for (index, range) in keptRanges.enumerated() {
            if originalMs < range.startMs {
                return nil
            }
            if originalMs < range.endMs {
                return offset + (originalMs - range.startMs)
            }
            let isLast = index == keptRanges.count - 1
            if isLast && originalMs == range.endMs {
                return offset + range.durationMs
            }
            offset += range.durationMs
        }
        return nil
    }

    public func mapEditedToOriginal(_ editedMs: Int64) -> Int64? {
        guard editedMs >= 0, !keptRanges.isEmpty else { return nil }

        var offset: Int64 = 0
        for (index, range) in keptRanges.enumerated() {
            let nextOffset = offset + range.durationMs
            if editedMs < nextOffset {
                return range.startMs + (editedMs - offset)
            }
            let isLast = index == keptRanges.count - 1
            if isLast && editedMs == nextOffset {
                return range.endMs
            }
            offset = nextOffset
        }
        return nil
    }

    public func mapSubEditToOriginal(_ subEdit: EditState) -> EditState {
        guard hasEdits else { return subEdit }
        var mapped: [KeptRange] = []
        var cursor: Int64 = 0
        for kept in keptRanges {
            let sliceEnd = cursor + kept.durationMs
            for sub in subEdit.keptRanges {
                let overlapStart = max(cursor, sub.startMs)
                let overlapEnd = min(sliceEnd, sub.endMs)
                if overlapEnd > overlapStart {
                    let origStart = kept.startMs + (overlapStart - cursor)
                    let origEnd = kept.startMs + (overlapEnd - cursor)
                    mapped.append(KeptRange(startMs: origStart, endMs: origEnd))
                }
            }
            cursor = sliceEnd
        }
        return EditState(originalDurationMs: originalDurationMs, keptRanges: mapped)
    }

    public static func normalize(_ ranges: [KeptRange], maxDurationMs: Int64) -> [KeptRange] {
        let limit = max(0, maxDurationMs)
        guard limit > 0 else { return [] }

        let clamped = ranges.compactMap { range -> KeptRange? in
            let start = max(0, min(range.startMs, limit))
            let end = max(start, min(range.endMs, limit))
            return end > start ? KeptRange(startMs: start, endMs: end) : nil
        }
        .sorted { lhs, rhs in
            if lhs.startMs != rhs.startMs {
                return lhs.startMs < rhs.startMs
            }
            return lhs.endMs < rhs.endMs
        }

        var merged: [KeptRange] = []
        for range in clamped {
            if let last = merged.last, range.startMs <= last.endMs {
                merged[merged.count - 1] = KeptRange(
                    startMs: last.startMs,
                    endMs: max(last.endMs, range.endMs)
                )
            } else {
                merged.append(range)
            }
        }
        return merged
    }
}
