import Foundation

public struct SubtitleCue: Equatable, Hashable, Sendable {
    public let index: Int
    public let startMs: Int64
    public let endMs: Int64
    public let text: String

    public init(index: Int, startMs: Int64, endMs: Int64, text: String) {
        self.index = index
        self.startMs = max(0, startMs)
        self.endMs = max(self.startMs, endMs)
        self.text = text
    }
}

public enum SubtitleWriter {
    public static func formatPlainText(_ document: TranscriptDocument) -> String {
        document.plainText
    }

    public static func buildCues(
        from document: TranscriptDocument,
        maxCharacters: Int = 42,
        maxDurationMs: Int64 = 3_500,
        pauseBreakMs: Int64 = 700,
        minDurationMs: Int64 = 800
    ) -> [SubtitleCue] {
        let nonEmptyWords = document.words.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        if nonEmptyWords.isEmpty {
            return cuesFromSegments(document.segments, minDurationMs: minDurationMs)
        }

        var rawCues: [(startMs: Int64, endMs: Int64, text: String)] = []
        var currentWords: [TimedWord] = []
        var currentLength = 0

        func flush() {
            guard let first = currentWords.first, let last = currentWords.last else { return }
            let joined = joinWords(currentWords)
            if !joined.isEmpty {
                rawCues.append((first.startMs, max(first.startMs + 1, last.endMs), joined))
            }
            currentWords.removeAll(keepingCapacity: true)
            currentLength = 0
        }

        for word in nonEmptyWords {
            let tokenLength = sanitizeCueText(word.text).count
            if let first = currentWords.first, let prev = currentWords.last {
                let pause = word.startMs - prev.endMs
                let projectedDuration = word.endMs - first.startMs
                let projectedLength = currentLength + 1 + tokenLength
                let endedSentence = prev.text.trimmingCharacters(in: .whitespaces).last.map { ".?!".contains($0) } ?? false

                if pause > pauseBreakMs || projectedDuration > maxDurationMs || projectedLength > maxCharacters || endedSentence {
                    flush()
                }
            }
            currentLength = currentWords.isEmpty ? tokenLength : currentLength + 1 + tokenLength
            currentWords.append(word)
        }
        flush()

        return normalizeCues(rawCues, minDurationMs: minDurationMs, maxEndMs: document.originalDurationMs)
    }

    public static func formatSRT(_ document: TranscriptDocument) -> String {
        formatSRT(cues: buildCues(from: document))
    }

    public static func formatSRT(cues: [SubtitleCue]) -> String {
        cues.map { cue in
            "\(cue.index)\n\(formatSRTTimestamp(cue.startMs)) --> \(formatSRTTimestamp(cue.endMs))\n\(cue.text)"
        }
        .joined(separator: "\n\n")
    }

    public static func formatSRTTimestamp(_ ms: Int64) -> String {
        let clamped = max(0, ms)
        let hours = clamped / 3_600_000
        let minutes = (clamped % 3_600_000) / 60_000
        let seconds = (clamped % 60_000) / 1_000
        let millis = clamped % 1_000
        return String(format: "%02lld:%02lld:%02lld,%03lld", hours, minutes, seconds, millis)
    }

    private static func cuesFromSegments(
        _ segments: [TranscriptSegment],
        minDurationMs: Int64
    ) -> [SubtitleCue] {
        let raw = segments.compactMap { segment -> (Int64, Int64, String)? in
            let cleaned = sanitizeCueText(segment.text)
            guard !cleaned.isEmpty else { return nil }
            return (segment.startMs, max(segment.startMs + 1, segment.endMs), cleaned)
        }
        return normalizeCues(raw, minDurationMs: minDurationMs, maxEndMs: nil)
    }

    private static func normalizeCues(
        _ raw: [(startMs: Int64, endMs: Int64, text: String)],
        minDurationMs: Int64,
        maxEndMs: Int64?
    ) -> [SubtitleCue] {
        var result: [SubtitleCue] = []
        result.reserveCapacity(raw.count)

        for i in raw.indices {
            var start = max(0, raw[i].startMs)
            if let prev = result.last, start < prev.endMs {
                start = prev.endMs
            }

            var end = max(start + 1, raw[i].endMs)
            if end - start < minDurationMs {
                var targetEnd = start + minDurationMs
                if i + 1 < raw.count {
                    targetEnd = min(targetEnd, max(end, raw[i + 1].startMs))
                }
                if let maxEndMs, maxEndMs > 0 {
                    targetEnd = min(targetEnd, maxEndMs)
                }
                end = max(end, targetEnd)
            }

            result.append(SubtitleCue(index: result.count + 1, startMs: start, endMs: end, text: raw[i].text))
        }
        return result
    }

    private static func joinWords(_ words: [TimedWord]) -> String {
        let joined = words.map(\.text).joined(separator: " ")
        return sanitizeCueText(joined)
    }

    private static func sanitizeCueText(_ raw: String) -> String {
        raw.replacingOccurrences(of: "-->", with: "->")
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}
