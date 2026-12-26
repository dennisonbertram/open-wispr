import Foundation

public struct ModelFileSpec: Codable, Equatable, Sendable {
    public let path: String
    public let size: Int64?
    public let sha256: String

    public init(path: String, size: Int64?, sha256: String) {
        self.path = path
        self.size = size
        self.sha256 = sha256
    }

    public var hasValidSHA256: Bool {
        sha256.count == 64 && sha256.allSatisfy { character in
            character.isNumber || ("a"..."f").contains(character)
        }
    }
}

public struct ModelSpec: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let displayName: String
    public let bundle: String
    public let repo: String
    public let revision: String
    public let destination: String
    public let totalBytes: Int64
    public let files: [ModelFileSpec]

    enum CodingKeys: String, CodingKey {
        case id
        case displayName = "display_name"
        case bundle
        case repo
        case revision
        case destination
        case totalBytes = "total_bytes"
        case files
    }

    public init(
        id: String,
        displayName: String,
        bundle: String,
        repo: String,
        revision: String,
        destination: String,
        totalBytes: Int64,
        files: [ModelFileSpec]
    ) {
        self.id = id
        self.displayName = displayName
        self.bundle = bundle
        self.repo = repo
        self.revision = revision
        self.destination = destination
        self.totalBytes = totalBytes
        self.files = files
    }

    public var downloadURLBuilder: (ModelFileSpec) -> URL {
        { file in
            let encoded = file.path.split(separator: "/").map {
                String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
            }.joined(separator: "/")
            return URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(encoded)")!
        }
    }

    public var isPinned: Bool {
        revision.count == 40 && files.allSatisfy(\.hasValidSHA256) && !files.isEmpty
    }
}

public struct ModelManifest: Codable, Equatable, Sendable {
    public let manifestVersion: Int
    public let models: [ModelSpec]

    enum CodingKeys: String, CodingKey {
        case manifestVersion = "manifest_version"
        case models
    }

    public init(manifestVersion: Int = 1, models: [ModelSpec]) {
        self.manifestVersion = manifestVersion
        self.models = models
    }

    public static let bundledResourceName = "model-manifest"

    /// Loads the pinned manifest from the resource bundle. Uses explicit lookup
    /// paths instead of `Bundle.module` so a packaged `.app` (resources in
    /// `Contents/Resources`) and `swift test` both work on any machine.
    public static func loadBundled(bundle: Bundle? = nil) throws -> ModelManifest {
        if let bundle, let url = bundle.url(forResource: bundledResourceName, withExtension: "json") {
            return try load(from: url)
        }
        let fileName = "\(bundledResourceName).json"
        let candidates: [URL?] = [
            Bundle.main.url(forResource: bundledResourceName, withExtension: "json", subdirectory: "OpenWispr_OpenWisprCore.bundle"),
            Bundle.main.url(forResource: bundledResourceName, withExtension: "json"),
            Bundle.main.resourceURL?.appendingPathComponent("OpenWispr_OpenWisprCore.bundle/\(fileName)"),
            Bundle.main.bundleURL.appendingPathComponent("OpenWispr_OpenWisprCore.bundle/\(fileName)"),
            Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OpenWispr_OpenWisprCore.bundle/\(fileName)"),
            Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("OpenWispr_OpenWisprCore.bundle/\(fileName)"),
            URL(fileURLWithPath: CommandLine.arguments.first ?? "")
                .deletingLastPathComponent()
                .appendingPathComponent("OpenWispr_OpenWisprCore.bundle/\(fileName)"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("OpenWispr_OpenWisprCore.bundle/\(fileName)"),
            // `swift test` / CLI runs from the package root: dev-only fallback to the
            // checked-in resource if no bundle was found.
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Sources/OpenWisprCore/Resources/\(fileName)")
        ]
        for candidate in candidates {
            if let candidate, FileManager.default.fileExists(atPath: candidate.path) {
                return try load(from: candidate)
            }
        }
        throw ModelManifestError.resourceMissing
    }

    public static func load(from url: URL) throws -> ModelManifest {
        let data = try Data(contentsOf: url)
        let manifest = try JSONDecoder().decode(ModelManifest.self, from: data)
        for model in manifest.models {
            guard model.isPinned else {
                throw ModelManifestError.invalidPinnedSpec(model.id)
            }
        }
        return manifest
    }

    /// Light installs only the ASR model; Full installs every model.
    public func models(for tier: ModelBundleTier) -> [ModelSpec] {
        switch tier {
        case .light: return models.filter { $0.bundle == "light" }
        case .full: return models
        }
    }

    public func model(id: String) -> ModelSpec? {
        models.first { $0.id == id }
    }

    public func totalDownloadBytes(for tier: ModelBundleTier) -> Int64 {
        models(for: tier).reduce(0) { $0 + $1.totalBytes }
    }

    public func totalFileCount(for tier: ModelBundleTier) -> Int {
        models(for: tier).reduce(0) { $0 + $1.files.count }
    }
}

public enum ModelManifestError: Error, Equatable, LocalizedError, Sendable {
    case resourceMissing
    case invalidPinnedSpec(String)

    public var errorDescription: String? {
        switch self {
        case .resourceMissing:
            return "The bundled model-manifest.json could not be found."
        case let .invalidPinnedSpec(id):
            return "The model manifest entry \(id) is missing a pinned revision or SHA-256 checksum."
        }
    }
}
