import Foundation

public struct TimedWord: Equatable, Hashable, Codable, Sendable {
    public var text: String
    public var startMs: Int64
    public var endMs: Int64
    public var confidence: Double?

    public var durationMs: Int64 {
        endMs >= startMs ? endMs - startMs : 0
    }

    public init(text: String, startMs: Int64, endMs: Int64, confidence: Double? = nil) {
        let clampedStart = max(0, startMs)
        self.text = text
        self.startMs = clampedStart
        self.endMs = max(clampedStart, endMs)
        self.confidence = confidence
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let text = try container.decode(String.self, forKey: .text)
        let startMs = try container.decode(Int64.self, forKey: .startMs)
        let endMs = try container.decode(Int64.self, forKey: .endMs)
        let confidence = try container.decodeIfPresent(Double.self, forKey: .confidence)
        self.init(text: text, startMs: startMs, endMs: endMs, confidence: confidence)
    }
}

public struct TranscriptSegment: Equatable, Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    public var text: String
    public var startMs: Int64
    public var endMs: Int64

    public var durationMs: Int64 {
        endMs >= startMs ? endMs - startMs : 0
    }

    public init(id: UUID = UUID(), text: String, startMs: Int64, endMs: Int64) {
        let clampedStart = max(0, startMs)
        self.id = id
        self.text = text
        self.startMs = clampedStart
        self.endMs = max(clampedStart, endMs)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(UUID.self, forKey: .id)
        let text = try container.decode(String.self, forKey: .text)
        let startMs = try container.decode(Int64.self, forKey: .startMs)
        let endMs = try container.decode(Int64.self, forKey: .endMs)
        self.init(id: id, text: text, startMs: startMs, endMs: endMs)
    }
}

public struct TranscriptDocument: Equatable, Hashable, Codable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var localeIdentifier: String
    public let originalDurationMs: Int64
    public var words: [TimedWord]
    public var segments: [TranscriptSegment]

    public var plainText: String {
        let rawTexts = segments.isEmpty ? words.map(\.text) : segments.map(\.text)
        let separator = segments.isEmpty ? " " : "\n"
        return rawTexts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: separator)
    }

    public init(
        schemaVersion: Int = TranscriptDocument.currentSchemaVersion,
        localeIdentifier: String = Locale.current.identifier,
        originalDurationMs: Int64,
        words: [TimedWord] = [],
        segments: [TranscriptSegment] = []
    ) {
        let limit = max(0, originalDurationMs)
        self.schemaVersion = schemaVersion
        self.localeIdentifier = localeIdentifier
        self.originalDurationMs = limit
        self.words = words.map { word in
            let start = min(word.startMs, limit)
            let end = min(max(start, word.endMs), limit)
            return TimedWord(text: word.text, startMs: start, endMs: end, confidence: word.confidence)
        }
        self.segments = segments.map { segment in
            let start = min(segment.startMs, limit)
            let end = min(max(start, segment.endMs), limit)
            return TranscriptSegment(id: segment.id, text: segment.text, startMs: start, endMs: end)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        let localeIdentifier = try container.decode(String.self, forKey: .localeIdentifier)
        let originalDurationMs = try container.decode(Int64.self, forKey: .originalDurationMs)
        let words = try container.decode([TimedWord].self, forKey: .words)
        let segments = try container.decode([TranscriptSegment].self, forKey: .segments)
        self.init(
            schemaVersion: schemaVersion,
            localeIdentifier: localeIdentifier,
            originalDurationMs: originalDurationMs,
            words: words,
            segments: segments
        )
    }
}
