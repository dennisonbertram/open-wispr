import AVFoundation
import Observation
import OpenWisprKit
import SwiftUI

/// Everything the screens show, read from the database after each change.
@MainActor @Observable
final class AppModel {
    enum Tab: String, CaseIterable { case meetings = "Meetings", history = "History", dictionary = "Dictionary", settings = "Settings" }

    let database: DatabaseManager
    let models = SpeechModels()
    let microphone = MicrophoneSession()
    let recorder: MeetingRecorder
    let stage = LandscapeStage()
    private(set) var dictations: [Dictation] = []
    private(set) var terms: [DictionaryEntry] = []
    private(set) var meetings: [Meeting] = []
    private(set) var retrying: Set<String> = []
    private(set) var notice: Notice?

    // Kept here, outside the views, so folding an iPhone Duo never loses them.
    var tab = Tab.meetings
    var openMeeting: String?
    var search = ""
    var showsRecording = false

    /// Meetings without a finished transcript, and how far each one is.
    var progress: [String: MeetingProgress] = [:]
    var recovered: Set<String> = []
    /// Grows with every reload, so an open meeting reads its transcript again.
    private(set) var revision = 0
    var summarizing: Set<String> = []
    @ObservationIgnored var preparing: Task<Void, Never>?
    @ObservationIgnored var isInFront = true

    struct Notice: Equatable {
        let id = UUID()
        let text: String
        var undo: (@MainActor () -> Void)?
        static func == (a: Notice, b: Notice) -> Bool { a.id == b.id }
    }

    @ObservationIgnored private let transcriber = FluidAudioParakeetTranscriber()
    @ObservationIgnored private let pipeline: DictationPipeline
    @ObservationIgnored let diarizer = FluidAudioDiarizer()
    @ObservationIgnored private(set) lazy var processor = MeetingProcessor(database: database, transcriber: transcriber, diarizer: diarizer) { [weak self] id, now in
        Task { @MainActor in if self?.progress[id] != nil { self?.progress[id] = now } }
    }

    init(database: DatabaseManager) {
        self.database = database
        recorder = MeetingRecorder(database: database)
        pipeline = DictationPipeline(transcriber: transcriber, cleaner: AppleCleaner()) {
            (try? database.activeDictionaryEntries()) ?? []
        }
        microphone.transcribe = { [weak self] id, samples in try await self?.finishDictation(id, samples) ?? "" }
        microphone.discard = { id in try? FileManager.default.removeItem(at: MicrophoneSession.audioURL(id)) }
        microphone.cutOff = { [weak self] in
            self?.recoverDictations()
            self?.reload()
        }
        recorder.stopped = { [weak self] in self?.recordingStopped($0, $1) }
        recoverDictations()
        recoverMeetings()
        reload()
        let days = UserDefaults.standard.object(forKey: "keepAudioDays") as? Int ?? 14
        if days > 0 { deleteAudio(olderThan: days) }
        registerBackgroundWork()
        prepareTranscripts()
        keepLockScreen()
    }

    /// Loudness for the hills behind every screen, from whichever recorder is listening.
    var loudness: Float {
        let recent = recorder.isActive ? recorder.levels.suffix(4) : microphone.info.state == .listening ? microphone.levels.suffix(4) : []
        return recent.reduce(0, +) / 4
    }

    func reload() {
        revision += 1
        takeFromKeyboard()
        dictations = (try? database.dictations()) ?? []
        terms = (try? database.dictionaryEntries()) ?? []
        meetings = ((try? database.allMeetings()) ?? []).filter { $0.statusValue != .recording }
    }

