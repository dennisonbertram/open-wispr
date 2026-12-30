import Combine
import Foundation
import SwiftUI

/// Observable UI state shared by the main window, menu bar popover, and Flow Bar.
@MainActor
public final class AppModel: ObservableObject {
    public enum SidebarSection: String, CaseIterable, Identifiable, Sendable {
        case meetings
        case ask
        case history
        case dictionary
        case settings

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .meetings: return "Meetings"
            case .ask: return "Ask"
            case .history: return "History"
            case .dictionary: return "Dictionary"
            case .settings: return "Settings"
            }
        }

        public var symbol: String {
            switch self {
            case .meetings: return "waveform"
            case .ask: return "text.bubble"
            case .history: return "clock.arrow.circlepath"
            case .dictionary: return "character.book.closed"
            case .settings: return "slider.horizontal.3"
            }
        }
    }

    // Navigation
    @Published public var selectedSection: SidebarSection = .meetings

    // Meetings data (SQLite-backed)
    @Published public var meetings: [Meeting] = []
    @Published public var selectedMeetingID: String?
    @Published public var dictionaryEntries: [DictionaryEntry] = []
    @Published public var voiceprints: [Voiceprint] = []
    /// Dictation history, newest first.
    @Published public private(set) var dictations: [Dictation] = []

    // Shell state
    @Published public var flowBarState: FlowBarState = .idle
    @Published public var privacyStatus: PrivacyStatus = .localOnly
    @Published public var tccHealth: TCCHealthStatus = .unknown
    /// True only when the CGEventTap is created and enabled (permissions granted).
    @Published public var hotkeyListenerActive: Bool = false
    @Published public var isRecordingMeeting = false
    @Published public var recordingStartedAt: Date?
    /// A dictation or a meeting recording has the microphone, so nothing should be spoken aloud.
    public var isMicrophoneInUse: Bool { flowBarState != .idle || isRecordingMeeting }
    /// Loudness of the meeting being recorded.
    public var liveLevels: () -> VoiceLevels = { VoiceLevels() }
    public var lastDictation: String? { dictations.first?.text }
    @Published public var activeMicrophoneName: String = "System Default"

    // Launch recovery banners (REQ-018) & live meeting warnings
    @Published public var recoveryBanners: [RecoveryBannerSpec] = []
    @Published public var meetingAlert: String?
    @Published public var onboardingPresented: Bool = false
    /// Bumped whenever turns, speakers, summaries, or search results change.
    @Published public var dataRevision: Int = 0
    @Published public var summarizingMeetingID: String?
    @Published public var summaryNotice: String?

    // Search / filter (VIEW-04)
    @Published public var searchQuery: String = ""
    @Published public var platformFilter: MeetingPlatform?
    @Published public var searchFocusRequest: Int = 0

    /// A source clicked under an answer. The meetings screen opens it and clears this.
    @Published public var requestedPassage: Passage?
    /// Ended meetings whose transcript is still being improved.
    @Published public var finishingMeetingIDs: Set<String> = []
    public let chat: ChatController

    // Connection
    public let database: DatabaseManager?
    public let pendant: OmiPendant
    private var pendantChanges: AnyCancellable?
    private let logger = PrivacyLogger(category: .app)

    public init(database: DatabaseManager?, pendant: OmiPendant? = nil) {
        self.database = database
        chat = ChatController(database: database)
        self.pendant = pendant ?? OmiPendant()
        // Views that observe the model also follow the pendant.
        pendantChanges = self.pendant.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        reloadAll()
    }

    // MARK: - Data loading

    public func reloadAll() {
        reloadMeetings()
        reloadDictionary()
        reloadVoiceprints()
        dictations = (try? database?.dictations()) ?? []
    }

    public func reloadMeetings() {
        guard let database else {
            meetings = []
            return
        }
        do {
            meetings = try database.allMeetings()
            if let selectedMeetingID, !meetings.contains(where: { $0.id == selectedMeetingID }) {
                self.selectedMeetingID = nil
            }
        } catch {
            logger.log(.databaseOpened, detail: "reloadMeetings failed")
            meetings = []
        }
    }

    public func reloadDictionary() {
        guard let database else {
            dictionaryEntries = []
            return
        }
        dictionaryEntries = (try? database.dictionaryEntries()) ?? []
    }

    public func reloadVoiceprints() {
        guard let database else {
            voiceprints = []
            return
        }
        voiceprints = (try? database.voiceprints()) ?? []
    }

    public var selectedMeeting: Meeting? {
        guard let selectedMeetingID else { return nil }
        return meetings.first { $0.id == selectedMeetingID }
    }

    public func selectMeeting(_ id: String?) {
        selectedMeetingID = id
    }

    public func requestSearchFocus() {
        searchFocusRequest += 1
    }

    public func bumpDataRevision() {
        dataRevision &+= 1
    }

    /// Meetings shown in the list after applying the platform chip and (in this
    /// shell) a simple title substring filter. STEP-07 upgrades this to FTS5.
    public func visibleMeetings() -> [Meeting] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return meetings.filter { meeting in
            if let platformFilter, meeting.platformValue != platformFilter { return false }
            if trimmed.isEmpty { return true }
            return meeting.title.localizedCaseInsensitiveContains(trimmed)
        }
    }

    // MARK: - Manual meeting shell (wired to the audio engine in STEP-05)

    @discardableResult
    public func startManualRecording(now: Date = Date()) -> Meeting? {
        guard let database else { return nil }
        let startedAt = Int64(now.timeIntervalSince1970 * 1000)
        let id = UUID().uuidString
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, h:mm a"
        let title = "Recording, \(formatter.string(from: now))"
        let audioDir = DatabaseManager.defaultDataDirectory()
            .appendingPathComponent("audio", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
        var meeting = Meeting(
            id: id,
            title: title,
            platform: .manual,
            startedAt: startedAt,
            status: .recording,
            audioDir: audioDir.path
        )
        do {
            meeting = try database.insertMeeting(meeting)
        } catch {
            return nil
        }
        reloadMeetings()
        selectedMeetingID = meeting.id
        isRecordingMeeting = true
        recordingStartedAt = now
        return meeting
    }

    public func stopRecording(now: Date = Date()) {
        guard let database, let id = selectedMeetingID ?? meetings.first(where: { $0.statusValue == .recording })?.id else {
            isRecordingMeeting = false
            recordingStartedAt = nil
            return
        }
        let endedAt = Int64(now.timeIntervalSince1970 * 1000)
        try? database.setMeetingStatus(id: id, status: .completed, endedAt: endedAt)
        isRecordingMeeting = false
        recordingStartedAt = nil
        reloadMeetings()
    }

    // MARK: - Shared helpers

    /// Adds finished text to the history, ordered by when the user spoke: an interrupted
    /// dictation can finish after a newer one. Returns false if it could not be saved to
    /// disk; it then stays listed only until the app quits.
    public func recordDictation(_ dictation: Dictation) -> Bool {
        let spokenAt = dictation.createdAt
        let index = dictations.firstIndex { $0.createdAt <= spokenAt } ?? dictations.endIndex
        dictations.insert(dictation, at: index)
        do {
            guard let database else { return false }
            try database.insertDictation(dictation)
            return true
        } catch {
            logger.log(.databaseOpened, detail: "save dictation failed")
            return false
        }
    }

    public func markDictationInserted(id: String) {
        guard let index = dictations.firstIndex(where: { $0.id == id }) else { return }
        dictations[index].wasInserted = true
        do {
            try database?.markDictationInserted(id: id)
        } catch {
            logger.log(.databaseOpened, detail: "mark dictation inserted failed")
        }
    }

    public func deleteDictation(id: String) {
        do {
            try database?.deleteDictation(id: id)
            dictations.removeAll { $0.id == id }
        } catch {
            flowBarState = .error("Couldn't delete that dictation")
        }
    }

    public func clearDictations() {
        do {
            try database?.deleteAllDictations()
            dictations = []
        } catch {
            flowBarState = .error("Couldn't clear the history")
        }
    }

    public func deleteMeeting(id: String) {
        guard let database else { return }
        let audioRoot = DatabaseManager.defaultDataDirectory().appendingPathComponent("audio", isDirectory: true)
        do {
            try database.deleteMeeting(id: id, audioRootDirectory: audioRoot)
        } catch {
            flowBarState = .error("Couldn't delete that meeting")
            return
        }
        if selectedMeetingID == id { selectedMeetingID = nil }
        recoveryBanners.removeAll { $0.id == "orphan-\(id)" }
        chat.meetingWasDeleted(id)
        reloadMeetings()
        bumpDataRevision()
    }
}

