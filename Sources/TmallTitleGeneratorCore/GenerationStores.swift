import Foundation

public struct GenerationSettings: Codable, Equatable, Sendable {
    public static let defaultForbiddenWords = ["针织", "毛衣", "羊毛", "真丝", "纯棉", "棉麻", "皮革"]
    public static let defaultMaxRetries = 1
    public static let allowedMaxRetryValues = [0, 1, 2, 3]

    public var extraRules: String
    public var forbiddenWords: [String]
    public var maxRetries: Int

    public init(
        extraRules: String = "",
        forbiddenWords: [String] = Self.defaultForbiddenWords,
        maxRetries: Int = Self.defaultMaxRetries
    ) {
        self.extraRules = extraRules
        self.forbiddenWords = forbiddenWords
        self.maxRetries = Self.clampedMaxRetries(maxRetries)
    }

    enum CodingKeys: String, CodingKey {
        case extraRules = "extra_rules"
        case forbiddenWords = "forbidden_words"
        case maxRetries = "max_retries"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            extraRules: try container.decodeIfPresent(String.self, forKey: .extraRules) ?? "",
            forbiddenWords: try container.decodeIfPresent([String].self, forKey: .forbiddenWords) ?? Self.defaultForbiddenWords,
            maxRetries: try container.decodeIfPresent(Int.self, forKey: .maxRetries) ?? Self.defaultMaxRetries
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(extraRules, forKey: .extraRules)
        try container.encode(forbiddenWords, forKey: .forbiddenWords)
        try container.encode(maxRetries, forKey: .maxRetries)
    }

    private static func clampedMaxRetries(_ value: Int) -> Int {
        min(3, max(0, value))
    }
}

public struct GenerationHistoryRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let inputPath: String
    public let outputPath: String
    public let fileName: String
    public let createdAt: Date
    public let elapsedSeconds: Double
    public let total: Int
    public let processed: Int
    public let skipped: Int
    public let failed: Int
    public let errorSummary: [String]

    public init(
        id: UUID = UUID(),
        inputPath: String,
        outputPath: String,
        fileName: String,
        createdAt: Date = Date(),
        elapsedSeconds: Double,
        total: Int,
        processed: Int,
        skipped: Int,
        failed: Int,
        errorSummary: [String]
    ) {
        self.id = id
        self.inputPath = inputPath
        self.outputPath = outputPath
        self.fileName = fileName
        self.createdAt = createdAt
        self.elapsedSeconds = elapsedSeconds
        self.total = total
        self.processed = processed
        self.skipped = skipped
        self.failed = failed
        self.errorSummary = errorSummary
    }
}

public enum GenerationStorageLocations {
    public static var applicationSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("TmallTitleGenerator", isDirectory: true)
    }

    public static var settingsURL: URL {
        applicationSupportDirectory.appendingPathComponent("settings.json")
    }

    public static var historyURL: URL {
        applicationSupportDirectory.appendingPathComponent("history.json")
    }
}

public final class GenerationSettingsStore: @unchecked Sendable {
    public let storageURL: URL
    private let encoder: JSONEncoder
    private let decoder = JSONDecoder()

    public init(storageURL: URL = GenerationStorageLocations.settingsURL) {
        self.storageURL = storageURL
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    }

    public func load() throws -> GenerationSettings {
        guard FileManager.default.fileExists(atPath: storageURL.path) else {
            return GenerationSettings()
        }

        return try decoder.decode(GenerationSettings.self, from: Data(contentsOf: storageURL))
    }

    public func save(_ settings: GenerationSettings) throws {
        try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(settings).write(to: storageURL, options: .atomic)
    }
}

public final class GenerationHistoryStore: @unchecked Sendable {
    public let storageURL: URL
    private let encoder: JSONEncoder
    private let decoder = JSONDecoder()
    private let limit: Int

    public init(storageURL: URL = GenerationStorageLocations.historyURL, limit: Int = 50) {
        self.storageURL = storageURL
        self.limit = limit
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
    }

    public func load() throws -> [GenerationHistoryRecord] {
        guard FileManager.default.fileExists(atPath: storageURL.path) else {
            return []
        }

        let records = try decoder.decode([GenerationHistoryRecord].self, from: Data(contentsOf: storageURL))
        return capped(records)
    }

    public func save(_ records: [GenerationHistoryRecord]) throws {
        try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(capped(records)).write(to: storageURL, options: .atomic)
    }

    public func prepend(_ record: GenerationHistoryRecord) throws {
        try save([record] + load())
    }

    private func capped(_ records: [GenerationHistoryRecord]) -> [GenerationHistoryRecord] {
        Array(records.sorted { $0.createdAt > $1.createdAt }.prefix(limit))
    }
}
