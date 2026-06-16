import AppKit
import Foundation
import TmallTitleGeneratorCore

private let apiKeyEnvironmentName = "GRSAI_API_KEY"
private let missingAPIKeyMessage = "缺少环境变量 GRSAI_API_KEY。如 key 已暴露，请先轮换并配置新 key。"

struct RowProgressDisplay: Identifiable, Equatable {
    let rowNumber: Int
    var status: WorkerRowStatus
    var titleLength: Int?
    var elapsedSeconds: Double
    var message: String
    var errorSummary: String?

    var id: Int { rowNumber }
}

@MainActor
final class TitleGenerationViewModel: ObservableObject {
    enum RunState: Equatable {
        case idle
        case ready
        case running
        case succeeded
        case failed
    }

    @Published var isDropTargeted = false
    @Published var selectedFileURL: URL?
    @Published var overwriteExisting = false
    @Published var state: RunState = .idle
    @Published var statusMessage = "等待拖入 .xlsx 文件。"
    @Published var outputPath: String?
    @Published var elapsedSeconds = 0.0
    @Published var processedCount = 0
    @Published var skippedCount = 0
    @Published var totalCount = 0
    @Published var rowWarnings: [String] = []
    @Published var maxWorkers = 3
    @Published var rowStates: [RowProgressDisplay] = []
    @Published var settings = GenerationSettings()
    @Published var historyRecords: [GenerationHistoryRecord] = []
    @Published var isSettingsPresented = false

    private let environment: [String: String]
    private let settingsStore: GenerationSettingsStore
    private let historyStore: GenerationHistoryStore

