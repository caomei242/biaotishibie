import SwiftUI
import TmallTitleGeneratorCore
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var viewModel = TitleGenerationViewModel()
    @State private var isFileImporterPresented = false

    private let tmallRed = Color(red: 0.86, green: 0.08, blue: 0.10)
    private let ink = Color(red: 0.11, green: 0.12, blue: 0.14)
    private let mutedInk = Color(red: 0.38, green: 0.40, blue: 0.44)
    private let paper = Color(red: 0.98, green: 0.97, blue: 0.94)
    private let mint = Color(red: 0.0, green: 0.48, blue: 0.42)
    private static let xlsxType = UTType(filenameExtension: "xlsx") ?? .data

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                dropZone
                controls
                statusPanel
                rowProgressPanel
                historyPanel
            }
            .padding(24)
        }
        .frame(minWidth: 760, minHeight: 700)
        .background(
            LinearGradient(
                colors: [Color.white, paper],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .preferredColorScheme(.light)
        .sheet(isPresented: $viewModel.isSettingsPresented) {
            SettingsView(
                settings: $viewModel.settings,
                onRestore: viewModel.resetSettings,
                onSave: viewModel.saveSettings
            )
        }
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: [Self.xlsxType],
            allowsMultipleSelection: false,
            onCompletion: handleFileImport(result:)
        )
    }

    private var header: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tmallRed)
                    .frame(width: 48, height: 48)

                Image(systemName: "tag.fill")
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("天猫标题生成")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(ink)

                Text("Grsai · gemini-3-pro · 写回宝贝新标题列")
                    .font(.callout)
                    .foregroundStyle(mutedInk)
            }

            Spacer(minLength: 0)

            Button(action: { viewModel.isSettingsPresented = true }) {
                Image(systemName: "gearshape")
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.bordered)
            .help("配置额外规则和禁用词")
        }
    }

    private var dropZone: some View {
        VStack(spacing: 12) {
            Image(systemName: viewModel.isDropTargeted ? "square.and.arrow.down.fill" : "tablecells.fill")
                .font(.system(size: 42, weight: .semibold))
                .foregroundStyle(viewModel.isDropTargeted ? mint : tmallRed)
                .frame(height: 50)

            Text(viewModel.selectedFileName)
                .font(.title3.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .foregroundStyle(ink)

            Text("拖入同格式 .xlsx")
                .font(.callout)
                .foregroundStyle(mutedInk)
        }
        .frame(maxWidth: .infinity, minHeight: 190)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(0.86))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    viewModel.isDropTargeted ? mint : tmallRed.opacity(0.55),
                    style: StrokeStyle(lineWidth: 2, dash: [9, 7])
                )
        )
        .onDrop(of: [UTType.fileURL], isTargeted: $viewModel.isDropTargeted, perform: handleDrop(providers:))
    }

    private var controls: some View {
        HStack(spacing: 16) {
            Toggle("覆盖已有标题", isOn: $viewModel.overwriteExisting)
                .toggleStyle(.switch)
                .foregroundStyle(ink)

            HStack(spacing: 8) {
                Text("并发")
                    .font(.callout)
                    .foregroundStyle(mutedInk)

                Picker("并发", selection: $viewModel.maxWorkers) {
                    Text("1").tag(1)
                    Text("3").tag(3)
                    Text("5").tag(5)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 132)
            }

            Spacer()

            Button(action: { viewModel.isSettingsPresented = true }) {
                Label("配置", systemImage: "slider.horizontal.3")
            }
            .buttonStyle(.bordered)

            Button(action: { isFileImporterPresented = true }) {
                Label("选择文件", systemImage: "doc.badge.plus")
            }
            .buttonStyle(.bordered)

            Button(action: viewModel.generate) {
                Label("生成标题", systemImage: "wand.and.stars")
                    .frame(minWidth: 108)
            }
            .buttonStyle(.borderedProminent)
            .tint(tmallRed)
            .disabled(!viewModel.canGenerate)
        }
    }

    private var statusPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                statusIcon

                VStack(alignment: .leading, spacing: 3) {
                    Text(statusTitle)
                        .font(.headline)
                        .foregroundStyle(ink)

                    Text(viewModel.statusMessage)
                        .font(.callout)
                        .foregroundStyle(mutedInk)
                        .textSelection(.enabled)
                }

                Spacer(minLength: 0)

                if viewModel.state == .running {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if viewModel.state == .running || viewModel.totalCount > 0 || !viewModel.rowStates.isEmpty {
                if let progress = viewModel.progressFraction {
                    ProgressView(value: progress)
                        .tint(mint)
                } else {
                    ProgressView()
                        .tint(mint)
                }
            }

            if viewModel.totalCount > 0 || !viewModel.rowStates.isEmpty {
                HStack(spacing: 10) {
                    MetricPill(label: "总行数", value: "\(viewModel.totalCount)", tint: ink)
                    MetricPill(label: "已写入", value: "\(viewModel.processedCount)", tint: mint)
                    MetricPill(label: "已跳过", value: "\(viewModel.skippedCount)", tint: .orange)
                    MetricPill(label: "失败", value: "\(viewModel.failedCount)", tint: tmallRed)
                    MetricPill(label: "耗时", value: formattedSeconds(viewModel.elapsedSeconds), tint: .blue)
                }
            }

            if let outputPath = viewModel.outputPath {
                VStack(alignment: .leading, spacing: 8) {
                    Text(outputPath)
                        .font(.callout.monospaced())
                        .foregroundStyle(mutedInk)
                        .textSelection(.enabled)
                        .lineLimit(3)

                    Button(action: viewModel.revealOutput) {
                        Label("显示输出文件", systemImage: "finder")
                    }
                    .buttonStyle(.bordered)

                    Button(action: viewModel.retryBlankRowsFromCurrentOutput) {
                        Label("重试空白行", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .disabled(!viewModel.canRetryCurrentOutput)
                }
            }

            if !viewModel.rowWarnings.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(viewModel.rowWarnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
        .panelStyle()
    }

    private var rowProgressPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("行级进度", systemImage: "list.bullet.rectangle")
                    .font(.headline)
                    .foregroundStyle(ink)

                Spacer()

                Text("\(viewModel.finishedRowCount)/\(max(viewModel.totalCount, viewModel.rowStates.count))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(mutedInk)
            }

            if viewModel.rowStates.isEmpty {
                Text("开始生成后会显示每一行的状态。")
                    .font(.callout)
                    .foregroundStyle(mutedInk)
            } else {
                VStack(spacing: 8) {
                    ForEach(viewModel.rowStates) { row in
                        RowProgressRow(row: row)
                    }
                }
            }
        }
        .panelStyle()
    }

    private var historyPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("最近 50 次历史", systemImage: "clock.arrow.circlepath")
                .font(.headline)
                .foregroundStyle(ink)

            if viewModel.historyRecords.isEmpty {
                Text("暂无生成记录。")
                    .font(.callout)
                    .foregroundStyle(mutedInk)
            } else {
                VStack(spacing: 8) {
                    ForEach(viewModel.historyRecords.prefix(50)) { record in
                        HistoryRecordRow(
                            record: record,
                            isRetryDisabled: !viewModel.canRetryHistoryRecord,
                            onRetry: viewModel.retryBlankRows
                        )
                    }
                }
            }
        }
        .panelStyle()
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch viewModel.state {
        case .idle, .ready:
            Image(systemName: "doc.badge.plus")
                .foregroundStyle(tmallRed)
        case .running:
            Image(systemName: "sparkles")
                .foregroundStyle(mint)
        case .succeeded:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(mint)
        case .failed:
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(tmallRed)
        }
    }

    private var statusTitle: String {
        switch viewModel.state {
        case .idle:
            "待处理"
        case .ready:
            "已就绪"
        case .running:
            "处理中"
        case .succeeded:
            "已完成"
        case .failed:
            "需要处理"
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else {
            return false
        }

        Task { @MainActor in
            let urls = await NSItemProvider.tmallLoadFileURLs(from: providers)
            viewModel.handleDroppedFiles(urls)
        }

        return true
    }

    private func handleFileImport(result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            viewModel.handleDroppedFiles(urls)
        case .failure(let error):
            viewModel.handleFileSelectionFailure(error)
        }
    }

    private func formattedSeconds(_ seconds: Double) -> String {
        if seconds <= 0 {
            return "0.0s"
        }
        return String(format: "%.1fs", seconds)
    }
}

