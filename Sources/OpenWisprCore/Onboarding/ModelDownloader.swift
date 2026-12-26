import CryptoKit
import Foundation

public struct ModelDownloadProgress: Equatable, Sendable {
    public let modelID: String
    public let filePath: String
    public let bytesDownloaded: Int64
    public let totalBytes: Int64
    public let fileIndex: Int
    public let fileCount: Int

    public init(
        modelID: String,
        filePath: String,
        bytesDownloaded: Int64,
        totalBytes: Int64,
        fileIndex: Int,
        fileCount: Int
    ) {
        self.modelID = modelID
        self.filePath = filePath
        self.bytesDownloaded = bytesDownloaded
        self.totalBytes = totalBytes
        self.fileIndex = fileIndex
        self.fileCount = fileCount
    }

    public var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(bytesDownloaded) / Double(totalBytes)))
    }
}

public enum ModelDownloadError: Error, Equatable, LocalizedError, Sendable {
    case checksumMismatch(file: String, expected: String, actual: String)
    case downloadFailed(file: String, reason: String)
    case unknownModel(String)

    public var errorDescription: String? {
        switch self {
        case let .checksumMismatch(file, expected, actual):
            return "SHA-256 verification failed for \(file) (expected \(expected.prefix(12))…, got \(actual.prefix(12))…). The partial download was removed."
        case let .downloadFailed(file, reason):
            return "Download failed for \(file): \(reason)"
        case let .unknownModel(id):
            return "No pinned model named \(id) exists in model-manifest.json."
        }
    }
}

/// Injectable byte transport so downloader logic (resume, checksum, cleanup) is testable offline.
public protocol ModelFileTransport: Sendable {
    /// Downloads `url` into `partialURL`, resuming after `resumeOffset` bytes already on disk,
    /// and reports cumulative bytes present in the partial file.
    func download(
        from url: URL,
        to partialURL: URL,
        resumeOffset: Int64,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws
}

/// Reports download progress as bytes arrive so large model files don't look stuck.
final class ModelDownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let onProgress: @Sendable (Int64) -> Void
    let resumeOffset: Int64
    private var lastReported: Int64 = 0

    init(resumeOffset: Int64, onProgress: @escaping @Sendable (Int64) -> Void) {
        self.resumeOffset = resumeOffset
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        // Throttle UI updates to ~4 per second.
        let reported = resumeOffset + totalBytesWritten
        guard reported - lastReported >= 512 * 1024 || totalBytesWritten == totalBytesExpectedToWrite else { return }
        lastReported = reported
        onProgress(reported)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The async `download(for:delegate:)` API moves the file; nothing to do here.
    }
}

