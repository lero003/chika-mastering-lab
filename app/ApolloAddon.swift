import CryptoKit
import Darwin
import Foundation
import Observation

struct ApolloAddonSpec: Sendable {
    let downloadURL: URL
    let byteCount: Int64
    let sha256: String

    static let apolloOrig = ApolloAddonSpec(
        downloadURL: URL(string: "https://huggingface.co/audio-cpp/audio.cpp-gguf/resolve/6cfb9fb92f11caa4c99665eff95f9ed44daad818/Apollo-GGUF/apollo-orig.gguf")!,
        byteCount: 66_398_592,
        sha256: "41ee9eb6c5c265f126c1baaa3aca94d506dd604f4750f6da46d3cec00310df00"
    )
}

private struct ApolloAddonError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// A download task with a session delegate, so byte progress is delivered reliably.
/// The completed temp file is moved into the add-on directory before URLSession
/// removes it. Cancellation cancels the task and resumes the awaiting caller.
private final class ApolloDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let request: URLRequest
    private let directory: URL
    private let expectedBytes: Int64
    private let onProgress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<URL, Error>?
    private var staging: URL?
    private var moveError: Error?
    private var cancelled = false
    private var lastBucket = -1

    init(request: URLRequest, directory: URL, expectedBytes: Int64,
         onProgress: @escaping @Sendable (Double) -> Void) {
        self.request = request
        self.directory = directory
        self.expectedBytes = expectedBytes
        self.onProgress = onProgress
    }

    func download() async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                lock.lock()
                if cancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                let configuration = URLSessionConfiguration.ephemeral
                configuration.timeoutIntervalForRequest = 180
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                let task = session.downloadTask(with: request)
                self.session = session
                self.task = task
                let isCancelled = cancelled
                lock.unlock()
                if isCancelled { task.cancel() } else { task.resume() }
            }
        } onCancel: {
            self.cancel()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = task
        lock.unlock()
        task?.cancel()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedBytes
        guard total > 0 else { return }
        let fraction = min(1, max(0, Double(totalBytesWritten) / Double(total)))
        let bucket = Int(fraction * 200)
        lock.lock()
        let changed = bucket > lastBucket
        if changed { lastBucket = bucket }
        lock.unlock()
        if changed { onProgress(fraction) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            lock.lock()
            moveError = ApolloAddonError(message: "ダウンロード先から HTTP \(http.statusCode) が返りました。")
            lock.unlock()
            return
        }
        do {
            let target = directory.appending(path: ".apollo-orig-\(UUID().uuidString).part")
            try FileManager.default.moveItem(at: location, to: target)
            lock.lock()
            staging = target
            lock.unlock()
        } catch {
            lock.lock()
            moveError = error
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = continuation
        self.continuation = nil
        let staging = staging
        self.staging = nil
        let moveError = moveError
        self.moveError = nil
        let session = self.session
        self.session = nil
        self.task = nil
        lock.unlock()
        session?.finishTasksAndInvalidate()

        if let error {
            if let staging { try? FileManager.default.removeItem(at: staging) }
            continuation?.resume(throwing: error)
        } else if let moveError {
            if let staging { try? FileManager.default.removeItem(at: staging) }
            continuation?.resume(throwing: moveError)
        } else if let staging {
            continuation?.resume(returning: staging)
        } else {
            continuation?.resume(throwing: ApolloAddonError(message: "ダウンロードした一時ファイルを受け取れませんでした。"))
        }
    }
}

@MainActor @Observable final class ApolloAddon {
    enum Phase: Equatable {
        case missing
        case downloading(progress: Double)
        case installed(bytes: Int64)
        case failed(String)
    }

    private(set) var phase: Phase
    @ObservationIgnored let root: URL
    @ObservationIgnored let spec: ApolloAddonSpec
    @ObservationIgnored private var installTask: Task<Void, Never>?
    @ObservationIgnored private var reportedProgress = 0.0

    var folderURL: URL {
        root.appending(path: "Addons/Apollo", directoryHint: .isDirectory)
    }
    var modelURL: URL { folderURL.appending(path: "apollo-orig.gguf") }
    var isInstalled: Bool {
        if case .installed = phase { return true }
        return false
    }
    var isDownloading: Bool {
        if case .downloading = phase { return true }
        return false
    }
    var downloadProgress: Double {
        if case .downloading(let progress) = phase { return progress }
        return 0
    }
    var installedBytes: Int64 {
        if case .installed(let bytes) = phase { return bytes }
        return 0
    }
    var errorMessage: String? {
        if case .failed(let message) = phase { return message }
        return nil
    }

