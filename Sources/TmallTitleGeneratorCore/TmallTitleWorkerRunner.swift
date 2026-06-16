import Foundation

public enum TmallWorkerRunError: LocalizedError, Equatable, Sendable {
    case workerMissing
    case failed(String)
    case invalidOutput(String)

    public var errorDescription: String? {
        switch self {
        case .workerMissing:
            "找不到天猫标题生成 worker。"
        case .failed(let message):
            message
        case .invalidOutput(let output):
            "worker 返回格式异常：\(output)"
        }
    }
}

public final class TmallTitleWorkerRunner: @unchecked Sendable {
    private let pythonExecutable: URL
    private let workerScript: URL
    private let decoder = JSONDecoder()

    public init(
        pythonExecutable: URL = URL(fileURLWithPath: "/usr/bin/python3"),
        workerScript: URL
    ) {
        self.pythonExecutable = pythonExecutable
        self.workerScript = workerScript
    }

    public func run(inputURL: URL, overwriteExisting: Bool) async throws -> WorkerRunSummary {
        try await run(
            inputURL: inputURL,
            overwriteExisting: overwriteExisting,
            maxWorkers: 3,
            maxRetries: nil,
            settingsURL: nil,
            onProgress: nil
        )
    }

    public func run(
        inputURL: URL,
        overwriteExisting: Bool,
        maxWorkers: Int,
        maxRetries: Int? = nil,
        settingsURL: URL? = nil,
        onProgress: (@Sendable (WorkerProgressEvent) -> Void)? = nil
    ) async throws -> WorkerRunSummary {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let summary = try self.runSynchronously(
                        inputURL: inputURL,
                        overwriteExisting: overwriteExisting,
                        maxWorkers: maxWorkers,
                        maxRetries: maxRetries,
                        settingsURL: settingsURL,
                        onProgress: onProgress
                    )
                    continuation.resume(returning: summary)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func runSynchronously(
        inputURL: URL,
        overwriteExisting: Bool,
        maxWorkers: Int,
        maxRetries: Int?,
        settingsURL: URL?,
        onProgress: (@Sendable (WorkerProgressEvent) -> Void)?
    ) throws -> WorkerRunSummary {
        guard FileManager.default.isReadableFile(atPath: workerScript.path) else {
            throw TmallWorkerRunError.workerMissing
        }

        let process = Process()
        process.executableURL = pythonExecutable
        var arguments = [
            workerScript.path,
            inputURL.path,
            "--max-workers",
            String(max(1, min(5, maxWorkers))),
        ]
        if overwriteExisting {
            arguments.append("--overwrite")
        }
        if let maxRetries {
            arguments.append(contentsOf: ["--max-retries", String(max(0, min(3, maxRetries)))])
        }
        if let settingsURL {
            arguments.append(contentsOf: ["--settings-json", settingsURL.path])
        }
        process.arguments = arguments

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        let stream = JSONLineStream(
            onProgress: onProgress,
            decoder: decoder
        )
        outputPipe.fileHandleForReading.readabilityHandler = { fileHandle in
            stream.append(fileHandle.availableData)
        }

        try process.run()
        process.waitUntilExit()
        outputPipe.fileHandleForReading.readabilityHandler = nil
        stream.append(outputPipe.fileHandleForReading.readDataToEndOfFile())
        stream.finish()

        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        let errorOutput = String(data: errorData, encoding: .utf8) ?? ""

        if process.terminationStatus != 0 {
            if let failure = decodeLastJSONLine(WorkerFailurePayload.self, from: errorOutput) {
                throw TmallWorkerRunError.failed(failure.error)
            }
            let message = errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            throw TmallWorkerRunError.failed(message.isEmpty ? "worker 执行失败。" : message)
        }

        guard let summary = stream.summary else {
            throw TmallWorkerRunError.invalidOutput(stream.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return summary
    }

    private func decodeLastJSONLine<T: Decodable>(_ type: T.Type, from text: String) -> T? {
        let lines = text
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .reversed()

        for line in lines {
            guard let data = line.data(using: .utf8) else {
                continue
            }
            if let value = try? decoder.decode(type, from: data) {
                return value
            }
        }

        return nil
    }
}

private final class JSONLineStream: @unchecked Sendable {
    private let lock = NSLock()
    private let onProgress: (@Sendable (WorkerProgressEvent) -> Void)?
    private let decoder: JSONDecoder
    private var buffer = Data()
    private(set) var summary: WorkerRunSummary?
    private(set) var output = ""

    init(onProgress: (@Sendable (WorkerProgressEvent) -> Void)?, decoder: JSONDecoder) {
        self.onProgress = onProgress
        self.decoder = decoder
    }

    func append(_ data: Data) {
        guard !data.isEmpty else {
            return
        }

        lock.lock()
        buffer.append(data)
        while let newlineIndex = buffer.firstIndex(of: 10) {
            let lineData = buffer[..<newlineIndex]
            buffer.removeSubrange(...newlineIndex)
            consumeLine(Data(lineData))
        }
        lock.unlock()
    }

    func finish() {
        lock.lock()
        if !buffer.isEmpty {
            consumeLine(buffer)
            buffer.removeAll()
        }
        lock.unlock()
    }

    private func consumeLine(_ lineData: Data) {
        guard let line = String(data: lineData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !line.isEmpty else {
            return
        }

        output += line + "\n"

        if let event = try? decoder.decode(WorkerProgressEvent.self, from: Data(line.utf8)) {
            onProgress?(event)
            return
        }

        if let decodedSummary = try? decoder.decode(WorkerRunSummary.self, from: Data(line.utf8)) {
            summary = decodedSummary
        }
    }
}
