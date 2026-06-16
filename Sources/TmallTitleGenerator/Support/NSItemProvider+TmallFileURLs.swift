import Foundation
import UniformTypeIdentifiers

extension NSItemProvider {
    @MainActor
    static func tmallLoadFileURLs(from providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []

        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            if let url = await provider.tmallLoadFileURL() {
                urls.append(url)
            }
        }

        return urls
    }

    @MainActor
    private func tmallLoadFileURL() async -> URL? {
        await withCheckedContinuation { continuation in
            let resumeBox = TmallContinuationBox(continuation: continuation)
            loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data {
                    resumeBox.resume(returning: URL(dataRepresentation: data, relativeTo: nil))
                    return
                }

                if let url = item as? URL {
                    resumeBox.resume(returning: url)
                    return
                }

                if let url = item as? NSURL {
                    resumeBox.resume(returning: url as URL)
                    return
                }

                resumeBox.resume(returning: nil)
            }
        }
    }
}

private final class TmallContinuationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var didResume = false
    private let continuation: CheckedContinuation<URL?, Never>

    init(continuation: CheckedContinuation<URL?, Never>) {
        self.continuation = continuation
    }

    func resume(returning url: URL?) {
        lock.lock()
        defer { lock.unlock() }
        guard !didResume else {
            return
        }
        didResume = true
        continuation.resume(returning: url)
    }
}
