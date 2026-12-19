import Foundation

public enum AppSupportStoreError: Error, Equatable, Sendable {
    case recordNotFound(UUID)
    case originalTranscriptAlreadyExists(UUID)
}

public struct AppSupportStore: Sendable {
    public let baseDirectory: URL

    public init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory.standardizedFileURL
        } else {
            let appSupport = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)
                .first ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support", isDirectory: true)
            self.baseDirectory = appSupport.appendingPathComponent("Dysplay", isDirectory: true)
        }
    }

    public var recordingsDirectory: URL {
        baseDirectory.appendingPathComponent("recordings", isDirectory: true)
    }

    public func recordingDirectory(for id: UUID) -> URL {
        recordingsDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    public func recordURL(for id: UUID) -> URL {
        recordingDirectory(for: id).appendingPathComponent("record.json", isDirectory: false)
    }

    public func originalTranscriptURL(for id: UUID) -> URL {
        recordingDirectory(for: id).appendingPathComponent("transcript.json", isDirectory: false)
    }

    public func saveRecord(_ record: RecordingRecord) throws {
        let directory = recordingDirectory(for: record.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try makeEncoder().encode(record)
        try data.write(to: recordURL(for: record.id), options: .atomic)
    }

    public func loadRecord(id: UUID) throws -> RecordingRecord {
        let url = recordURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw AppSupportStoreError.recordNotFound(id)
        }
        let data = try Data(contentsOf: url)
        return try makeDecoder().decode(RecordingRecord.self, from: data)
    }

    public func loadAllRecords() throws -> [RecordingRecord] {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: recordingsDirectory.path) else {
            return []
        }

        let entries = try fileManager.contentsOfDirectory(
            at: recordingsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )

        let decoder = makeDecoder()
        var records: [RecordingRecord] = []
        for entry in entries {
            let fileURL = entry.appendingPathComponent("record.json", isDirectory: false)
            guard fileManager.fileExists(atPath: fileURL.path) else { continue }
            let data = try Data(contentsOf: fileURL)
            let record = try decoder.decode(RecordingRecord.self, from: data)
            records.append(record)
        }

        return records.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt > rhs.createdAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    public func deleteRecord(id: UUID) throws {
        let directory = recordingDirectory(for: id)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }

    public func saveOriginalTranscript(_ transcript: TranscriptDocument, for recordingID: UUID) throws {
        let fileManager = FileManager.default
        let directory = recordingDirectory(for: recordingID)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let destinationURL = originalTranscriptURL(for: recordingID)
        let tempURL = directory.appendingPathComponent(".transcript-\(UUID().uuidString).tmp", isDirectory: false)
        let data = try makeEncoder().encode(transcript)
        try data.write(to: tempURL, options: .atomic)
        defer { try? fileManager.removeItem(at: tempURL) }

        do {
            try fileManager.linkItem(at: tempURL, to: destinationURL)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            throw AppSupportStoreError.originalTranscriptAlreadyExists(recordingID)
        } catch let error as POSIXError where error.code == .EEXIST {
            throw AppSupportStoreError.originalTranscriptAlreadyExists(recordingID)
        }
    }

    public func loadOriginalTranscript(for recordingID: UUID) throws -> TranscriptDocument? {
        let url = originalTranscriptURL(for: recordingID)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        let data = try Data(contentsOf: url)
        return try makeDecoder().decode(TranscriptDocument.self, from: data)
    }

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true)))
        }
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let date = try? Date(string, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)) {
                return date
            }
            if let date = try? Date(string, strategy: .iso8601) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO 8601 date: \(string)")
        }
        return decoder
    }
}
