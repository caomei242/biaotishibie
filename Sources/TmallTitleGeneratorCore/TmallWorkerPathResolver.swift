import Foundation

public enum TmallWorkerPathResolver {
    public static let environmentOverrideName = "TMALL_TITLE_WORKER_PATH"

    public static func resolve(
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        currentDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    ) -> URL? {
        if let override = environment[environmentOverrideName], !override.isEmpty {
            let overrideURL = URL(fileURLWithPath: override)
            if FileManager.default.isReadableFile(atPath: overrideURL.path) {
                return overrideURL
            }
        }

        if let bundled = bundle.url(forResource: "tmall_title_worker", withExtension: "py"),
           FileManager.default.isReadableFile(atPath: bundled.path) {
            return bundled
        }

        let developmentPath = currentDirectory
            .appendingPathComponent("worker", isDirectory: true)
            .appendingPathComponent("tmall_title_worker.py")
        if FileManager.default.isReadableFile(atPath: developmentPath.path) {
            return developmentPath
        }

        return nil
    }
}
