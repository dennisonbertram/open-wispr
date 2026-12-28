import Foundation
import Observation
import OpenWisprKit
import Speech

/// Downloads and checks the speech models.
@MainActor @Observable
final class SpeechModels {
    enum State: Equatable { case missing, downloading(Double), failed(String), ready }
    private(set) var state: State
    static let requiredSpace: Int64 = 1_200_000_000

    @ObservationIgnored private let downloader: ModelDownloader?
    @ObservationIgnored private var task: Task<Void, Never>?

    init() {
        Self.clearOldCompiledModels()
        downloader = (try? ModelManifest.loadBundled()).map {
            ModelDownloader(manifest: Self.phoneManifest($0), transport: ChunkedModelTransport())
        }
        state = .missing
        if installed { state = .ready }
        Task { await Self.installForKeyboard() }
    }

    /// iOS keeps a 1.1 GB compiled copy of the speech model for each folder the app has lived in
    /// and never removes the old ones. An update moves the app, so the old copy goes here.
    private static func clearOldCompiledModels() {
        let place = NSHomeDirectory() + ProcessInfo.processInfo.operatingSystemVersionString
        guard UserDefaults.standard.string(forKey: "compiledModelsPlace") != place, let id = Bundle.main.bundleIdentifier else { return }
        let cache = URL.cachesDirectory.appending(path: "\(id)/com.apple.e5rt.e5bundlecache")
        do {
            if FileManager.default.fileExists(atPath: cache.path) { try FileManager.default.removeItem(at: cache) }
            UserDefaults.standard.set(place, forKey: "compiledModelsPlace")
        } catch {} // Tried again at the next launch.
    }

    /// The keyboard has too little memory for our models and uses the recognizer of iOS, which iOS downloads and shares.
    private static func installForKeyboard() async {
        guard SpeechTranscriber.isAvailable, let language = await SpeechTranscriber.supportedLocale(equivalentTo: .current) else { return }
        let transcriber = SpeechTranscriber(locale: language, preset: .transcription)
        try? await AssetInventory.assetInstallationRequest(supporting: [transcriber])?.downloadAndInstall()
    }

    private var installed: Bool {
        downloader.map { d in d.manifest.models.allSatisfy(d.isModelInstalled) } ?? false
    }

    var size: Int64 { downloader?.manifest.models.reduce(0) { $0 + $1.totalBytes } ?? 0 }

    /// The Mac manifest also lists model variants that the speech code never loads.
    nonisolated static func phoneManifest(_ manifest: ModelManifest) -> ModelManifest {
        let wanted = [
            FluidAudioParakeetTranscriber.modelFolderName:
                ["Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc", "JointDecision.mlmodelc", "parakeet_vocab.json"],
            FluidAudioDiarizer.modelFolderName: ["pyannote_segmentation.mlmodelc", "wespeaker_v2.mlmodelc"],
        ]
        return ModelManifest(models: manifest.models.compactMap { model in
            guard let parts = wanted[model.id] else { return nil }
            let files = model.files.filter { file in parts.contains { file.path == $0 || file.path.hasPrefix($0 + "/") } }
            return ModelSpec(
                id: model.id, displayName: model.displayName, bundle: model.bundle, repo: model.repo, revision: model.revision,
                destination: model.destination, totalBytes: files.reduce(0) { $0 + ($1.size ?? 0) }, files: files
            )
        })
    }

    func download() {
        guard let downloader, task == nil else { return }
        let free = (try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? .max
        guard free >= Self.requiredSpace else {
            state = .failed("OpenWispr needs \(Self.requiredSpace.formatted(.byteCount(style: .file))) of free space to set up.")
            return
        }
        state = .downloading(0)
        let total = Double(size)
        task = Task {
            defer { task = nil }
            var done: Int64 = 0
            do {
                for model in downloader.manifest.models {
                    let before = done
                    try await downloader.download(model: model) { progress in
                        let fraction = Double(before + progress.bytesDownloaded) / total
                        Task { @MainActor in if case .downloading = self.state { self.state = .downloading(min(1, fraction)) } }
                    }
                    done += model.totalBytes
                }
                var folder = downloader.modelsDirectory
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? folder.setResourceValues(values)
                state = .ready
            } catch {
                state = .failed("The download stopped. It goes on from where it was.")
            }
        }
    }
}

/// Fetches files in pieces and keeps the pieces, so a stopped download goes on even after the app was closed.
struct ChunkedModelTransport: ModelFileTransport {
    static let chunk: Int64 = 8 << 20
    var session = URLSession(configuration: .ephemeral)
    var folder = URL.cachesDirectory.appending(path: "ModelDownloads")

    func download(from url: URL, to partialURL: URL, resumeOffset: Int64, onProgress: @escaping @Sendable (Int64) -> Void) async throws {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let kept = folder.appending(path: ModelDownloader.sha256Hex(of: Data(url.absoluteString.utf8)))
        if !files.fileExists(atPath: kept.path) { files.createFile(atPath: kept.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: kept)
        defer { try? handle.close() }
        var offset = Int64(try handle.seekToEnd())
        while true {
            try Task.checkCancellation()
            var request = URLRequest(url: url)
            request.setValue("bytes=\(offset)-\(offset + Self.chunk - 1)", forHTTPHeaderField: "Range")
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse
            switch http?.statusCode {
            case 206: break
            case 200: // The server sent the whole file.
                try handle.truncate(atOffset: 0)
                offset = 0
            case 416: // Nothing is left, or the kept piece is too long. The checksum decides.
                try? files.removeItem(at: partialURL)
                return try files.moveItem(at: kept, to: partialURL)
            default: throw ModelDownloadError.downloadFailed(file: url.lastPathComponent, reason: "HTTP \(http?.statusCode ?? 0)")
            }
            try handle.write(contentsOf: data)
            offset += Int64(data.count)
            onProgress(offset)
            let total = http?.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap { Int64($0) }
            if http?.statusCode == 200 || data.isEmpty || total.map({ offset >= $0 }) ?? (data.count < Self.chunk) { break }
        }
        try? files.removeItem(at: partialURL)
        try files.moveItem(at: kept, to: partialURL)
    }
}