/// Shell actions wired by `AppDelegate`. Later steps extend this with real services.
@MainActor
public struct AppActions {
    public var startRecording: () -> Void = {}
    public var stopRecording: () -> Void = {}
    public var startOmiRecording: () -> Void = {}
    public var copyLastDictation: () -> Void = {}
    public var openMainWindow: (AppModel.SidebarSection?) -> Void = { _ in }
    public var closePopover: () -> Void = {}
    public var requestSearchFocus: () -> Void = {}
    public var deleteMeeting: (String) -> Void = { _ in }
    public var handleRecoveryAction: (RecoveryAction) -> Void = { _ in }
    public var setRoomDiarize: (String, Bool) -> Void = { _, _ in }
    public var applySpeakerRename: (String, String, String, Bool) -> Void = { _, _, _, _ in }
    public var applySpeakerMerge: (String, String, String, Bool) -> Void = { _, _, _, _ in }
    public var generateSummary: (String, Bool) -> Void = { _, _ in }
    public var copyMarkdown: (String) -> Void = { _ in }
    public var exportMarkdown: (String) -> Void = { _ in }
    public var applyHotkeyConfiguration: (HotkeyConfiguration) -> Void = { _ in }
    public var applyPreferences: () -> Void = {}
    public var openOnboarding: () -> Void = {}
    /// Lets a model finish loading before its files are erased.
    public var waitForModelLoading: () async -> Void = {}
    public var prepareForWipe: () -> Void = {}
    public var wipeDidComplete: (WipeSummary) -> Void = { _ in }

    public init() {}
}