private struct RowProgressRow: View {
    let row: RowProgressDisplay

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: iconName)
                .foregroundStyle(tint)
                .frame(width: 18)

            Text("第 \(row.rowNumber) 行")
                .font(.callout.weight(.medium))
                .frame(width: 70, alignment: .leading)

            Text(row.message)
                .font(.callout)
                .foregroundStyle(Color(red: 0.38, green: 0.40, blue: 0.44))
                .lineLimit(1)

            Spacer(minLength: 0)

            if let titleLength = row.titleLength {
                Text("\(titleLength)字")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color(red: 0.38, green: 0.40, blue: 0.44))
            }

            Text(String(format: "%.1fs", row.elapsedSeconds))
                .font(.caption.monospacedDigit())
                .foregroundStyle(Color(red: 0.38, green: 0.40, blue: 0.44))
                .frame(width: 52, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .help(row.errorSummary ?? row.message)
    }

    private var iconName: String {
        switch row.status {
        case .running:
            "hourglass"
        case .processed:
            "checkmark.circle.fill"
        case .skipped:
            "forward.circle.fill"
        case .failed:
            "xmark.octagon.fill"
        }
    }

    private var tint: Color {
        switch row.status {
        case .running:
            .blue
        case .processed:
            Color(red: 0.0, green: 0.48, blue: 0.42)
        case .skipped:
            .orange
        case .failed:
            Color(red: 0.86, green: 0.08, blue: 0.10)
        }
    }
}