    /// Dictations that the keyboard made by itself, and the dictionary that it uses for the next ones.
    private func takeFromKeyboard() {
        guard let shared = SharedSession.live else { return }
        shared.takeDictations { result in
            try database.deleteDictation(id: result.commandID.uuidString)
            try database.insertDictation(Dictation(id: result.commandID.uuidString, text: result.text, createdAt: Int64(result.createdAt.timeIntervalSince1970 * 1000)))
        } audio: { id, file in
            let kept = MicrophoneSession.audioURL(id)
            try FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: file, to: kept)
            try database.insertDictation(Dictation(id: id.uuidString, text: ""))
        }
        let terms = (try? database.activeDictionaryEntries()) ?? []
        shared.write(terms: terms)
        let texts = ((try? database.dictations()) ?? []).map(\.text)
        Task.detached(priority: .utility) {
            var learned = Predictor.Learned(texts: texts)
            learned.words = terms.map(\.replacement) + learned.words
            shared.write(learned)
        }
    }

    // MARK: Dictation

    func turnOnMicrophone() async {
        let asked = microphone.keyboardAsked
        await microphone.start()
        if asked, models.state == .ready { microphone.startForKeyboard() }
        await prepareSpeech()
    }

    func prepareSpeech() async {
        guard models.state == .ready else { return }
        await pipeline.prepare(rawOnly: false)
    }

    private func finishDictation(_ id: UUID, _ samples: [Float]) async throws -> String {
        let practice = microphone.isPractice(id)
        do {
            let text = try await pipeline.process(samples: samples, rawOnly: false).cleanedText
            if !practice {
                try database.deleteDictation(id: id.uuidString) // It is there without text if the microphone was cut off.
                if !text.isEmpty { try database.insertDictation(Dictation(id: id.uuidString, text: text)) }
                microphone.discard(id)
                reload()
            }
            return text
        } catch DictationEngineError.emptyAudio {
            microphone.discard(id)
            return ""
        } catch {
            // A row without text, next to its audio, is a dictation that can be tried again.
            if !practice, !dictations.contains(where: { $0.id == id.uuidString }) { try? database.insertDictation(Dictation(id: id.uuidString, text: "")) }
            reload()
            throw error
        }
    }

    func retry(_ dictation: Dictation) {
        guard let id = UUID(uuidString: dictation.id), retrying.insert(dictation.id).inserted else { return }
        Task {
            defer { retrying.remove(dictation.id) }
            do {
                let samples = try Self.readAudio(MicrophoneSession.audioURL(id))
                let text = try await pipeline.process(samples: samples, rawOnly: false).cleanedText
                try database.deleteDictation(id: dictation.id)
                if text.isEmpty {
                    show("No words were heard.")
                } else {
                    try database.insertDictation(Dictation(id: dictation.id, text: text, createdAt: dictation.createdAt))
                }
                microphone.discard(id)
                reload()
            } catch {
                show("This still could not be turned into text. The audio is kept.")
            }
        }
    }

    /// Finds audio that iOS cut off before it became text, and forgets failed rows whose audio is gone.
    private func recoverDictations() {
        let known = (try? database.dictations()) ?? []
        for row in known where row.text.isEmpty {
            if let id = UUID(uuidString: row.id), FileManager.default.fileExists(atPath: MicrophoneSession.audioURL(id).path) { continue }
            try? database.deleteDictation(id: row.id)
        }
        let folder = MicrophoneSession.audioURL(UUID()).deletingLastPathComponent()
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey, .fileSizeKey])) ?? []
        for file in files {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
            let values = try? file.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
            if let row = known.first(where: { $0.id == id.uuidString }) {
                if !row.text.isEmpty { microphone.discard(id) }
            } else if microphone.isPractice(id) || (values?.fileSize ?? 0) < 16_000 { // Half a second holds no words.
                microphone.discard(id)
            } else {
                let made = Int64((values?.creationDate ?? .now).timeIntervalSince1970 * 1000)
                try? database.insertDictation(Dictation(id: id.uuidString, text: "", createdAt: made))
            }
        }
    }

    nonisolated static func readAudio(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard file.length > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw DictationEngineError.emptyAudio
        }
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    func delete(_ dictation: Dictation) {
        try? database.deleteDictation(id: dictation.id)
        reload()
        show("Dictation deleted") { [self] in
            try? database.insertDictation(dictation)
            reload()
        }
    }

    // MARK: Dictionary

    static let termLimit = 200

    /// Returns why the term was refused, or nil.
    func addTerm(_ text: String) -> String? {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty { return "Type a name or term first." }
        if terms.contains(where: { $0.replacement.caseInsensitiveCompare(term) == .orderedSame }) { return "Already in your dictionary." }
        if terms.count >= Self.termLimit { return "The dictionary is full. Delete a term to add another." }
        do {
            try database.addDictionaryEntry(misspelling: "", replacement: term)
            reload()
            return nil
        } catch {
            return "A term can have up to 60 characters on one line."
        }
    }

    func delete(_ term: DictionaryEntry) {
        try? database.deleteDictionaryEntry(id: term.id)
        reload()
        show("Term deleted") { [self] in
            _ = try? database.addDictionaryEntry(misspelling: term.misspelling, replacement: term.replacement, now: term.updatedAt)
            reload()
        }
    }

    // MARK: Notices

    func show(_ text: String, undo: (@MainActor () -> Void)? = nil) {
        let next = Notice(text: text, undo: undo)
        notice = next
        Task {
            try? await Task.sleep(for: .seconds(undo == nil ? 2.5 : 5))
            if notice == next { notice = nil }
        }
    }

    func hideNotice() { notice = nil }
}
