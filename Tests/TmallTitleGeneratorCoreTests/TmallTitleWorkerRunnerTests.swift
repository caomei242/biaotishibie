import XCTest
@testable import TmallTitleGeneratorCore

final class TmallTitleWorkerRunnerTests: XCTestCase {
    func testStreamsProgressEventsAndReturnsFinalSummary() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let script = directory.appendingPathComponent("worker.py")
        try """
        import json
        import sys

        if "--max-retries" not in sys.argv or sys.argv[sys.argv.index("--max-retries") + 1] != "2":
            print(json.dumps({"ok": False, "error": "missing max retries"}), file=sys.stderr)
            sys.exit(2)

        print(json.dumps({
            "event": "row_started",
            "row_number": 2,
            "status": "running",
            "message": "第 2 行开始生成"
        }, ensure_ascii=False), flush=True)
        print(json.dumps({
            "event": "row_finished",
            "row_number": 2,
            "status": "processed",
            "title_length": 30,
            "elapsed_seconds": 1.25,
            "message": "第 2 行已写入"
        }, ensure_ascii=False), flush=True)
        print(json.dumps({
            "ok": True,
            "output_path": "/tmp/out.xlsx",
            "total": 1,
            "processed": 1,
            "skipped": 0,
            "errors": [],
            "elapsed_seconds": 1.5
        }, ensure_ascii=False), flush=True)
        """.write(to: script, atomically: true, encoding: .utf8)

        let input = directory.appendingPathComponent("input.xlsx")
        try Data().write(to: input)
        let settings = directory.appendingPathComponent("settings.json")
        try #"{"extra_rules":"","forbidden_words":["针织"]}"#.write(to: settings, atomically: true, encoding: .utf8)

        let runner = TmallTitleWorkerRunner(workerScript: script)
        let recorder = ProgressEventRecorder()

        let summary = try await runner.run(
            inputURL: input,
            overwriteExisting: false,
            maxWorkers: 5,
            maxRetries: 2,
            settingsURL: settings,
            onProgress: { recorder.append($0) }
        )

        let events = recorder.events
        XCTAssertEqual(events.map(\.event), [.rowStarted, .rowFinished])
        XCTAssertEqual(events.last?.status, .processed)
        XCTAssertEqual(summary.outputPath, "/tmp/out.xlsx")
        XCTAssertEqual(summary.elapsedSeconds, 1.5)
    }
}

private final class ProgressEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [WorkerProgressEvent] = []

    var events: [WorkerProgressEvent] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ event: WorkerProgressEvent) {
        lock.lock()
        storage.append(event)
        lock.unlock()
    }
}
