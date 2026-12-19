import Foundation

public struct RemappedTranscript: Equatable, Sendable {
    public let document: TranscriptDocument
    public let cutBoundariesMs: [Int64]

    public var cues: [SubtitleCue] {
        SubtitleWriter.buildCues(from: document, cutBoundariesMs: cutBoundariesMs)
    }

    public var plainText: String { SubtitleWriter.formatPlainText(document) }
    public var srt: String { SubtitleWriter.formatSRT(cues: cues) }
}

public enum TranscriptRemapper {
    public static func remap(_ original: TranscriptDocument, through editState: EditState) -> RemappedTranscript {
        var editedDurationMs: Int64 = 0
        let slices = editState.keptRanges.map { range in
            let slice = Slice(original: range, editedStartMs: editedDurationMs)
            editedDurationMs += range.durationMs
            return slice
        }
        let cutBoundariesMs = slices.dropFirst().map(\.editedStartMs)
        if !slices.isEmpty, !editState.hasEdits, original.originalDurationMs == editedDurationMs {
            return RemappedTranscript(document: original, cutBoundariesMs: cutBoundariesMs)
        }

        var words: [TimedWord] = []
        var segments: [TranscriptSegment] = []
        if original.words.isEmpty {
            segments = remapSegments(original.segments, slices: slices)
        } else {
            var wordsBySlice = Array(repeating: [TimedWord](), count: slices.count)
            for word in original.words {
                guard let (index, clip) = majorityClip(startMs: word.startMs, endMs: word.endMs, slices: slices) else {
                    continue
                }
                wordsBySlice[index].append(TimedWord(
                    text: word.text, startMs: clip.lowerBound, endMs: clip.upperBound, confidence: word.confidence
                ))
            }
            for group in wordsBySlice where !group.isEmpty {
                let sorted = group.sorted { $0.startMs < $1.startMs }
                words.append(contentsOf: sorted)
                let text = SubtitleWriter.cleanText(sorted.map(\.text).joined(separator: " "))
                if !text.isEmpty, let first = sorted.first {
                    let endMs = sorted.reduce(first.endMs) { max($0, $1.endMs) }
                    segments.append(TranscriptSegment(
                        id: segmentID(segments.count), text: text, startMs: first.startMs, endMs: endMs
                    ))
                }
            }
        }

        let document = TranscriptDocument(
            schemaVersion: original.schemaVersion,
            localeIdentifier: original.localeIdentifier,
            originalDurationMs: editedDurationMs,
            words: words,
            segments: segments
        )
        return RemappedTranscript(document: document, cutBoundariesMs: cutBoundariesMs)
    }

    private struct Slice {
        let original: KeptRange
        let editedStartMs: Int64

        func editedTime(_ originalMs: Int64) -> Int64 {
            editedStartMs + (originalMs - original.startMs)
        }
    }

    private static func majorityClip(
        startMs: Int64, endMs: Int64, slices: [Slice]
    ) -> (index: Int, clip: ClosedRange<Int64>)? {
        var low = 0
        var high = slices.count
        while low < high {
            let mid = low + (high - low) / 2
            if slices[mid].original.endMs <= startMs {
                low = mid + 1
            } else {
                high = mid
            }
        }

        if startMs == endMs {
            if low == slices.count, let last = slices.last, startMs == last.original.endMs {
                low -= 1
            }
            guard low < slices.count, startMs >= slices[low].original.startMs else { return nil }
            let point = slices[low].editedTime(startMs)
            return (low, point...point)
        }

        var keptMs: Int64 = 0
        var largestOverlapMs: Int64 = 0
        var best: (Int, ClosedRange<Int64>)?
        for index in low..<slices.count {
            let slice = slices[index]
            guard slice.original.startMs < endMs else { break }
            let start = max(startMs, slice.original.startMs)
            let end = min(endMs, slice.original.endMs)
            let overlapMs = end - start
            keptMs += overlapMs
            if overlapMs > largestOverlapMs {
                largestOverlapMs = overlapMs
                best = (index, slice.editedTime(start)...slice.editedTime(end))
            }
        }
        return keptMs >= (endMs - startMs) - keptMs ? best : nil
    }

    private static func remapSegments(_ segments: [TranscriptSegment], slices: [Slice]) -> [TranscriptSegment] {
        segments.compactMap { segment -> TranscriptSegment? in
            guard segment.durationMs > 0,
                  let (_, clip) = majorityClip(startMs: segment.startMs, endMs: segment.endMs, slices: slices)
            else { return nil }
            return TranscriptSegment(id: segment.id, text: segment.text, startMs: clip.lowerBound, endMs: clip.upperBound)
        }
        .sorted { $0.startMs < $1.startMs }
    }

    private static func segmentID(_ index: Int) -> UUID {
        func byte(_ shift: Int) -> UInt8 { UInt8(truncatingIfNeeded: index >> shift) }
        return UUID(uuid: (0, 0, 0, 0, 0, 0, 0x80, 0, 0x80, byte(48), byte(40), byte(32), byte(24), byte(16), byte(8), byte(0)))
    }
}
