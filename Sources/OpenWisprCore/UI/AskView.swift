import OpenWisprKit
import SwiftUI

/// The Ask page: questions about all meetings.
public struct AskView: View {
    @ObservedObject private var model: AppModel
    @ObservedObject private var chat: ChatController
    private let actions: AppActions
    @State private var messages: [ChatMessage] = []
    @State private var isConfirmingDelete = false
    @EnvironmentObject private var landscape: LandscapeState

    public init(model: AppModel, actions: AppActions) {
        self.model = model
        self.chat = model.chat
        self.actions = actions
    }

    public var body: some View {
        content
            .navigationTitle("Ask")
            .toolbar {
                WindowTools {
                    ToolGroup {
                        Button("Delete", systemImage: "trash", role: .destructive) { isConfirmingDelete = true }
                            .help("Delete conversation")
                            .accessibilityLabel("Delete conversation")
                            .disabled(messages.isEmpty)
                    }
                    .buttonStyle(ToolIconStyle())
                }
            }
            .confirmationDialog("Delete this conversation?", isPresented: $isConfirmingDelete) {
                Button("Delete Conversation", role: .destructive) { chat.delete(meetingID: nil) }
            } message: {
                Text("Your questions and the answers are removed from this Mac. Your meetings stay.")
            }
            .onAppear {
                landscape.start = 0
                landscape.show(VoiceMap(dictations: model.dictations))
            }
            .onChange(of: chat.revision, initial: true) { _, _ in messages = chat.messages(meetingID: nil) }
    }

    @ViewBuilder
    private var content: some View {
        if model.meetings.isEmpty, messages.isEmpty {
            EmptyStateView(
                page: "Ask",
                title: "No meetings yet",
                message: "Record a meeting, then ask what was said, decided or promised.",
                actionTitle: "Record Meeting",
                action: actions.startRecording
            )
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        LandscapeSpace(state: landscape, height: 136)
                        Text("Ask").pageTitle().accessibilityAddTraits(.isHeader).rise(0)
                        ChatThread(model: model, chat: chat, actions: actions, meetingID: nil, messages: messages, examples: examples) {
                            model.requestedPassage = $0
                            model.selectedSection = .meetings
                        }
                        .padding(.top, 20)
                        .rise(1)
                        Color.clear.frame(height: 1).id(ChatThread.end)
                    }
                    .frame(maxWidth: 720, alignment: .leading)
                    .padding([.horizontal, .bottom], GlassDesign.pageMargin)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .fadesUnderToolbar()
                .chatScrollsToEnd(proxy, chat: chat, messages: messages)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ChatField(chat: chat, meetingID: nil)
                    .frame(maxWidth: 720)
                    .padding(.horizontal, GlassDesign.pageMargin)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var examples: [String] {
        ["What was my last meeting about?", "What did we decide last week?", "What are my action items?"]
    }
}

/// The questions and answers of one conversation, and where the latest one stands.
struct ChatThread: View {
    static let end = "chat-end"

    @ObservedObject var model: AppModel
    @ObservedObject var chat: ChatController
    let actions: AppActions
    let meetingID: String?
    let messages: [ChatMessage]
    let examples: [String]
    let openSource: (Passage) -> Void
    @State private var hasModel = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if messages.isEmpty {
                emptyState
            } else {
                ForEach(messages) { message in
                    switch message.role {
                    case .question: question(message.text)
                    case .answer: answer(message)
                    }
                }
            }
            status
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { hasModel = chat.modelAccess() != nil }
        .onChange(of: model.onboardingPresented) { _, _ in hasModel = chat.modelAccess() != nil }
        .onChange(of: messages.last?.id) { old, _ in
            // Never speaks while the microphone is open.
            guard old != nil, let last = messages.last, last.role == .answer, !model.isMicrophoneInUse else { return }
            AccessibilityAnnouncer.post(last.text)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if hasModel {
            VStack(alignment: .leading, spacing: 8) {
                Text(meetingID == nil ? "Ask about anything that was said in your meetings." : "Ask about anything that was said in this meeting.")
                    .font(.system(size: 14))
                    .foregroundStyle(EditorialPaper.textSecondary)
                ForEach(examples, id: \.self) { example in
                    PaperButton(example) { chat.ask(example, meetingID: meetingID) }
                        .disabled(chat.isBusy)
                }
            }
        } else {
            setupNotice
        }
    }

    private var setupNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Answers need the Full download. Get it in Setup & Permissions.")
                .font(.system(size: 14))
                .foregroundStyle(EditorialPaper.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            PaperButton("Open Setup", action: actions.openOnboarding)
        }
    }

