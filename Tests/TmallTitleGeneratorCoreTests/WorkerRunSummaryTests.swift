import XCTest
@testable import TmallTitleGeneratorCore

final class WorkerRunSummaryTests: XCTestCase {
    func testDecodesWorkerSummary() throws {
        let data = """
        {
          "ok": true,
          "output_path": "/tmp/标题测试_已生成标题_20260506-090807.xlsx",
          "total": 14,
          "processed": 12,
          "skipped": 2,
          "errors": ["第 5 行图片缺失，已用文本继续生成。"],
          "elapsed_seconds": 32.5
        }
        """.data(using: .utf8)!

        let summary = try JSONDecoder().decode(WorkerRunSummary.self, from: data)

        XCTAssertTrue(summary.ok)
        XCTAssertEqual(summary.outputPath, "/tmp/标题测试_已生成标题_20260506-090807.xlsx")
        XCTAssertEqual(summary.total, 14)
        XCTAssertEqual(summary.processed, 12)
        XCTAssertEqual(summary.skipped, 2)
        XCTAssertEqual(summary.errors, ["第 5 行图片缺失，已用文本继续生成。"])
        XCTAssertEqual(summary.elapsedSeconds, 32.5)
    }

    func testDecodesWorkerFailure() throws {
        let data = #"{"ok":false,"error":"缺少环境变量 GRSAI_API_KEY。"}"#.data(using: .utf8)!

        let failure = try JSONDecoder().decode(WorkerFailurePayload.self, from: data)

        XCTAssertFalse(failure.ok)
        XCTAssertEqual(failure.error, "缺少环境变量 GRSAI_API_KEY。")
    }

    func testDecodesWorkerProgressEvent() throws {
        let data = """
        {
          "event": "row_finished",
          "row_number": 7,
          "status": "processed",
          "title_length": 30,
          "elapsed_seconds": 18.42,
          "message": "第 7 行已写入"
        }
        """.data(using: .utf8)!

        let event = try JSONDecoder().decode(WorkerProgressEvent.self, from: data)

        XCTAssertEqual(event.event, .rowFinished)
        XCTAssertEqual(event.rowNumber, 7)
        XCTAssertEqual(event.status, .processed)
        XCTAssertEqual(event.titleLength, 30)
        XCTAssertEqual(event.elapsedSeconds, 18.42)
        XCTAssertEqual(event.message, "第 7 行已写入")
    }
}
