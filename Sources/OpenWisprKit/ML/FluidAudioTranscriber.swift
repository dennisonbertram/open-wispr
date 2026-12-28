import Foundation
import FluidAudio

/// FluidAudio `Parakeet-TDT-0.6B-v3` CoreML transcriber running on the Apple Neural
/// Engine (`D-09`). Loads only from already-downloaded, SHA-256-verified files in
/// `models/parakeet-tdt-0.6b-v3-coreml` so default mode stays 100% offline.
public actor FluidAudioParakeetTranscriber: DictationTranscribing {
    /// `AsrManager` is a non-Sendable FluidAudio class; the actor serializes all access.
    private final class ManagerBox: @unchecked Sendable {
        let manager: AsrManager
        init(_ manager: AsrManager) { self.manager = manager }
    }

    public static let defaultIdleTimeoutMs = ModelResidency.idleTimeoutMs

    private let modelsRoot: URL
    private let idleTimeoutMs: Int64
    private var managerBox: ManagerBox?
    private var loadInFlight: Task<ManagerBox, Error>?
    /// Transcriptions running now. FluidAudio crashes if its models are cleaned up under one.
    private var activeUses = 0
    private var lastUsedMs: Int64 = 0
    private var idleUnloadTask: Task<Void, Never>?
    private let logger = PrivacyLogger(category: .ml)

    public static let modelFolderName = "parakeet-tdt-0.6b-v3-coreml"

    public init(
        modelsRoot: URL = DatabaseManager.defaultDataDirectory().appendingPathComponent("models", isDirectory: true),
        idleTimeoutMs: Int64 = FluidAudioParakeetTranscriber.defaultIdleTimeoutMs
    ) {
        self.modelsRoot = modelsRoot
        self.idleTimeoutMs = idleTimeoutMs
    }

    public static func modelDirectory(modelsRoot: URL) -> URL {
        modelsRoot.appendingPathComponent(modelFolderName, isDirectory: true)
    }

    /// Verifies every file FluidAudio's Parakeet v3 loader requires before we call it.
    /// This prevents FluidAudio from attempting a network download when models are absent.
    public static func modelsInstalled(modelsRoot: URL) -> Bool {
        let directory = modelDirectory(modelsRoot: modelsRoot)
        let requiredFiles = [
            "Preprocessor.mlmodelc/coremldata.bin",
            "Encoder.mlmodelc/coremldata.bin",
            "Decoder.mlmodelc/coremldata.bin",
            "JointDecision.mlmodelc/coremldata.bin",
            "parakeet_vocab.json"
        ]
        return requiredFiles.allSatisfy { relativePath in
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(relativePath).path)
        }
    }

    public func isModelLoaded() -> Bool {
        managerBox != nil
    }

    public func transcribe(samples: [Float]) async throws -> String {
        guard !samples.isEmpty else { throw DictationEngineError.emptyAudio }
        let box = try await ensureLoaded()
        activeUses += 1
        defer {
            activeUses -= 1
            touch()
        }
        let result = try await box.manager.transcribe(Self.padded(samples), source: .microphone)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// FluidAudio refuses audio shorter than one second, so a quick "Yes" needs silence after it.
    static func padded(_ samples: [Float]) -> [Float] {
        samples + [Float](repeating: 0, count: max(0, 16_000 - samples.count))
    }

    public func prepare() async {
        guard (try? await ensureLoaded()) != nil else { return }
        touch()
    }

    private func touch() {
        lastUsedMs = EpochClock.nowMs()
        idleUnloadTask?.cancel()
        let timeout = idleTimeoutMs
        idleUnloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, timeout)) * 1_000_000)
            guard !Task.isCancelled else { return }
            await self?.unloadIfIdle()
        }
    }

    /// Unloads the CoreML models after 15 minutes without use (`< 150 MB` idle RSS).
    public func unloadIfIdle() {
        guard managerBox != nil, activeUses == 0 else { return }
        if EpochClock.nowMs() - lastUsedMs < idleTimeoutMs { return }
        unload()
        logger.log(.inference, detail: "parakeet unloaded after idle")
    }

    /// Unloads the CoreML models to reclaim ANE/CPU memory.
    public func unload() {
        // A running transcription keeps its own reference and frees the models when it ends.
        if activeUses == 0 { managerBox?.manager.cleanup() }
        managerBox = nil
    }

    private func ensureLoaded() async throws -> ManagerBox {
        if let managerBox { return managerBox }
        if let loadInFlight {
            return try await loadInFlight.value
        }
        guard Self.modelsInstalled(modelsRoot: modelsRoot) else {
            throw DictationEngineError.modelsNotInstalled("Parakeet-TDT-0.6B-v3")
        }
        let directory = Self.modelDirectory(modelsRoot: modelsRoot)
        let task = Task<ManagerBox, Error> { [logger] in
            logger.log(.inference, detail: "loading parakeet on ANE")
            let models = try await AsrModels.load(from: directory, version: .v3)
            let manager = AsrManager(config: .default)
            try await manager.initialize(models: models)
            return ManagerBox(manager)
        }
        loadInFlight = task
        defer { loadInFlight = nil }
        do {
            let box = try await task.value
            managerBox = box
            return box
        } catch {
            throw DictationEngineError.modelLoadFailed(String(describing: error))
        }
    }
}