private struct HistoryRecordRow: View {
    let record: GenerationHistoryRecord
    let isRetryDisabled: Bool
    let onRetry: (GenerationHistoryRecord) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(record.fileName)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)

                Spacer()

                Text(Self.dateFormatter.string(from: record.createdAt))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color(red: 0.38, green: 0.40, blue: 0.44))
            }

            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Text("写入 \(record.processed)")
                    Text("跳过 \(record.skipped)")
                    Text("失败 \(record.failed)")
                    Text(String(format: "%.1fs", record.elapsedSeconds))
                }
                .font(.caption)
                .foregroundStyle(Color(red: 0.38, green: 0.40, blue: 0.44))

                Spacer(minLength: 0)

                Button(action: { onRetry(record) }) {
                    Label("重试空白行", systemImage: "arrow.clockwise")
                }
                .font(.caption)
                .buttonStyle(.borderless)
                .disabled(isRetryDisabled)
            }

            Text(record.outputPath)
                .font(.caption.monospaced())
                .foregroundStyle(Color(red: 0.38, green: 0.40, blue: 0.44))
                .textSelection(.enabled)
                .lineLimit(2)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()
}

private struct SettingsView: View {
    @Binding var settings: GenerationSettings
    let onRestore: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("生成配置", systemImage: "slider.horizontal.3")
                    .font(.title3.weight(.semibold))

                Spacer()

                Button("恢复默认", action: onRestore)
                    .buttonStyle(.bordered)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("每行最多修正次数")
                    .font(.headline)

                Picker("每行最多修正次数", selection: $settings.maxRetries) {
                    ForEach(GenerationSettings.allowedMaxRetryValues, id: \.self) { count in
                        Text("\(count)").tag(count)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)

                Text("只控制标题长度或禁用词不合格后的文本修正次数，不会重复上传图片。")
                    .font(.caption)
                    .foregroundStyle(Color(red: 0.38, green: 0.40, blue: 0.44))
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("额外规则")
                    .font(.headline)

                TextEditor(text: $settings.extraRules)
                    .font(.body)
                    .frame(minHeight: 112)
                    .scrollContentBackground(.hidden)
                    .background(Color.black.opacity(0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("禁用词")
                    .font(.headline)

                TextEditor(text: forbiddenWordsText)
                    .font(.body)
                    .frame(minHeight: 126)
                    .scrollContentBackground(.hidden)
                    .background(Color.black.opacity(0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                Text("可用换行、顿号或逗号分隔。命中后会自动修正重试，仍不合格则该行失败。")
                    .font(.caption)
                    .foregroundStyle(Color(red: 0.38, green: 0.40, blue: 0.44))
            }

            HStack {
                Spacer()

                Button(action: onSave) {
                    Label("保存配置", systemImage: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 560, height: 540)
    }

    private var forbiddenWordsText: Binding<String> {
        Binding(
            get: {
                settings.forbiddenWords.joined(separator: "\n")
            },
            set: { newValue in
                let separators = CharacterSet(charactersIn: "\n,，、;；")
                settings.forbiddenWords = newValue
                    .components(separatedBy: separators)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            }
        )
    }
}

private struct MetricPill: View {
    let label: String
    let value: String
    let tint: Color

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.caption)
                .foregroundStyle(Color(red: 0.38, green: 0.40, blue: 0.44))

            Text(value)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

private extension View {
    func panelStyle() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(0.78))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.black.opacity(0.08), lineWidth: 1)
            )
    }
}
