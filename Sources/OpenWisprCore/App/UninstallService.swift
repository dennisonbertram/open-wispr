import Foundation
import os

/// Raw meeting audio retention policy (REQ-016 / A-05).
public enum AudioRetentionPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    case fourteenDays = "14d"
    case immediate
    case forever

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fourteenDays: return "14 days (default)"
        case .immediate: return "Delete immediately"
        case .forever: return "Keep forever"
        }
    }

    /// `nil` means keep forever.
    public var retentionIntervalMs: Int64? {
        switch self {
        case .fourteenDays: return 14 * 24 * 60 * 60 * 1000
        case .immediate: return 0
        case .forever: return nil
        }
    }

    public static func current(defaults: UserDefaults = .standard) -> AudioRetentionPolicy {
        AudioRetentionPolicy(rawValue: defaults.string(forKey: AppPreferenceKeys.audioRetentionPolicy) ?? "") ?? .fourteenDays
    }

    public static func set(_ policy: AudioRetentionPolicy, defaults: UserDefaults = .standard) {
        defaults.set(policy.rawValue, forKey: AppPreferenceKeys.audioRetentionPolicy)
    }
}

/// Purges expired raw meeting audio while keeping SQLite transcripts intact and
/// stamping `audio_deleted_at` (architecture.md §3).
public struct AudioRetentionService: Sendable {
    public let database: DatabaseManager
    public let dataRoot: URL

    public init(database: DatabaseManager, dataRoot: URL = DatabaseManager.defaultDataDirectory()) {
        self.database = database
        self.dataRoot = dataRoot
    }

    @discardableResult
    public func purgeExpiredAudio(
        now: Int64 = EpochClock.nowMs(),
        policy: AudioRetentionPolicy = .current()
    ) -> Int {
        guard let interval = policy.retentionIntervalMs else { return 0 }
        let audioRoot = dataRoot.appendingPathComponent("audio", isDirectory: true)
        let meetings = (try? database.allMeetings()) ?? []
        var purged = 0
        for meeting in meetings where meeting.audioDeletedAt == nil {
            // Interrupted recordings may still need Finalize/Re-run, and `finalizing`
            // meetings await post-meeting transcription; only purge completed meetings.
            guard meeting.statusValue == .completed else { continue }
            let endedAt = meeting.endedAt ?? meeting.startedAt
            let expired = policy == .immediate || (now - endedAt) >= interval
            guard expired else { continue }
            // Without words (no model, or transcription failed) the recording is the only copy.
            guard let turns = try? database.turns(meetingID: meeting.id),
                  turns.contains(where: { $0.channelValue != .pause && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            else { continue }
            guard let directory = meeting.audioDirectory(in: audioRoot) else { continue }
            try? FileManager.default.removeItem(at: directory)
            guard !FileManager.default.fileExists(atPath: directory.path) else { continue }
            try? database.markAudioDeleted(meetingID: meeting.id, at: now)
            purged += 1
        }
        return purged
    }
}

public struct WipeSummary: Equatable, Sendable {
    public let removedDataDirectory: Bool
    public let removedDatabase: Bool
    public let removedKeychainItems: Int
    public let removedLoginItem: Bool
    public let removedDefaults: Bool
    public let freedBytes: Int64

    public init(
        removedDataDirectory: Bool,
        removedDatabase: Bool,
        removedKeychainItems: Int,
        removedLoginItem: Bool,
        removedDefaults: Bool,
        freedBytes: Int64
    ) {
        self.removedDataDirectory = removedDataDirectory
        self.removedDatabase = removedDatabase
        self.removedKeychainItems = removedKeychainItems
        self.removedLoginItem = removedLoginItem
        self.removedDefaults = removedDefaults
        self.freedBytes = freedBytes
    }

    public var footprintLabel: String {
        ByteCountFormatter.string(fromByteCount: freedBytes, countStyle: .decimal)
    }
}

public enum UninstallError: Error, Equatable, LocalizedError, Sendable {
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case let .failed(reason): return "Uninstall couldn't finish: \(reason)"
        }
    }
}

/// Confirmed **Uninstall / Wipe All Data** (`REQ-016` / TEST-015):
/// removes `~/Library/Application Support/OpenWispr` (models, audio, SQLite DB),
/// `UserDefaults`, Keychain BYO API keys, and the Login Item.
public final class UninstallService: @unchecked Sendable {
    public let dataRoot: URL
    public let keychain: any KeychainStore
    public let defaults: UserDefaults
    public let bundleIdentifier: String?
    public let launchAtLogin: (any LaunchAtLoginControlling)?
    public let database: DatabaseManager?
    public let meetExtension: MeetExtension?

    public init(
        dataRoot: URL = DatabaseManager.defaultDataDirectory(),
        keychain: any KeychainStore = SystemKeychainStore(),
        defaults: UserDefaults = .standard,
        launchAtLogin: (any LaunchAtLoginControlling)? = SystemLaunchAtLogin(),
        database: DatabaseManager? = nil,
        bundleIdentifier: String? = nil,
        meetExtension: MeetExtension? = nil
    ) {
        self.dataRoot = dataRoot
        self.keychain = keychain
        self.defaults = defaults
        self.launchAtLogin = launchAtLogin
        self.database = database
        self.bundleIdentifier = bundleIdentifier
        self.meetExtension = meetExtension
    }

