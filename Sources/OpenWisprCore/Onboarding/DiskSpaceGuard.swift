import Foundation

/// Local model bundle choices (REQ-002 / VIEW-01).
public enum ModelBundleTier: String, Codable, CaseIterable, Sendable {
    case light
    case full

    public var title: String {
        switch self {
        case .light: return "Light ASR-Only"
        case .full: return "Full Bundle"
        }
    }

    /// Spec display size (`1.3 GB` / `3.9 GB`).
    public var sizeLabel: String {
        switch self {
        case .light: return "1.3 GB"
        case .full: return "3.9 GB"
        }
    }

    /// Free disk space required before downloading (`>= 3 GB` light, `>= 8 GB` full).
    public var requiredDiskBytes: Int64 {
        switch self {
        case .light: return 3_000_000_000
        case .full: return 8_000_000_000
        }
    }

    public var summary: String {
        switch self {
        case .light: return "Parakeet-TDT-0.6B-v3 ASR only. Fast dictation with Raw ASR only auto-enabled."
        case .full: return "Parakeet ASR + Qwen3-4B cleanup/summaries + speaker diarization & voiceprints."
        }
    }
}

public struct DiskSpaceStatus: Equatable, Sendable {
    public let tier: ModelBundleTier
    public let availableBytes: Int64
    public let requiredBytes: Int64

    public var isSufficient: Bool {
        availableBytes >= requiredBytes
    }

    public var availableLabel: String {
        ByteCountFormatter.string(fromByteCount: availableBytes, countStyle: .decimal)
    }

    public var requiredLabel: String {
        ByteCountFormatter.string(fromByteCount: requiredBytes, countStyle: .decimal)
    }

    public var message: String {
        if isSufficient {
            return "\(availableLabel) free — enough for \(tier.title) (\(tier.sizeLabel))."
        }
        return "Not enough free disk space for \(tier.title) (\(tier.sizeLabel)). \(availableLabel) free, \(requiredLabel) required. Choose Light Install (1.3 GB) or free up space."
    }
}

public enum DiskSpaceError: Error, Equatable, LocalizedError, Sendable {
    case insufficientSpace(tier: ModelBundleTier, availableBytes: Int64, requiredBytes: Int64)

    public var errorDescription: String? {
        switch self {
        case let .insufficientSpace(tier, available, required):
            return DiskSpaceStatus(tier: tier, availableBytes: available, requiredBytes: required).message
        }
    }
}

public protocol DiskSpaceProviding: Sendable {
    func availableBytes(at url: URL) -> Int64
}

/// Uses `volumeAvailableCapacityForImportantUsage` (with a graceful fallback).
public struct SystemDiskSpaceProvider: DiskSpaceProviding {
    public init() {}

    public func availableBytes(at url: URL) -> Int64 {
        let fileManager = FileManager.default
        var probe = url
        while !fileManager.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { break }
            probe = parent
        }
        do {
            let values = try probe.resourceValues(forKeys: [
                .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityKey
            ])
            if let important = values.volumeAvailableCapacityForImportantUsage {
                return Int64(important)
            }
            if let capacity = values.volumeAvailableCapacity {
                return Int64(capacity)
            }
        } catch {
            return 0
        }
        return 0
    }
}

/// Enforces the `>= 8 GB` / `>= 3 GB` disk-space guard before model downloads.
public struct DiskSpaceGuard: Sendable {
    private let provider: any DiskSpaceProviding

    public init(provider: any DiskSpaceProviding = SystemDiskSpaceProvider()) {
        self.provider = provider
    }

    public func evaluate(tier: ModelBundleTier, destination: URL) -> DiskSpaceStatus {
        let available = provider.availableBytes(at: destination)
        return DiskSpaceStatus(tier: tier, availableBytes: available, requiredBytes: tier.requiredDiskBytes)
    }

    public func ensureSpace(tier: ModelBundleTier, destination: URL) throws {
        let status = evaluate(tier: tier, destination: destination)
        guard status.isSufficient else {
            throw DiskSpaceError.insufficientSpace(
                tier: tier,
                availableBytes: status.availableBytes,
                requiredBytes: status.requiredBytes
            )
        }
    }
}