/// Ephemeral `URLSession` transport with HTTP Range resume. Only used when the
/// user explicitly starts a model download; default mode makes zero requests.
public final class URLSessionModelTransport: ModelFileTransport, @unchecked Sendable {
    private let configuration: URLSessionConfiguration

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60 * 60 * 2
        self.configuration = configuration
    }

    public func download(
        from url: URL,
        to partialURL: URL,
        resumeOffset: Int64,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: partialURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var request = URLRequest(url: url)
        request.timeoutInterval = 60 * 30
        if resumeOffset > 0 {
            request.setValue("bytes=\(resumeOffset)-", forHTTPHeaderField: "Range")
        }

        let progressDelegate = ModelDownloadProgressDelegate(resumeOffset: resumeOffset, onProgress: onProgress)
        let session = URLSession(configuration: configuration, delegate: progressDelegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (temporaryURL, response) = try await session.download(for: request, delegate: progressDelegate)
        guard let http = response as? HTTPURLResponse else {
            throw ModelDownloadError.downloadFailed(file: partialURL.lastPathComponent, reason: "non-HTTP response")
        }
        switch http.statusCode {
        case 206 where resumeOffset > 0 && fileManager.fileExists(atPath: partialURL.path):
            // Append the resumed range to the existing partial file.
            let writer = try FileHandle(forWritingTo: partialURL)
            let reader = try FileHandle(forReadingFrom: temporaryURL)
            defer {
                try? writer.close()
                try? reader.close()
            }
            try writer.seekToEnd()
            var total = resumeOffset
            while let chunk = try reader.read(upToCount: 1 << 20), !chunk.isEmpty {
                try writer.write(contentsOf: chunk)
                total += Int64(chunk.count)
                onProgress(total)
            }
            try? fileManager.removeItem(at: temporaryURL)
        case 200:
            if fileManager.fileExists(atPath: partialURL.path) {
                try fileManager.removeItem(at: partialURL)
            }
            try fileManager.moveItem(at: temporaryURL, to: partialURL)
            let size = (try? fileManager.attributesOfItem(atPath: partialURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            onProgress(size)
        default:
            try? fileManager.removeItem(at: temporaryURL)
            throw ModelDownloadError.downloadFailed(
                file: partialURL.lastPathComponent,
                reason: "HTTP \(http.statusCode)"
            )
        }
    }
}

/// Resumable, SHA-256-verified model downloader.
///
/// Files download into `<dataRoot>/models/.tmp/<model>/…part` and move atomically into
/// `<dataRoot>/<model.destination>/…` only after checksum verification. Any failure or
/// cancellation purges the `.tmp` partials (REQ-002).
public final class ModelDownloader: @unchecked Sendable {
    public let manifest: ModelManifest
    public let dataRoot: URL
    public let diskGuard: DiskSpaceGuard
    public let transport: any ModelFileTransport
    private let fileManager: FileManager
    private let urlBuilder: @Sendable (ModelSpec, ModelFileSpec) -> URL
    private let logger = PrivacyLogger(category: .onboarding)

    public init(
        manifest: ModelManifest,
        dataRoot: URL = DatabaseManager.defaultDataDirectory(),
        diskGuard: DiskSpaceGuard = DiskSpaceGuard(),
        transport: any ModelFileTransport = URLSessionModelTransport(),
        fileManager: FileManager = .default,
        urlBuilder: (@Sendable (ModelSpec, ModelFileSpec) -> URL)? = nil
    ) {
        self.manifest = manifest
        self.dataRoot = dataRoot
        self.diskGuard = diskGuard
        self.transport = transport
        self.fileManager = fileManager
        self.urlBuilder = urlBuilder ?? { model, file in model.downloadURLBuilder(file) }
    }

    /// Production downloader using the bundled pinned manifest.
    public static func live() throws -> ModelDownloader {
        ModelDownloader(manifest: try ModelManifest.loadBundled())
    }

    public var modelsDirectory: URL {
        dataRoot.appendingPathComponent("models", isDirectory: true)
    }

    public var tempDirectory: URL {
        modelsDirectory.appendingPathComponent(".tmp", isDirectory: true)
    }

    public func destinationDirectory(for model: ModelSpec) -> URL {
        dataRoot.appendingPathComponent(model.destination, isDirectory: true)
    }

    public func destinationURL(for model: ModelSpec, file: ModelFileSpec) -> URL {
        destinationDirectory(for: model).appendingPathComponent(file.path)
    }

    public func partialURL(for model: ModelSpec, file: ModelFileSpec) -> URL {
        tempDirectory.appendingPathComponent(model.id, isDirectory: true).appendingPathComponent(file.path + ".part")
    }

    // MARK: - Install inspection

    /// Fast pre-check for UI: every file exists with the pinned size (no hashing).
    public func isModelInstalled(_ model: ModelSpec) -> Bool {
        model.files.allSatisfy { file in
            let url = destinationURL(for: model, file: file)
            guard fileManager.fileExists(atPath: url.path) else { return false }
            if let expected = file.size {
                let actual = (try? fileManager.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
                return actual == expected
            }
            return true
        }
    }

    public func installedModels(for tier: ModelBundleTier) -> [ModelSpec] {
        manifest.models(for: tier).filter(isModelInstalled)
    }

    // MARK: - Downloading

    /// Downloads every model required by `tier` after enforcing the disk-space guard.
    /// The disk-space check runs before any directory or temp file is created.
    @discardableResult
    public func download(
        tier: ModelBundleTier,
        progress: @escaping @Sendable (ModelDownloadProgress) -> Void = { _ in }
    ) async throws -> [ModelSpec] {
        try diskGuard.ensureSpace(tier: tier, destination: dataRoot)
        let models = manifest.models(for: tier)
        guard !models.isEmpty else {
            throw ModelDownloadError.unknownModel(tier.rawValue)
        }
        do {
            for model in models {
                try Task.checkCancellation()
                try await download(model: model, progress: progress)
            }
        } catch {
            purgeTempFiles()
            throw error
        }
        purgeTempFiles()
        return models
    }

    /// Downloads one model. Already-installed files with a matching SHA-256 are skipped.
    public func download(
        model: ModelSpec,
        progress: @escaping @Sendable (ModelDownloadProgress) -> Void = { _ in }
    ) async throws {
        let totalBytes = max(model.totalBytes, model.files.reduce(0) { $0 + ($1.size ?? 0) })
        var completedBytes: Int64 = 0
        let fileCount = model.files.count
        for (index, file) in model.files.enumerated() {
            try Task.checkCancellation()
            let finalURL = destinationURL(for: model, file: file)
            if isFileInstalled(finalURL, spec: file) {
                completedBytes += file.size ?? 0
                progress(ModelDownloadProgress(
                    modelID: model.id,
                    filePath: file.path,
                    bytesDownloaded: completedBytes,
                    totalBytes: totalBytes,
                    fileIndex: index,
                    fileCount: fileCount
                ))
                continue
            }
            do {
                try await downloadFile(model: model, file: file, completedBefore: completedBytes, totalBytes: totalBytes, fileIndex: index, fileCount: fileCount, progress: progress)
                completedBytes += file.size ?? 0
            } catch {
                purgeTempFiles(forModelID: model.id)
                throw error
            }
        }
        purgeTempFiles(forModelID: model.id)
    }

    private func downloadFile(
        model: ModelSpec,
        file: ModelFileSpec,
        completedBefore: Int64,
        totalBytes: Int64,
        fileIndex: Int,
        fileCount: Int,
        progress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws {
        let partial = partialURL(for: model, file: file)
        try fileManager.createDirectory(at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)

        var resumeOffset: Int64 = 0
        if fileManager.fileExists(atPath: partial.path) {
            resumeOffset = (try? fileManager.attributesOfItem(atPath: partial.path)[.size] as? NSNumber)?.int64Value ?? 0
            if let expected = file.size, resumeOffset > expected {
                try? fileManager.removeItem(at: partial)
                resumeOffset = 0
            }
            if let expected = file.size, resumeOffset == expected {
                // Complete partial from an interrupted run: verify before transport.
                let actual = try Self.sha256Hex(ofFileAt: partial)
                if actual == file.sha256 {
                    try installVerifiedFile(from: partial, to: destinationURL(for: model, file: file))
                    progress(ModelDownloadProgress(modelID: model.id, filePath: file.path, bytesDownloaded: completedBefore + expected, totalBytes: totalBytes, fileIndex: fileIndex, fileCount: fileCount))
                    return
                }
                try? fileManager.removeItem(at: partial)
                resumeOffset = 0
            }
        }

        logger.log(.modelDownload, detail: "\(model.id) \(fileIndex + 1)/\(fileCount)")
        let url = urlBuilder(model, file)
        try await transport.download(from: url, to: partial, resumeOffset: resumeOffset) { partialBytes in
            progress(ModelDownloadProgress(
                modelID: model.id,
                filePath: file.path,
                bytesDownloaded: completedBefore + partialBytes,
                totalBytes: totalBytes,
                fileIndex: fileIndex,
                fileCount: fileCount
            ))
        }

        let actual = try Self.sha256Hex(ofFileAt: partial)
        guard actual == file.sha256 else {
            try? fileManager.removeItem(at: partial)
            throw ModelDownloadError.checksumMismatch(file: file.path, expected: file.sha256, actual: actual)
        }
        try installVerifiedFile(from: partial, to: destinationURL(for: model, file: file))
        progress(ModelDownloadProgress(
            modelID: model.id,
            filePath: file.path,
            bytesDownloaded: completedBefore + (file.size ?? 0),
            totalBytes: totalBytes,
            fileIndex: fileIndex,
            fileCount: fileCount
        ))
    }

    private func installVerifiedFile(from partial: URL, to finalURL: URL) throws {
        try fileManager.createDirectory(at: finalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: finalURL.path) {
            try fileManager.removeItem(at: finalURL)
        }
        try fileManager.moveItem(at: partial, to: finalURL)
    }

    private func isFileInstalled(_ url: URL, spec: ModelFileSpec) -> Bool {
        guard fileManager.fileExists(atPath: url.path) else { return false }
        if let expected = spec.size {
            let actual = (try? fileManager.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
            guard actual == expected else { return false }
        }
        return (try? Self.sha256Hex(ofFileAt: url)) == spec.sha256
    }

    // MARK: - Cleanup

    public func purgeTempFiles() {
        try? fileManager.removeItem(at: tempDirectory)
    }

    public func purgeTempFiles(forModelID modelID: String) {
        let url = tempDirectory.appendingPathComponent(modelID, isDirectory: true)
        try? fileManager.removeItem(at: url)
    }

    // MARK: - Hashing

    public static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