    private func directorySize(_ url: URL) -> Int64 {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
        if !isDirectory.boolValue {
            return Int64((try? fileManager.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0)
        }
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }

    private var dataRootIsLink: Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: dataRoot.path)) != nil
    }

    /// What Uninstall removes. A linked data folder can lead to a folder that holds other things too,
    /// such as a whole disk, so only what OpenWispr itself writes there is taken from it.
    private var dataItems: [URL] {
        guard dataRootIsLink else { return [dataRoot] }
        let target = dataRoot.resolvingSymlinksInPath()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: target.path)) ?? []
        return names.filter {
            ["audio", "models"].contains($0) || $0.hasPrefix("MeetExtension") || $0.hasPrefix("openwispr.sqlite")
        }.map { target.appendingPathComponent($0) }
    }

    /// Exact on-disk footprint (models + audio + SQLite + WAL) shown in the confirmation modal.
    public func computeFootprintBytes() -> Int64 {
        var total = dataItems.reduce(0) { $0 + directorySize($1) }
        if let dbURL = database?.databaseURL, !dbURL.path.hasPrefix(dataRoot.path) {
            total += directorySize(dbURL)
            total += directorySize(URL(fileURLWithPath: dbURL.path + "-wal"))
            total += directorySize(URL(fileURLWithPath: dbURL.path + "-shm"))
        }
        return total
    }

    /// Permanently removes all local OpenWispr data. Safe to call twice.
    @discardableResult
    public func wipe() throws -> WipeSummary {
        let fileManager = FileManager.default

        // Never remove the home folder, the disk, or anything that holds them.
        let target = dataRoot.resolvingSymlinksInPath().path.lowercased()
        let home = fileManager.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path.lowercased()
        if "\(home)/".hasPrefix(target == "/" ? target : "\(target)/") {
            throw UninstallError.failed("The data folder leads to your home folder or the whole disk. Nothing was removed.")
        }
        let footprint = computeFootprintBytes()

        // 1. Delete every BYO API key from Keychain FIRST and surface failures.
        var removedKeychainItems = 0
        for provider in BYOProvider.allCases {
            do {
                removedKeychainItems += try keychain.deleteAll(service: provider.keychainService)
            } catch {
                throw UninstallError.failed("Couldn't delete Keychain items for \(provider.title): \(error.localizedDescription)")
            }
        }

        // 2. Close SQLite before deleting its files.
        try? database?.close()
        let databaseURL = database?.databaseURL

        // 3. Remove the Application Support data directory (models, audio, sqlite, backups).
        var removedDataDirectory = false
        if fileManager.fileExists(atPath: dataRoot.path) {
            do {
                let isLink = dataRootIsLink
                let folder = dataRoot.resolvingSymlinksInPath()
                for item in dataItems { try fileManager.removeItem(at: item) }
                if isLink {
                    // The folder goes too if nothing else is in it, then the link.
                    // Throws, and keeps the link, if the folder can't be read and so nothing in it was removed.
                    if try fileManager.contentsOfDirectory(atPath: folder.path).allSatisfy({ $0 == ".DS_Store" }) {
                        try? fileManager.removeItem(at: folder)
                    }
                    try fileManager.removeItem(at: dataRoot)
                }
                removedDataDirectory = true
            } catch {
                throw UninstallError.failed(error.localizedDescription)
            }
        }

        // 4. Remove any database files that lived outside dataRoot.
        var removedDatabase = removedDataDirectory
        if let databaseURL {
            for suffix in ["", "-wal", "-shm"] {
                let path = databaseURL.path + suffix
                if fileManager.fileExists(atPath: path) {
                    do {
                        try fileManager.removeItem(atPath: path)
                        removedDatabase = true
                    } catch {
                        throw UninstallError.failed(error.localizedDescription)
                    }
                }
            }
        }

        // 5. Remove preferences (`com.openwispr.*` + persistent domain when standard defaults).
        var removedDefaults = false
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("com.openwispr.") {
            defaults.removeObject(forKey: key)
            removedDefaults = true
        }
        if let bundleIdentifier, defaults === UserDefaults.standard {
            defaults.removePersistentDomain(forName: bundleIdentifier)
            removedDefaults = true
        }

        // 6. Unregister the Login Item.
        var removedLoginItem = false
        if let launchAtLogin {
            let wasEnabled = launchAtLogin.isEnabled
            do {
                if wasEnabled { try launchAtLogin.setEnabled(false) }
                removedLoginItem = wasEnabled || !launchAtLogin.isEnabled
            } catch {
                removedLoginItem = false
            }
        }

        // 7. Remove the connection to Chrome (best effort).
        try? meetExtension?.turnOff()

        // 8. Remove local caches (best effort).
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let cacheDirectory = caches.appendingPathComponent("OpenWispr", isDirectory: true)
            if fileManager.fileExists(atPath: cacheDirectory.path) {
                try? fileManager.removeItem(at: cacheDirectory)
            }
        }

        PrivacyLogger(category: .settings).log(.wipe, detail: "freedBytes=\(footprint)")
        return WipeSummary(
            removedDataDirectory: removedDataDirectory,
            removedDatabase: removedDatabase,
            removedKeychainItems: removedKeychainItems,
            removedLoginItem: removedLoginItem,
            removedDefaults: removedDefaults,
            freedBytes: footprint
        )
    }
}
