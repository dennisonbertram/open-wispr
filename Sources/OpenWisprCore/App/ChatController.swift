import Combine
import Foundation
import OpenWisprKit

/// What answers a question: the user's own provider where it already writes summaries, otherwise this Mac.
public struct ChatModelAccess: Sendable {
    public var generator: any LLMTextGenerating
    /// True while this Mac's model still has to load before it can answer.
    public var needsLoading: @Sendable () async -> Bool
    public var load: @Sendable () async throws -> Void

    public init(
        generator: any LLMTextGenerating,
        needsLoading: @escaping @Sendable () async -> Bool = { false },
        load: @escaping @Sendable () async throws -> Void = {}
    ) {
        self.generator = generator
        self.needsLoading = needsLoading
        self.load = load
    }
}

/// The conversations of the Ask page and of each meeting. One question is answered at a time.
@MainActor
public final class ChatController: ObservableObject {
    public enum Phase: Equatable, Sendable {
        case loadingModel
        case answering
        case stopped
        case failed(String)
        case needsModel
    }

    /// Where the latest question stands. `meetingID` is nil on the Ask page.
    public struct State: Equatable, Sendable {
        public var meetingID: String?
        public var phase: Phase
    }

    @Published public private(set) var state: State?
    /// A save or a deletion that did not work, and the conversation it happened in.
    @Published private var problem: (meetingID: String?, text: String)?
    /// Goes up whenever a conversation changes on disk.
    @Published public private(set) var revision = 0

    /// Nil when there is no model to ask.
    public var modelAccess: () -> ChatModelAccess? = { nil }
    private let database: DatabaseManager?
    private var task: Task<Void, Never>?

    public init(database: DatabaseManager?) {
        self.database = database
    }

    public var isBusy: Bool { state?.phase == .loadingModel || state?.phase == .answering }

    public func phase(meetingID: String?) -> Phase? {
        state.flatMap { $0.meetingID == meetingID ? $0.phase : nil }
    }

    public func problem(meetingID: String?) -> String? {
        problem.flatMap { $0.meetingID == meetingID ? $0.text : nil }
    }

    public func messages(meetingID: String?) -> [ChatMessage] {
        (try? database?.chatMessages(meetingID: meetingID)) ?? []
    }

    /// False when the question was not saved, so the field keeps it.
    @discardableResult
    public func ask(_ question: String, meetingID: String?) -> Bool {
        let question = String(question.trimmingCharacters(in: .whitespacesAndNewlines).prefix(NotesAnswerer.maxQuestionLength))
        guard !question.isEmpty, !isBusy, let database else { return false }
        do {
            try database.appendChatMessage(ChatMessage(meetingID: meetingID, role: .question, text: question))
        } catch {
            problem = (meetingID, "Couldn’t save your question")
            return false
        }
        problem = nil
        revision += 1
        answerLast(meetingID: meetingID)
        return true
    }

    /// Answers the newest question of a conversation. Also what Try Again does.
    public func answerLast(meetingID: String?) {
        guard !isBusy, let database else { return }
        let history = messages(meetingID: meetingID)
        guard let last = history.lastIndex(where: { $0.role == .question }) else { return }
        guard let access = modelAccess() else {
            state = State(meetingID: meetingID, phase: .needsModel)
            return
        }
        let question = history[last].text
        // The exchange before this question, for follow-ups.
        var previous: (question: String, answer: NotesAnswer)?
        if last >= 2, history[last - 1].role == .answer, history[last - 2].role == .question {
            previous = (history[last - 2].text, NotesAnswer(text: history[last - 1].text, sources: history[last - 1].sources,
                                                               meetingIDs: history[last - 1].meetingIDs))
        }
        state = State(meetingID: meetingID, phase: .answering)
        task = Task { [weak self, previous] in
            do {
                if await access.needsLoading() {
                    try Task.checkCancellation()
                    self?.set(.loadingModel, meetingID: meetingID)
                    try await access.load()
                }
                try Task.checkCancellation()
                self?.set(.answering, meetingID: meetingID)
                let answer = try await NotesAnswerer(database: database, generator: access.generator)
                    .answer(question, meetingID: meetingID, previous: previous)
                try Task.checkCancellation()
                try database.appendChatMessage(ChatMessage(meetingID: meetingID, role: .answer, text: answer.text, sources: answer.sources,
                                                           meetingIDs: answer.meetingIDs))
                self?.state = nil
                self?.revision += 1
            } catch {
                // Stopping and deleting already said what happens next.
                guard !Task.isCancelled else { return }
                self?.set(.failed(error.localizedDescription), meetingID: meetingID)
            }
        }
    }

    private func set(_ phase: Phase, meetingID: String?) {
        guard !Task.isCancelled else { return }
        state = State(meetingID: meetingID, phase: phase)
    }

    public func stop() {
        guard isBusy, let meetingID = state.map(\.meetingID) else { return }
        task?.cancel()
        state = State(meetingID: meetingID, phase: .stopped)
    }

    /// Stops and returns once nothing is left running, including a model load that had started.
    public func stopAndWait() async {
        stop()
        await task?.value
    }

    public func delete(meetingID: String?) {
        do {
            try database?.deleteConversation(meetingID: meetingID)
        } catch {
            problem = (meetingID, "Couldn’t delete the conversation")
            return
        }
        // The answer is saved on this actor, so it cannot slip in between the deletion and here.
        if state?.meetingID == meetingID {
            task?.cancel()
            state = nil
        }
        problem = nil
        revision += 1
    }

    /// A deleted meeting takes its answers with it.
    public func meetingWasDeleted(_ id: String) {
        if isBusy {
            // The answer being written may quote it.
            stop()
        }
        if state?.meetingID == id { state = nil }
        revision += 1
    }
}