    private func question(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(EditorialPaper.textPrimary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(EditorialPaper.brandTeal.opacity(0.16), in: .rect(cornerRadius: GlassDesign.paneRadius))
            .padding(.leading, 60)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityLabel("Your question: \(text)")
    }

    private func answer(_ message: ChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(message.text)
                .font(.system(size: 15))
                .lineSpacing(3)
                .foregroundStyle(EditorialPaper.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !message.sources.isEmpty {
                Hairline()
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(message.sources.enumerated()), id: \.offset) { index, source in
                        sourceRow(source, number: index + 1)
                    }
                }
            }
        }
        .padding(20)
        .pane()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Answer")
    }

    private func sourceRow(_ source: Passage, number: Int) -> some View {
        var parts = [DurationFormatter.meetingTimestamp(source.meetingStartedAt)]
        parts += source.isSummary ? ["Summary"] : [DurationFormatter.clock(source.startMs), source.speaker]
        let details = parts.joined(separator: " · ")
        let title = Text(source.meetingTitle)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(EditorialPaper.textPrimary)
            .lineLimit(1)
        let subtitle = Text(details)
            .font(.system(size: 12))
            .monospacedDigit()
            .foregroundStyle(EditorialPaper.textSecondary)
            .lineLimit(1)
        return Button { openSource(source) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(number)")
                    .font(EditorialPaper.timestamp)
                    .foregroundStyle(EditorialPaper.brandTeal)
                    .frame(minWidth: 16, alignment: .leading)
                // Two lines where one would cut the title short.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) { title; subtitle }
                    VStack(alignment: .leading, spacing: 1) { title; subtitle }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open this part of the meeting")
        .accessibilityLabel("Source \(number): \(source.meetingTitle), \(details)")
        .accessibilityHint("Opens the meeting")
    }

    @ViewBuilder
    private var status: some View {
        if let problem = chat.problem(meetingID: meetingID) {
            Text(problem)
                .font(EditorialPaper.body)
                .foregroundStyle(EditorialPaper.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        switch chat.phase(meetingID: meetingID) {
        case .loadingModel: progress("Loading the model")
        case .answering: progress("Answering")
        case .stopped: retry("Stopped")
        case let .failed(reason): retry("Couldn’t answer: \(reason)")
        case .needsModel:
            // The download may have finished since the question was asked.
            if hasModel { retry("The model is ready") } else { setupNotice }
        case nil: EmptyView()
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text).font(EditorialPaper.body).foregroundStyle(EditorialPaper.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func retry(_ text: String) -> some View {
        HStack(spacing: 10) {
            Text(text)
                .font(EditorialPaper.body)
                .foregroundStyle(EditorialPaper.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            PaperButton("Try Again", systemImage: "arrow.clockwise") { chat.answerLast(meetingID: meetingID) }
                .disabled(chat.isBusy)
        }
    }
}

/// The glass capsule to type a question in.
struct ChatField: View {
    @ObservedObject var chat: ChatController
    let meetingID: String?
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    private var isAnswering: Bool {
        switch chat.phase(meetingID: meetingID) {
        case .loadingModel, .answering: true
        default: false
        }
    }

    private var prompt: String { meetingID == nil ? "Ask about your meetings" : "Ask about this meeting" }
    private var canSend: Bool { !chat.isBusy && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(spacing: 8) {
            TextField("", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundStyle(EditorialPaper.textPrimary)
                .readablePrompt(prompt, isVisible: draft.isEmpty, font: .system(size: 15))
                .focused($isFocused)
                .onSubmit(send)
                .onChange(of: draft) { _, text in
                    if text.count > NotesAnswerer.maxQuestionLength { draft = String(text.prefix(NotesAnswerer.maxQuestionLength)) }
                }
                .onExitCommand { if isAnswering { chat.stop() } }
                .accessibilityLabel(prompt)
            Group {
                if isAnswering {
                    Button("Stop", systemImage: "stop.circle.fill") { chat.stop() }
                        .help("Stop answering")
                } else {
                    Button("Send", systemImage: "arrow.up.circle.fill", action: send)
                        .help(chat.isBusy ? "Another question is being answered" : "Send")
                        .disabled(!canSend)
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .font(.system(size: 24))
            .foregroundStyle(isAnswering || canSend ? EditorialPaper.brandTeal : EditorialPaper.textMuted)
        }
        .padding(.leading, 18)
        .padding(.trailing, 6)
        .frame(height: 40)
        .glassCapsuleChrome()
        .contentShape(Capsule())
        .onTapGesture { isFocused = true }
        .onAppear { DispatchQueue.main.async { isFocused = true } }
    }

    private func send() {
        guard canSend, chat.ask(draft, meetingID: meetingID) else { return }
        draft = ""
    }
}

extension View {
    /// Keeps the newest question or answer in view.
    @MainActor
    func chatScrollsToEnd(_ proxy: ScrollViewProxy, chat: ChatController, messages: [ChatMessage]) -> some View {
        onChange(of: messages.count) { _, _ in proxy.scrollTo(ChatThread.end, anchor: .bottom) }
            .onChange(of: chat.state) { _, _ in proxy.scrollTo(ChatThread.end, anchor: .bottom) }
    }
}
