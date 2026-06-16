import XCTest
@testable import TmallTitleGeneratorCore

final class TmallWorkerPathResolverTests: XCTestCase {
    func testEnvironmentOverrideWinsWhenReadable() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let worker = directory.appendingPathComponent("tmall_title_worker.py")
        try "#!/usr/bin/env python3\n".write(to: worker, atomically: true, encoding: .utf8)

        let resolved = TmallWorkerPathResolver.resolve(
            environment: [TmallWorkerPathResolver.environmentOverrideName: worker.path],
            currentDirectory: directory
        )

        XCTAssertEqual(resolved?.path, worker.path)
    }

    func testDevelopmentPathIsUsedWhenPresent() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let workerDirectory = directory.appendingPathComponent("worker", isDirectory: true)
        try FileManager.default.createDirectory(at: workerDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let worker = workerDirectory.appendingPathComponent("tmall_title_worker.py")
        try "#!/usr/bin/env python3\n".write(to: worker, atomically: true, encoding: .utf8)

        let resolved = TmallWorkerPathResolver.resolve(environment: [:], currentDirectory: directory)

        XCTAssertEqual(resolved?.path, worker.path)
    }
}