    init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        settingsStore: GenerationSettingsStore = GenerationSettingsStore(),
        historyStore: GenerationHistoryStore = GenerationHistoryStore()
    ) {
        self.environment = environment
        self.settingsStore = settingsStore
        self.historyStore = historyStore
        settings = (try? settingsStore.load()) ?? GenerationSettings()
        historyRecords = (try? historyStore.load()) ?? []
        if !hasAPIKey {
            state = .failed
            statusMessage = missingAPIKeyMessage
        }
    }

    var hasAPIKey: Bool {
        let apiKey = environment[apiKeyEnvironmentName]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !apiKey.isEmpty
    }

    var selectedFileName: String {
        selectedFileURL?.lastPathComponent ?? "未选择文件"
    }

    var canGenerate: Bool {
        selectedFileURL != nil && state != .running && hasAPIKey
    }

    var canRetryCurrentOutput: Bool {
        guard let outputPath else {
            return false
        }
        return state != .running && hasAPIKey && FileManager.default.isReadableFile(atPath: outputPath)
    }

    var canRetryHistoryRecord: Bool {
        state != .running && hasAPIKey
    }

    var finishedRowCount: Int {
        rowStates.filter { $0.status == .processed || $0.status == .failed || $0.status == .skipped }.count
    }

    var failedCount: Int {
        rowStates.filter { $0.status == .failed }.count
    }

    var progressFraction: Double? {
        let denominator = totalCount > 0 ? totalCount : rowStates.count
        guard denominator > 0 else {
            return nil
        }
        return min(1, Double(finishedRowCount) / Double(denominator))
    }

    func handleDroppedFiles(_ urls: [URL]) {
        guard let file = urls.first(where: { $0.pathExtension.lowercased() == "xlsx" }) else {
            state = .failed
            statusMessage = "请拖入同格式 .xlsx 文件。"
            return
        }

        selectedFileURL = file.standardizedFileURL
        outputPath = nil
        elapsedSeconds = 0
        processedCount = 0
        skippedCount = 0
        totalCount = 0
        rowWarnings = []
        rowStates = []

        if hasAPIKey {
            state = .ready
            statusMessage = "已选择文件，可以开始生成。"
        } else {
            state = .failed
            statusMessage = missingAPIKeyMessage
        }
    }

    func handleFileSelectionFailure(_ error: Error) {
        state = .failed
        statusMessage = "选择文件失败：\(error.localizedDescription)"
    }

    func generate() {
        guard let selectedFileURL else {
            state = .failed
            statusMessage = "请先拖入 .xlsx 文件。"
            return
        }

        runGeneration(inputURL: selectedFileURL, overwriteExistingForRun: overwriteExisting, retryMode: false)
    }

    func retryBlankRowsFromCurrentOutput() {
        guard let outputPath else {
            state = .failed
            statusMessage = "没有可重试的输出文件。"
            return
        }

        retryBlankRows(inputURL: URL(fileURLWithPath: outputPath))
    }

    func retryBlankRows(from record: GenerationHistoryRecord) {
        retryBlankRows(inputURL: URL(fileURLWithPath: record.outputPath))
    }

    func revealOutput() {
        guard let outputPath else {
            return
        }

        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: outputPath)])
    }

    func saveSettings() {
        do {
            try settingsStore.save(settings)
            isSettingsPresented = false
            statusMessage = selectedFileURL == nil ? "配置已保存，等待拖入 .xlsx 文件。" : "配置已保存，可以开始生成。"
        } catch {
            state = .failed
            statusMessage = "保存配置失败：\(error.localizedDescription)"
        }
    }

    func resetSettings() {
        settings = GenerationSettings()
    }

    private func retryBlankRows(inputURL: URL) {
        guard state != .running else {
            return
        }

        guard FileManager.default.isReadableFile(atPath: inputURL.path) else {
            state = .failed
            statusMessage = "输出文件不存在，不能重试空白行：\(inputURL.path)"
            return
        }

        selectedFileURL = inputURL.standardizedFileURL
        runGeneration(inputURL: inputURL.standardizedFileURL, overwriteExistingForRun: false, retryMode: true)
    }

    private func runGeneration(inputURL: URL, overwriteExistingForRun: Bool, retryMode: Bool) {
        guard hasAPIKey else {
            state = .failed
            statusMessage = missingAPIKeyMessage
            return
        }

        guard let workerScript = TmallWorkerPathResolver.resolve() else {
            state = .failed
            statusMessage = "找不到 tmall_title_worker.py。"
            return
        }

        state = .running
        statusMessage = retryMode ? "正在重试空白行..." : "正在生成标题..."
        outputPath = nil
        rowWarnings = []
        rowStates = []
        elapsedSeconds = 0
        processedCount = 0
        skippedCount = 0
        totalCount = 0

        do {
            try settingsStore.save(settings)
        } catch {
            state = .failed
            statusMessage = "保存配置失败：\(error.localizedDescription)"
            return
        }

        let selectedMaxWorkers = maxWorkers
        let selectedMaxRetries = settings.maxRetries
        let settingsURL = settingsStore.storageURL
        let runner = TmallTitleWorkerRunner(workerScript: workerScript)
        Task {
            do {
                let summary = try await runner.run(
                    inputURL: inputURL,
                    overwriteExisting: overwriteExistingForRun,
                    maxWorkers: selectedMaxWorkers,
                    maxRetries: selectedMaxRetries,
                    settingsURL: settingsURL,
                    onProgress: { event in
                        Task { @MainActor [weak self] in
                            self?.apply(progressEvent: event)
                        }
                    }
                )
                processedCount = summary.processed
                skippedCount = summary.skipped
                totalCount = summary.total
                elapsedSeconds = summary.elapsedSeconds
                outputPath = summary.outputPath
                rowWarnings = summary.errors
                state = retryMode
                    ? ((summary.processed > 0 || summary.skipped > 0) ? .succeeded : .failed)
                    : (summary.processed > 0 ? .succeeded : .failed)
                if retryMode {
                    statusMessage = retryStatusMessage(summary)
                } else {
                    statusMessage = summary.processed > 0
                        ? "生成完成，已写入新文件。"
                        : "没有写入新标题，请查看跳过和错误信息。"
                }
                saveHistory(for: inputURL, summary: summary)
            } catch {
                state = .failed
                statusMessage = error.localizedDescription
            }
        }
    }

    private func apply(progressEvent event: WorkerProgressEvent) {
        let message = event.message ?? "第 \(event.rowNumber) 行\(event.status.rawValue)"
        let display = RowProgressDisplay(
            rowNumber: event.rowNumber,
            status: event.status,
            titleLength: event.titleLength,
            elapsedSeconds: event.elapsedSeconds,
            message: message,
            errorSummary: event.errorSummary
        )

        if let index = rowStates.firstIndex(where: { $0.rowNumber == event.rowNumber }) {
            rowStates[index] = display
        } else {
            rowStates.append(display)
        }
        rowStates.sort { $0.rowNumber < $1.rowNumber }

        let processed = rowStates.filter { $0.status == .processed }.count
        let skipped = rowStates.filter { $0.status == .skipped }.count
        let failed = rowStates.filter { $0.status == .failed }.count
        if totalCount == 0 {
            totalCount = rowStates.count
        }
        processedCount = processed
        skippedCount = skipped
        statusMessage = failed > 0
            ? "正在生成标题，已有 \(processed) 行完成，\(failed) 行失败。"
            : "正在生成标题，已有 \(processed) 行完成。"
    }

    private func saveHistory(for inputURL: URL, summary: WorkerRunSummary) {
        let record = GenerationHistoryRecord(
            inputPath: inputURL.path,
            outputPath: summary.outputPath,
            fileName: inputURL.lastPathComponent,
            elapsedSeconds: summary.elapsedSeconds,
            total: summary.total,
            processed: summary.processed,
            skipped: summary.skipped,
            failed: summary.failed,
            errorSummary: summary.errors
        )

        do {
            try historyStore.prepend(record)
            historyRecords = (try? historyStore.load()) ?? historyRecords
        } catch {
            rowWarnings.append("历史记录保存失败：\(error.localizedDescription)")
        }
    }

    private func retryStatusMessage(_ summary: WorkerRunSummary) -> String {
        if summary.processed > 0 {
            return "空白行重试完成，已写入 \(summary.processed) 行。"
        }
        if summary.skipped > 0 && summary.failed == 0 {
            return "没有空白行需要重试，已有标题已跳过。"
        }
        return "空白行重试未写入新标题，请查看错误信息。"
    }
}
