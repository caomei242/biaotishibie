import Foundation

public struct WorkerRunSummary: Decodable, Equatable, Sendable {
    public let ok: Bool
    public let outputPath: String
    public let total: Int
    public let processed: Int
    public let skipped: Int
    public let errors: [String]
    public let elapsedSeconds: Double
    public let failed: Int

    enum CodingKeys: String, CodingKey {
        case ok
        case outputPath = "output_path"
        case total
        case processed
        case skipped
        case errors
        case elapsedSeconds = "elapsed_seconds"
        case failed
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decode(Bool.self, forKey: .ok)
        outputPath = try container.decode(String.self, forKey: .outputPath)
        total = try container.decode(Int.self, forKey: .total)
        processed = try container.decode(Int.self, forKey: .processed)
        skipped = try container.decode(Int.self, forKey: .skipped)
        errors = try container.decode([String].self, forKey: .errors)
        elapsedSeconds = try container.decodeIfPresent(Double.self, forKey: .elapsedSeconds) ?? 0
        failed = try container.decodeIfPresent(Int.self, forKey: .failed) ?? max(0, total - processed - skipped)
    }
}

public struct WorkerFailurePayload: Decodable, Equatable, Sendable {
    public let ok: Bool
    public let error: String
}

public enum WorkerProgressEventName: String, Decodable, Equatable, Sendable {
    case rowStarted = "row_started"
    case rowFinished = "row_finished"
}

public enum WorkerRowStatus: String, Codable, Equatable, Sendable {
    case running
    case processed
    case skipped
    case failed
}

public struct WorkerProgressEvent: Decodable, Equatable, Sendable, Identifiable {
    public var id: String { "\(rowNumber)-\(event.rawValue)-\(status.rawValue)" }

    public let event: WorkerProgressEventName
    public let rowNumber: Int
    public let status: WorkerRowStatus
    public let titleLength: Int?
    public let elapsedSeconds: Double
    public let message: String?
    public let errorSummary: String?

    enum CodingKeys: String, CodingKey {
        case event
        case rowNumber = "row_number"
        case status
        case titleLength = "title_length"
        case elapsedSeconds = "elapsed_seconds"
        case message
        case errorSummary = "error_summary"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        event = try container.decode(WorkerProgressEventName.self, forKey: .event)
        rowNumber = try container.decode(Int.self, forKey: .rowNumber)
        status = try container.decode(WorkerRowStatus.self, forKey: .status)
        titleLength = try container.decodeIfPresent(Int.self, forKey: .titleLength)
        elapsedSeconds = try container.decodeIfPresent(Double.self, forKey: .elapsedSeconds) ?? 0
        message = try container.decodeIfPresent(String.self, forKey: .message)
        errorSummary = try container.decodeIfPresent(String.self, forKey: .errorSummary)
    }
}
