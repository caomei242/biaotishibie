import XCTest
@testable import TmallTitleGeneratorCore

final class GenerationStoresTests: XCTestCase {
    func testSettingsStoreSavesAndLoadsRulesAndForbiddenWords() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = GenerationSettingsStore(
            storageURL: directory.appendingPathComponent("settings.json")
        )
        let settings = GenerationSettings(
            extraRules: "不要使用材质词。",
            forbiddenWords: ["针织", "羊毛"],
            maxRetries: 2
        )

        try store.save(settings)
        let loaded = try store.load()

        XCTAssertEqual(loaded, settings)
        XCTAssertEqual(loaded.maxRetries, 2)
    }

    func testSettingsStoreDefaultsMissingRetryCountToOne() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let storageURL = directory.appendingPathComponent("settings.json")
        try #"{"extra_rules":"保持短袖语义","forbidden_words":["针织"]}"#
            .write(to: storageURL, atomically: true, encoding: .utf8)

        let store = GenerationSettingsStore(storageURL: storageURL)
        let loaded = try store.load()

        XCTAssertEqual(loaded.extraRules, "保持短袖语义")
        XCTAssertEqual(loaded.forbiddenWords, ["针织"])
        XCTAssertEqual(loaded.maxRetries, 1)
    }

    func testHistoryStoreKeepsMostRecentFiftyRecords() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = GenerationHistoryStore(
            storageURL: directory.appendingPathComponent("history.json")
        )
        let records = (0..<55).map { index in
            GenerationHistoryRecord(
                id: UUID(),
                inputPath: "/tmp/input-\(index).xlsx",
                outputPath: "/tmp/output-\(index).xlsx",
                fileName: "input-\(index).xlsx",
                createdAt: Date(timeIntervalSince1970: TimeInterval(index)),
                elapsedSeconds: Double(index),
                total: index,
                processed: index,
                skipped: 0,
                failed: 0,
                errorSummary: []
            )
        }

        try store.save(records)
        let loaded = try store.load()

        XCTAssertEqual(loaded.count, 50)
        XCTAssertEqual(loaded.first?.fileName, "input-54.xlsx")
        XCTAssertEqual(loaded.last?.fileName, "input-5.xlsx")
    }
}
