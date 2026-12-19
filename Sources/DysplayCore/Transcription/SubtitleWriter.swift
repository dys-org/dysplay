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
        let usesSegments = !document.segments.isEmpty
        let texts = usesSegments ? document.segments.map(\.text) : document.words.map(\.text)
        return texts.map(cleanText).filter { !$0.isEmpty }.joined(separator: usesSegments ? "\n" : " ")
    }

    public static func buildCues(
        from document: TranscriptDocument,
        maxCharacters: Int = 42,
        maxDurationMs: Int64 = 3_500,
        pauseBreakMs: Int64 = 700,
        minDurationMs: Int64 = 800
    ) -> [SubtitleCue] {
        buildCues(
            from: document, cutBoundariesMs: [], maxCharacters: maxCharacters,
            maxDurationMs: maxDurationMs, pauseBreakMs: pauseBreakMs, minDurationMs: minDurationMs
        )
    }

    public static func buildCues(
        from document: TranscriptDocument,
        cutBoundariesMs: [Int64],
        maxCharacters: Int = 42,
        maxDurationMs: Int64 = 3_500,
        pauseBreakMs: Int64 = 700,
        minDurationMs: Int64 = 800
    ) -> [SubtitleCue] {
        let durationMs = document.originalDurationMs
        guard durationMs > 0 else { return [] }
        let cuts = Set(cutBoundariesMs.filter { $0 > 0 && $0 < durationMs }).sorted()
        let words = document.words.compactMap {
            cueSpan($0.text, startMs: $0.startMs, endMs: $0.endMs, durationMs: durationMs)
        }.sorted { $0.startMs < $1.startMs }
        let rawCues = if words.isEmpty {
            document.segments.compactMap {
                cueSpan($0.text, startMs: $0.startMs, endMs: $0.endMs, durationMs: durationMs)
            }.sorted { $0.startMs < $1.startMs }
        } else {
            groupWords(words, cuts: cuts, maxCharacters: maxCharacters, maxDurationMs: maxDurationMs, pauseBreakMs: pauseBreakMs)
        }
        return normalizeCues(rawCues, cuts: cuts, minDurationMs: minDurationMs, durationMs: durationMs)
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

    private struct CueSpan {
        let startMs: Int64
        var endMs: Int64
        var text: String
    }

    private static func cueSpan(_ text: String, startMs: Int64, endMs: Int64, durationMs: Int64) -> CueSpan? {
        let cleaned = cleanText(text).replacingOccurrences(of: "-->", with: "->")
        guard !cleaned.isEmpty else { return nil }
        let latestDisplayStartMs = durationMs - 1
        return CueSpan(startMs: min(startMs, latestDisplayStartMs), endMs: endMs, text: cleaned)
    }

    private static func groupWords(
        _ words: [CueSpan], cuts: [Int64], maxCharacters: Int, maxDurationMs: Int64, pauseBreakMs: Int64
    ) -> [CueSpan] {
        var groups: [CueSpan] = []
        var cutIndex = 0
        var current: CueSpan?
        var currentLength = 0
        for word in words {
            let crossedCut = cutIndex < cuts.count && cuts[cutIndex] <= word.startMs
            while cutIndex < cuts.count, cuts[cutIndex] <= word.startMs { cutIndex += 1 }
            let wordLength = word.text.count
            if var group = current {
                let length = currentLength + 1 + wordLength
                let endMs = max(group.endMs, word.endMs)
                let endedSentence = group.text.last.map { ".?!".contains($0) } ?? false
                let split = crossedCut || word.startMs - group.endMs > pauseBreakMs
                    || endMs - group.startMs > maxDurationMs || length > maxCharacters || endedSentence
                if !split || word.startMs == group.startMs {
                    group.text += " " + word.text
                    group.endMs = endMs
                    current = group
                    currentLength = length
                    continue
                }
                groups.append(group)
            }
            current = word
            currentLength = wordLength
        }
        if let current { groups.append(current) }
        return groups
    }

    private static func normalizeCues(
        _ raw: [CueSpan], cuts: [Int64], minDurationMs: Int64, durationMs: Int64
    ) -> [SubtitleCue] {
        var result: [SubtitleCue] = []
        var cutIndex = 0
        var index = 0
        while index < raw.count {
            var span = raw[index]
            index += 1
            while index < raw.count, raw[index].startMs == span.startMs {
                span.text += " " + raw[index].text
                span.endMs = max(span.endMs, raw[index].endMs)
                index += 1
            }
            while cutIndex < cuts.count, cuts[cutIndex] <= span.startMs { cutIndex += 1 }
            let nextCut = cutIndex < cuts.count ? cuts[cutIndex] : durationMs
            let nextCue = index < raw.count ? raw[index].startMs : durationMs
            let limit = min(nextCut, nextCue)
            guard limit > span.startMs else { continue }
            let minimumEnd = span.startMs + min(limit - span.startMs, max(1, minDurationMs))
            let endMs = min(limit, max(span.endMs, minimumEnd))
            result.append(SubtitleCue(index: result.count + 1, startMs: span.startMs, endMs: endMs, text: span.text))
        }
        return result
    }

    static func cleanText(_ raw: String) -> String {
        raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