    init(root: URL = Storage.library, spec: ApolloAddonSpec = .apolloOrig) {
        self.root = root
        self.spec = spec
        phase = Self.detect(root: root, spec: spec)
        Self.removeStagingFiles(in: Self.folder(root: root))
    }

    private static func folder(root: URL) -> URL {
        root.appending(path: "Addons/Apollo", directoryHint: .isDirectory)
    }

    private static func detect(root: URL, spec: ApolloAddonSpec) -> Phase {
        let file = folder(root: root).appending(path: "apollo-orig.gguf")
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              let size = attributes[.size] as? NSNumber,
              size.int64Value == spec.byteCount else { return .missing }
        return .installed(bytes: size.int64Value)
    }

    /// Remove any staging files left by an interrupted previous launch. The final
    /// model is only ever created by a successful rename after validation.
    private static func removeStagingFiles(in directory: URL) {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: []
        ) else { return }
        for item in items where item.lastPathComponent.hasPrefix(".apollo-orig-") {
            try? FileManager.default.removeItem(at: item)
        }
    }

    func beginInstall() {
        guard installTask == nil, !isInstalled, !isDownloading else { return }
        reportedProgress = 0
        installTask = Task { [weak self] in
            guard let self else { return }
            await self.install()
            self.installTask = nil
        }
    }

    /// Downloads to a temporary file, checks the exact size and SHA-256, then
    /// atomically renames the validated file into place.
    func install() async {
        guard !isInstalled, !isDownloading else { return }
        let fm = FileManager.default
        let folder = folderURL
        let destination = modelURL
        phase = .downloading(progress: 0)
        reportedProgress = 0

        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            Self.removeStagingFiles(in: folder)
            var request = URLRequest(url: spec.downloadURL, cachePolicy: .reloadIgnoringLocalCacheData)
            request.timeoutInterval = 180
            let downloader = ApolloDownloader(request: request, directory: folder, expectedBytes: spec.byteCount) { [weak self] value in
                Task { @MainActor [weak self] in
                    self?.receiveProgress(value)
                }
            }
            let staging = try await downloader.download()
            try Task.checkCancellation()
            defer { try? fm.removeItem(at: staging) }
            try Task.checkCancellation()

            let attributes = try fm.attributesOfItem(atPath: staging.path)
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
            guard size == spec.byteCount else {
                throw ApolloAddonError(message: "ファイルサイズが一致しません（\(size) / \(spec.byteCount) バイト）。ダウンロードしたファイルを削除しました。")
            }
            let digest = try await Self.sha256(of: staging)
            guard digest.lowercased() == spec.sha256.lowercased() else {
                throw ApolloAddonError(message: "SHA-256 が一致しません。ダウンロードしたファイルを削除しました。")
            }
            try Task.checkCancellation()
            guard Darwin.rename(staging.path, destination.path) == 0 else {
                let code = errno
                throw ApolloAddonError(message: "モデルを保存できません: \(String(cString: strerror(code)))")
            }
            phase = .installed(bytes: size)
        } catch is CancellationError {
            phase = .missing
        } catch let error as URLError where error.code == .cancelled {
            phase = .missing
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func receiveProgress(_ value: Double) {
        guard case .downloading = phase else { return }
        let clamped = min(1, max(0, value))
        guard clamped > reportedProgress else { return }
        reportedProgress = clamped
        phase = .downloading(progress: clamped)
    }

    func cancelDownload() {
        installTask?.cancel()
    }

    /// Removes Addons/Apollo entirely (download, staging file, and installed model).
    func delete() {
        guard !isDownloading, !AppDataSafety.containsExportedWorks(in:folderURL) else { return }
        do {
            if FileManager.default.fileExists(atPath: folderURL.path) {
                try FileManager.default.removeItem(at: folderURL)
            }
            let addons = folderURL.deletingLastPathComponent()
            if let items = try? FileManager.default.contentsOfDirectory(atPath: addons.path), items.isEmpty {
                try? FileManager.default.removeItem(at: addons)
            }
            phase = .missing
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private nonisolated static func sha256(of url: URL) async throws -> String {
        let worker = Task.detached(priority: .utility) { () throws -> String in
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = SHA256()
            while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty {
                if Task.isCancelled { throw CancellationError() }
                hasher.update(data: data)
            }
            if Task.isCancelled { throw CancellationError() }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}
