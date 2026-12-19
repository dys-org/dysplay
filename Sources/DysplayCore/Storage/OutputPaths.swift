import Foundation

public struct OutputPaths: Equatable, Hashable, Sendable {
    public let directory: URL
    public let baseName: String

    public init(directory: URL, baseName: String) {
        self.directory = directory.standardizedFileURL
        self.baseName = Self.sanitizedBaseName(baseName)
    }

    public var videoURL: URL {
        directory.appendingPathComponent("\(baseName).mp4", isDirectory: false)
    }

    public var transcriptTextURL: URL {
        directory.appendingPathComponent("\(baseName).txt", isDirectory: false)
    }

    public var subtitlesURL: URL {
        directory.appendingPathComponent("\(baseName).srt", isDirectory: false)
    }

    public var allURLs: [URL] {
        [videoURL, transcriptTextURL, subtitlesURL]
    }

    public func anyFileExists(fileManager: FileManager = .default) -> Bool {
        allURLs.contains { fileManager.fileExists(atPath: $0.path) }
    }

    public func copyVariant(
        suffix: String = "Edited",
        fileManager: FileManager = .default
    ) -> OutputPaths {
        let cleanedSuffix = Self.sanitizedBaseName(suffix)
        return Self.unique(
            in: directory,
            baseName: "\(baseName) (\(cleanedSuffix))",
            fileManager: fileManager
        )
    }

    public static func sanitizedBaseName(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\\0")
        let replaced = raw.unicodeScalars.map { scalar in
            forbidden.contains(scalar) ? "-" : String(scalar)
        }.joined()

        var trimSet = CharacterSet.whitespacesAndNewlines
        trimSet.insert(charactersIn: ".-")
        let trimmed = replaced.trimmingCharacters(in: trimSet)
        return trimmed.isEmpty ? "Recording" : trimmed
    }

    public static func defaultBaseName(for date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "'Dysplay' yyyy-MM-dd HH-mm-ss"
        return formatter.string(from: date)
    }

    public static func unique(
        in directory: URL,
        baseName: String,
        fileManager: FileManager = .default
    ) -> OutputPaths {
        let sanitized = sanitizedBaseName(baseName)
        let candidate = OutputPaths(directory: directory, baseName: sanitized)
        if !candidate.anyFileExists(fileManager: fileManager) {
            return candidate
        }

        var counter = 2
        while true {
            let numbered = OutputPaths(directory: directory, baseName: "\(sanitized) \(counter)")
            if !numbered.anyFileExists(fileManager: fileManager) {
                return numbered
            }
            counter += 1
        }
    }
}
