import Foundation

/// How the keyboard and the app talk. The keyboard cannot use the microphone, so it asks the app.
/// Each file has one writer and is replaced whole.
struct SessionInfo: Codable, Equatable {
    enum State: String, Codable { case off, ready, listening, working, meeting, failed }
    var version = SharedSession.version
    var state: State = .off
    var commandID: UUID?
    var heartbeat = Date()
    var endsAt: Date?
    var message: String?

    /// What the panel may believe. A stopped app cannot write `off`, so silence means off.
    func trusted(now: Date = Date()) -> SessionInfo {
        guard version == SharedSession.version else {
            return SessionInfo(message: "Open OpenWispr to finish updating.")
        }
        guard state == .off || now.timeIntervalSince(heartbeat) <= SharedSession.heartbeatLimit else {
            let interrupted = state == .listening || state == .working
            return SessionInfo(message: interrupted ? "The microphone stopped. Try again." : nil)
        }
        return self
    }
}

struct SessionCommand: Codable, Equatable {
    enum Action: String, Codable { case open, start, stop, cancel, end }
    var version = SharedSession.version
    /// `stop` and `cancel` carry the ID of the `start` they belong to.
    var id = UUID()
    var action: Action
    var issuedAt = Date()
}

struct SessionResult: Codable, Equatable {
    var version = SharedSession.version
    var commandID: UUID
    var text: String
    var createdAt = Date()
}

struct KeyboardSeen: Codable {
    var seenAt = Date()
    var fullAccess: Bool
}

struct SharedSession: Sendable {
    static let version = 1
    static let heartbeatLimit: TimeInterval = 3
    static let resultLifetime: TimeInterval = 600
    static let levelCount = 32
    static let group = "group.com.openwispr.ios"
    static let microphoneURL = URL(string: "openwispr://microphone")!

    let folder: URL

    /// Nil when the App Group is missing, or in a keyboard that iOS gives no access.
    static var live: SharedSession? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group).map(SharedSession.init)
    }

    private func read<T: Decodable>(_ name: String) -> T? {
        guard let data = try? Data(contentsOf: folder.appending(path: name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func write(_ value: some Encodable, _ name: String) throws {
        try JSONEncoder().encode(value).write(
            to: folder.appending(path: name),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    var session: SessionInfo { read("session.json") ?? SessionInfo() }
    func write(_ info: SessionInfo) throws { try write(info, "session.json") }

    var command: SessionCommand? { read("command.json") }
    func send(_ command: SessionCommand) throws {
        try write(command, "command.json")
        DarwinSignal.post()
    }

    func result(for id: UUID, now: Date = Date()) -> SessionResult? {
        guard let result: SessionResult = read("result.json"), result.version == Self.version, result.commandID == id,
              now.timeIntervalSince(result.createdAt) < Self.resultLifetime else { return nil }
        return result
    }
    func write(_ result: SessionResult) throws { try write(result, "result.json") }
    func clearResult() { try? FileManager.default.removeItem(at: folder.appending(path: "result.json")) }
    func clearOldResult(now: Date = Date()) {
        guard let result: SessionResult = read("result.json") else { return }
        if now.timeIntervalSince(result.createdAt) >= Self.resultLifetime { clearResult() }
    }

    // MARK: Dictations made in the keyboard

    /// Audio is here from the first word until its text is safe. The app moves what is left to History.
    private var dictations: URL { folder.appending(path: "Dictations") }
    func audioURL(_ id: UUID) -> URL { dictations.appending(path: "\(id.uuidString).caf") }
    func write(_ result: SessionResult, for id: UUID) throws { try write(result, "Dictations/\(id.uuidString).json") }

    /// Finished texts, and audio that never became text. Audio that is still growing is left alone.
    func takeDictations(text: (SessionResult) throws -> Void, audio: (UUID, URL) throws -> Void) {
        let files = (try? FileManager.default.contentsOfDirectory(at: dictations, includingPropertiesForKeys: nil)) ?? []
        for file in files {
            if file.pathExtension == "json" {
                guard let result: SessionResult = read("Dictations/\(file.lastPathComponent)"), (try? text(result)) != nil else { continue }
                try? FileManager.default.removeItem(at: audioURL(result.commandID))
                try? FileManager.default.removeItem(at: file)
            } else if let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                      !files.contains(where: { $0.lastPathComponent == "\(id.uuidString).json" }),
                      let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      Date().timeIntervalSince(changed) > 15 {
                try? audio(id, file)
            }
        }
    }

    /// The personal dictionary, for the keyboard.
    func terms<T: Decodable>() -> [T]? { read("terms.json") }
    func write(terms: [some Encodable]) { try? write(terms, "terms.json") }

    var learned: Predictor.Learned? { read("learned.json") }
    func write(_ learned: Predictor.Learned) { try? write(learned, "learned.json") }

    var keyboard: KeyboardSeen? { read("keyboard.json") }
    func write(_ seen: KeyboardSeen) { try? write(seen, "keyboard.json") }

    var levels: [Float] {
        guard let data = try? Data(contentsOf: folder.appending(path: "levels.bin")),
              data.count == Self.levelCount * 4 else { return Array(repeating: 0, count: Self.levelCount) }
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
    func write(levels: [Float]) {
        try? levels.withUnsafeBytes { Data($0) }.write(to: folder.appending(path: "levels.bin"), options: .atomic)
    }
}

/// Wakes the app the moment the keyboard writes a command. It reaches the app only while it is running.
enum DarwinSignal {
    private static var name: CFString { "com.openwispr.ios.session" as CFString }

    static func post() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name), nil, nil, true
        )
    }

    static func listen() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            Listener.shared.continuation = continuation
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), nil,
                { _, _, _, _, _ in Listener.shared.continuation?.yield() },
                name, nil, .deliverImmediately
            )
        }
    }

    /// The app listens once, for as long as it runs.
    private final class Listener: @unchecked Sendable {
        static let shared = Listener()
        var continuation: AsyncStream<Void>.Continuation?
    }
}
