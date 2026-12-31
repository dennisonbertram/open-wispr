import Foundation
import GRDB

/// The Chrome extension that reads speaker names from Google Meet: its files, and the
/// registration that lets it reach this app.
public struct MeetExtension: Sendable {
    public static let hostName = "com.openwispr.meet"
    /// Fixed by the `key` in Extension/manifest.json.
    public static let origin = "chrome-extension://bdolbgbipnkgglhmagimeolieiebgnpe/"

    /// The extension's files. They are copied out of the app because Chrome remembers the path.
    public let folder: URL
    let bundledFolder: URL?
    let registration: URL
    let executable: URL?

    public init(
        folder: URL = DatabaseManager.defaultDataDirectory().appendingPathComponent("MeetExtension", isDirectory: true),
        bundledFolder: URL? = Bundle.main.resourceURL?.appendingPathComponent("MeetExtension", isDirectory: true),
        chromeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Google/Chrome", isDirectory: true),
        executable: URL? = Bundle.main.executableURL
    ) {
        self.folder = folder
        self.bundledFolder = bundledFolder
        self.registration = chromeDirectory.appendingPathComponent("NativeMessagingHosts/\(Self.hostName).json")
        self.executable = executable
    }

    public var isSetUp: Bool { FileManager.default.fileExists(atPath: registration.path) }

    public func setUp() throws {
        let files = FileManager.default
        guard let bundledFolder, let executable, files.fileExists(atPath: bundledFolder.path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        if !files.contentsEqual(atPath: bundledFolder.path, andPath: folder.path) {
            try files.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Copy first, so that a failed copy leaves the working files alone.
            let copy = folder.appendingPathExtension("new")
            try? files.removeItem(at: copy)
            try files.copyItem(at: bundledFolder, to: copy)
            if files.fileExists(atPath: folder.path) { try files.removeItem(at: folder) }
            try files.moveItem(at: copy, to: folder)
        }
        let manifest: [String: Any] = [
            "name": Self.hostName,
            "description": "Speaker names from Google Meet for OpenWispr",
            "path": executable.path,
            "type": "stdio",
            "allowed_origins": [Self.origin]
        ]
        try? files.removeItem(at: Self.offMarker(in: folder.deletingLastPathComponent()))
        try files.createDirectory(at: registration.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            .write(to: registration, options: .atomic)
    }

    /// Repairs the files and the registration after the app was updated or moved.
    public func refresh() {
        if isSetUp { try? setUp() }
    }

    public func turnOff() throws {
        // A connection that is open now doesn't notice that its registration is gone.
        try? Data().write(to: Self.offMarker(in: folder.deletingLastPathComponent()))
        if isSetUp { try FileManager.default.removeItem(at: registration) }
    }

    static func offMarker(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent("MeetExtension.off")
    }

    var installedVersion: String? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return manifest["version"] as? String
    }
}

/// Chrome starts a second copy of the app to pass on what the extension sees. That copy has no
/// windows. It reads messages until Chrome closes the pipe, and writes speaking times beside the
/// audio of the meeting that is being recorded. When nothing is being recorded it writes nothing.
public enum MeetBridge {
    struct Message: Decodable {
        struct Speech: Decodable {
            let id: String
            let name: String
            let start: Double
            let end: Double
        }
        let call: String?
        let speech: [Speech]?
    }

    private static let maximumMessageBytes = 1 << 20
    private static let maximumFileBytes: UInt64 = 20 << 20
    /// A recording writes audio all the time. An older file means a leftover from a crash.
    private static let activeAudioAge: TimeInterval = 15

    /// Returns true when Chrome started this process, after the connection has ended.
    public static func runIfStartedByChrome(arguments: [String] = CommandLine.arguments) -> Bool {
        guard arguments.contains(MeetExtension.origin) else { return false }
        run(input: .standardInput, output: .standardOutput, dataDirectory: DatabaseManager.defaultDataDirectory())
        return true
    }

    static func run(input: FileHandle, output: FileHandle, dataDirectory: URL) {
        let meetExtension = MeetExtension(folder: dataDirectory.appendingPathComponent("MeetExtension"))
        let offMarker = MeetExtension.offMarker(in: dataDirectory).path
        while let header = read(4, from: input) {
            let length = header.enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
            guard length <= maximumMessageBytes, let body = read(length, from: input) else { return }
            guard !FileManager.default.fileExists(atPath: offMarker) else { return }
            var saved = false
            if let directory = recordingDirectory(dataDirectory: dataDirectory),
               let message = try? JSONDecoder().decode(Message.self, from: body) {
                saved = append(message, to: directory)
            }
            var reply: [String: Any] = ["recording": saved]
            reply["extensionVersion"] = meetExtension.installedVersion
            guard let data = try? JSONSerialization.data(withJSONObject: reply) else { return }
            let size = withUnsafeBytes(of: UInt32(data.count).littleEndian) { Data($0) }
            do { try output.write(contentsOf: size + data) } catch { return }
        }
    }

    private static func read(_ count: Int, from input: FileHandle) -> Data? {
        var data = Data()
        while data.count < count {
            guard let part = try? input.read(upToCount: count - data.count), !part.isEmpty else { return nil }
            data.append(part)
        }
        return data
    }

    /// The audio folder of the meeting being recorded now. Opens the database read-only.
    static func recordingDirectory(dataDirectory: URL, now: Date = Date()) -> URL? {
        var configuration = Configuration()
        configuration.readonly = true
        configuration.busyMode = .timeout(1)
        let path = dataDirectory.appendingPathComponent("openwispr.sqlite").path
        guard FileManager.default.fileExists(atPath: path),
              let queue = try? DatabaseQueue(path: path, configuration: configuration),
              let directories = try? queue.read({ db in
                  let others = MeetingPlatform.notMeet.map(\.rawValue)
                  return try String.fetchAll(db, sql: """
                      SELECT audio_dir FROM meetings
                      WHERE status = 'recording' AND audio_dir IS NOT NULL
                        AND platform NOT IN (\(databaseQuestionMarks(count: others.count))) ORDER BY started_at DESC
                      """, arguments: StatementArguments(others))
              }) else { return nil }
        return directories.lazy.map { URL(fileURLWithPath: $0, isDirectory: true) }.first { directory in
            [TurnChannel.remote, .you].contains { channel in
                guard let newest = AudioChunkStore.chunkFiles(in: directory, channel: channel).last,
                      let attributes = try? FileManager.default.attributesOfItem(atPath: newest.path),
                      let changed = attributes[.modificationDate] as? Date else { return false }
                return now.timeIntervalSince(changed) < activeAudioAge
            }
        }
    }

    /// Returns false when speech could not be saved.
    private static func append(_ message: Message, to directory: URL) -> Bool {
        let encoder = JSONEncoder()
        var lines = Data()
        for speech in message.speech ?? [] {
            guard let start = Int64(exactly: speech.start.rounded()), let end = Int64(exactly: speech.end.rounded()), end > start,
                  let line = try? encoder.encode(MeetSpeech(
                      call: String((message.call ?? "").prefix(40)),
                      id: String(speech.id.prefix(200)),
                      name: String(speech.name.prefix(200)),
                      start: start,
                      end: end
                  )) else { continue }
            lines.append(line)
            lines.append(0x0A)
        }
        guard !lines.isEmpty else { return true }
        // O_APPEND keeps lines whole when two Chrome profiles write at once.
        let file = open(directory.appendingPathComponent(MeetSpeakerNames.fileName).path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard file >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        guard let size = try? handle.seekToEnd(), size < maximumFileBytes else { return false }
        return (try? handle.write(contentsOf: lines)) != nil
    }
}
