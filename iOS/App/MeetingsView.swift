import OpenWisprKit
import SwiftUI

struct MeetingsView: View {
    @Bindable var model: AppModel
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        let open = model.meetings.first { $0.id == model.openMeeting }
        if width == .regular {
            // The two halves never show the same meeting.
            if model.showsRecording {
                HStack(spacing: 0) {
                    RecordingView(model: model).frame(maxWidth: .infinity)
                    if !model.meetings.isEmpty { MeetingList(model: model, isWide: true).frame(maxWidth: .infinity) }
                }
            } else if let open {
                MeetingPage(model: model, meeting: open, form: .spread).id(open.id)
            } else if let newest = model.meetings.first {
                if model.meetings.count == 1 {
                    MeetingPage(model: model, meeting: newest, form: .spread).id(newest.id)
                } else {
                    HStack(spacing: 0) {
                        MeetingPage(model: model, meeting: newest, form: .beside).id(newest.id).frame(maxWidth: .infinity)
                        MeetingList(model: model, isWide: true, beside: newest.id).frame(maxWidth: .infinity)
                    }
                }
            } else {
                MeetingList(model: model, isWide: true)
            }
        } else if let open {
            MeetingPage(model: model, meeting: open, form: .single).id(open.id)
        } else {
            MeetingList(model: model, isWide: false)
        }
    }
}

struct MeetingList: View {
    @Bindable var model: AppModel
    let isWide: Bool
    /// The meeting that is already shown next to the list.
    var beside: String?
    @State private var searching = false
    @FocusState private var focused: Bool

    private var hits: [MeetingSearchHit] {
        (try? MeetingSearchService(database: model.database).search(query: model.search).hits) ?? []
    }

    private var isSearching: Bool { searching || !model.search.isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if isSearching { field.padding(.top, 12) }
                if model.meetings.isEmpty {
                    EmptyNote(title: "No meetings yet", detail: "Record people in the room, or a call playing on another device.").padding(.top, 16)
                } else if !model.search.isEmpty {
                    results.padding(.top, 16)
                } else if isWide || isSearching {
                    rows(model.meetings.filter { $0.id != beside || isSearching }).padding(.top, 16)
                } else if let newest = model.meetings.first {
                    Button { open(newest) } label: { MeetingHeading(meeting: newest, map: map(newest)) }
                        .buttonStyle(.plain)
                        .padding(.top, LandscapeStage.titleSpace - 44)
                        .padding(.bottom, 18)
                        .rise(0)
                    if let progress = model.progress[newest.id] {
                        PreparingNote(model: model, meeting: newest, progress: progress).padding(.bottom, 12)
                    }
                    rows(Array(model.meetings.dropFirst()))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, isWide ? 32 : 20)
            .padding(.bottom, 24)
        }
        .moves(model.stage, "Meetings")
        .fadesAtTop()
        .onChange(of: model.revision, initial: true) { if !isWide { model.stage.show(model.meetings.first.map(map) ?? VoiceMap()) } }
    }

    private var isTitleLarge: Bool { isWide || isSearching || model.meetings.isEmpty }

    private var header: some View {
        HStack {
            Text(beside == nil || isSearching ? "Meetings" : "Earlier Meetings").font(beside != nil ? .title2.bold() : isTitleLarge ? .largeTitle.bold() : .title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
            if !model.meetings.isEmpty, !isSearching {
                IconButton(name: "Search meetings", icon: "magnifyingglass") {
                    withAnimation(.spring(duration: 0.4)) { searching = true }
                    focused = true
                }
                .glassEffect(.regular.interactive(), in: .circle)
            }
        }
        .frame(minHeight: 44)
        .padding(.top, model.meetings.isEmpty ? LandscapeStage.titleSpace : isWide ? LandscapeStage.titleSpace : 0)
    }

    /// Starts shortly before the first match, so it is always in the two lines that fit.
    static func excerpt(_ line: String, _ search: String) -> String {
        guard let word = search.split(whereSeparator: \.isWhitespace).first,
              let match = line.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]),
              line.distance(from: line.startIndex, to: match.lowerBound) > 50 else { return line }
        let near = line.index(match.lowerBound, offsetBy: -35)
        let start = line[near...].firstIndex(of: " ").map(line.index(after:)) ?? near
        return "…" + line[min(start, match.lowerBound)...]
    }

    /// The words that were searched for, in the accent colour.
    static func marked(_ line: String, _ search: String) -> AttributedString {
        var text = AttributedString(line)
        for word in search.split(whereSeparator: \.isWhitespace) {
            var from = text.startIndex
            while let found = text[from...].range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) {
                text[found].foregroundColor = Theme.accent
                text[found].font = .subheadline.bold()
                from = found.upperBound
            }
        }
        return text
    }

    private func open(_ meeting: Meeting) {
        focused = false
        withAnimation(.smooth(duration: 0.45)) { model.openMeeting = meeting.id }
    }

    private var field: some View {
        HStack {
            TextField("Search", text: $model.search).focused($focused).submitLabel(.search).frame(minHeight: 48).padding(.horizontal, 16)
                .glassEffect(.regular, in: .capsule)
            IconButton(name: "Close search", icon: "xmark") {
                model.search = ""
                withAnimation(.spring(duration: 0.4)) { searching = false }
            }
            .glassEffect(.regular.interactive(), in: .circle)
        }
    }

    @ViewBuilder private var results: some View {
        let hits = hits
        if hits.isEmpty {
            EmptyNote(title: "Nothing found", detail: "No meeting contains “\(model.search)”.")
            Button("Clear Search") { model.search = "" }.buttonStyle(GlassButtonStyle()).padding(.top, 12)
        }
        VStack(spacing: 12) { ForEach(hits, id: \.meeting.id) { hit in row(hit.meeting, line: hit.matchedTurnText ?? hit.snippet) } }
    }

    private func rows(_ meetings: [Meeting]) -> some View {
        LazyVStack(spacing: 12) {
            ForEach(Array(meetings.enumerated()), id: \.element.id) { index, meeting in row(meeting, line: nil).rise(index + 1) }
        }
    }

    private func row(_ meeting: Meeting, line: String?) -> some View {
        Button { open(meeting) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(meeting.title).font(.headline)
                Text(meeting.when).font(.subheadline).foregroundStyle(Theme.secondary)
                if let line { Text(Self.marked(Self.excerpt(line, model.search), model.search)).font(.subheadline).lineLimit(2) }
                if let progress = model.progress[meeting.id] {
                    PreparingLine(progress: progress, isRecovered: model.recovered.contains(meeting.id))
                } else {
                    VoiceLine(map: map(meeting))
                }
            }
            .multilineTextAlignment(.leading)
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .pane()
            .contentShape(.rect(cornerRadius: Pane.radius))
        }
        .buttonStyle(.plain)
    }

    private func map(_ meeting: Meeting) -> VoiceMap { (try? model.database.voiceMap(meetingID: meeting.id)) ?? VoiceMap() }
}

extension Meeting {
    var when: String {
        let date = startedAt.asDate
        let day = Calendar.current.isDateInToday(date) ? "Today \(date.formatted(date: .omitted, time: .shortened))"
            : Calendar.current.isDateInYesterday(date) ? "Yesterday"
            : date.formatted(.dateTime.weekday(.wide).day().month())
        return [day, durationMs.map { $0 < 60_000 ? "\($0 / 1000)s" : DurationFormatter.shortDuration($0) }].compactMap(\.self).joined(separator: " · ")
    }
}

struct MeetingHeading: View {
    let meeting: Meeting
    let map: VoiceMap
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(meeting.title).font(.largeTitle.bold()).multilineTextAlignment(.leading)
            Text(meeting.when).font(.subheadline).foregroundStyle(Theme.secondary)
            HStack(spacing: 14) {
                ForEach(map.people.prefix(4), id: \.self) { person in
                    HStack(spacing: 6) {
                        Circle().fill(Theme.voice(map.person(named: person) ?? 0, scheme)).frame(width: 9, height: 9)
                        Text(person).font(.subheadline.weight(.semibold)).lineLimit(1)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }
}

/// What is happening to a meeting that has no transcript yet, for a row.
struct PreparingLine: View {
    let progress: MeetingProgress
    let isRecovered: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(progress.isDamaged ? "This recording cannot be read" : progress.hasFailed ? "The transcript could not be made" : isRecovered ? "Recording recovered" : "Preparing transcript")
                .font(.subheadline.weight(.semibold))
            if !progress.hasFailed { DownloadBar(part: progress.fraction) }
        }
    }
}

struct PreparingNote: View {
    let model: AppModel
    let meeting: Meeting
    let progress: MeetingProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PreparingLine(progress: progress, isRecovered: model.recovered.contains(meeting.id))
            Text(detail).font(.subheadline).foregroundStyle(Theme.secondary)
            if progress.hasFailed, !progress.isDamaged { Button("Try Again") { model.tryAgain(meeting) }.buttonStyle(GlassButtonStyle(isMain: true)) }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pane()
    }

    private var detail: String {
        if progress.isDamaged { return "The audio is empty or damaged. Your other meetings are not affected." }
        if progress.hasFailed { return "The audio is saved on this iPhone." }
        return "You can leave the app or lock your iPhone."
    }
}

struct MeetingPage: View {
    @Bindable var model: AppModel
    let meeting: Meeting
    /// One column on a phone, half of an open iPhone Duo, or all of it with summary and transcript side by side.
    enum Form { case single, beside, spread }
    let form: Form
    @State private var showsTranscript = false
    @State private var turns: [Turn] = []
    @Namespace private var namespace
    @State private var map = VoiceMap()
    @State private var sheet: Sheet?
    @State private var title: String?
    @State private var hasOpened = false
    @FocusState private var editsTitle: Bool
    @Environment(\.colorScheme) private var scheme

    enum Sheet: Identifiable {
        case share, delete, speaker(String)
        var id: String { switch self { case .share: "share"; case .delete: "delete"; case let .speaker(name): name } }
    }

    private var spoken: [Turn] { turns.filter { !$0.text.isEmpty } }
    private var hasWords: Bool { spoken.contains { $0.channelValue != .pause } }
    private var firstMatch: Turn? {
        let word = model.search.trimmingCharacters(in: .whitespaces)
        return word.isEmpty ? nil : spoken.first { $0.text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    private var summary: MeetingSummary? {
        meeting.summaryJSON.flatMap { try? JSONDecoder().decode(MeetingSummary.self, from: Data($0.utf8)) }
    }

    var body: some View {
        ScrollViewReader { reader in
        HStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    heading.padding(.top, LandscapeStage.titleSpace).rise(0)
                    if let progress = model.progress[meeting.id] {
                        PreparingNote(model: model, meeting: meeting, progress: progress).padding(.top, 18).rise(1)
                        if hasWords, form != .spread { transcript.padding(.top, 12).rise(2) }
                    } else if !hasWords {
                        EmptyNote(title: "No words were heard", detail: "The recording is saved. You can still share its audio.").padding(.top, 18)
                    } else if form == .spread {
                        VStack(alignment: .leading, spacing: 0) { summaryText }.padding(.top, 18).rise(1)
                    } else {
                        HStack(spacing: 0) { choice("Summary", false); choice("Transcript", true) }
                            .padding(4)
                            .glassEffect(.regular, in: .capsule)
                            .padding(.vertical, 18)
                            .rise(1)
                        VStack(alignment: .leading, spacing: 0) { if showsTranscript { transcript } else { summaryText } }
                            .rise(2)
                    }
                }
                .padding(.horizontal, form == .single ? 20 : 32)
                .padding(.bottom, 40)
            }
            .moves(model.stage, "Meeting")
            .fadesAtTop()
            .frame(maxWidth: .infinity)
            if form == .spread, hasWords {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Transcript").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                            .frame(minHeight: 44).padding(.top, LandscapeStage.titleSpace).padding(.bottom, 16)
                        transcript
                    }
                    .padding(.horizontal, 32)
                    .padding(.bottom, 40)
                }
                .fadesAtTop()
                .frame(maxWidth: .infinity)
                .rise(2)
            }
        }
        .overlay(alignment: .topLeading) {
            if form != .beside, model.openMeeting != nil {
                IconButton(name: "Back to meetings", icon: "chevron.backward") { withAnimation(.smooth(duration: 0.45)) { model.openMeeting = nil } }
                    .glassEffect(.regular.interactive(), in: .circle)
                    .padding(.horizontal, 20)
            }
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 0) {
                IconButton(name: "Share", icon: "square.and.arrow.up") { sheet = .share }
                IconButton(name: "Delete meeting", icon: "trash") { sheet = .delete }
            }
            .glassEffect(.regular.interactive(), in: .capsule)
            .padding(.horizontal, 20)
        }
        .sheet(item: $sheet) { item in
            switch item {
            case .share: ShareSheet(model: model, meeting: meeting, hasNotes: hasWords)
            case .delete: DeleteSheet(model: model, meeting: meeting)
            case let .speaker(name): SpeakerSheet(model: model, meeting: meeting, speaker: name, words: spoken.first { $0.speakerName == name }?.text ?? "")
            }
        }
        .onChange(of: turns) {
            guard let firstMatch else { return }
            showsTranscript = true
            Task { withAnimation { reader.scrollTo(firstMatch.id, anchor: .center) } }
        }
        }
        .task(id: model.revision) {
            turns = (try? model.database.turns(meetingID: meeting.id)) ?? []
            map = (try? model.database.voiceMap(meetingID: meeting.id)) ?? VoiceMap()
            model.stage.show(map)
            if summary == nil, !hasOpened { showsTranscript = true }
            hasOpened = true
        }
        .onChange(of: model.progress[meeting.id]?.done) { turns = (try? model.database.turns(meetingID: meeting.id)) ?? [] }
    }

    /// The title is edited where it stands.
    private var heading: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Title", text: Binding { title ?? meeting.title } set: { title = $0.replacing("\n", with: "") }, axis: .vertical)
                .font(.largeTitle.bold()).focused($editsTitle).submitLabel(.done)
                .onSubmit { editsTitle = false }
                .onChange(of: title) { if let title, title.count > 120 { self.title = String(title.prefix(120)) } }
                .onChange(of: editsTitle) { _, edits in
                    guard !edits, let new = title else { return }
                    title = nil
                    model.rename(meeting, to: new)
                }
            Text(meeting.when).font(.subheadline).foregroundStyle(Theme.secondary)
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    ForEach(map.people, id: \.self) { person in
                        Button { sheet = .speaker(person) } label: {
                            HStack(spacing: 6) {
                                Circle().fill(Theme.voice(map.person(named: person) ?? 0, scheme)).frame(width: 9, height: 9)
                                Text(person).font(.subheadline.weight(.semibold)).lineLimit(1)
                            }
                            .frame(minHeight: 44).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Changes the name")
                    }
                }
            }
            .scrollIndicators(.hidden)
            .frame(height: map.people.isEmpty ? 0 : 20)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func choice(_ title: String, _ isTranscript: Bool) -> some View {
        let isOn = showsTranscript == isTranscript
        return Button { withAnimation(.spring(duration: 0.35, bounce: 0.2)) { showsTranscript = isTranscript } } label: {
            Text(title).font(.subheadline.weight(.semibold)).padding(.horizontal, 20).frame(minHeight: 40)
                .foregroundStyle(isOn ? Theme.accent : Theme.text)
                .background { if isOn { Capsule().fill(Theme.accent.opacity(0.16)).matchedGeometryEffect(id: "choice", in: namespace) } }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    @ViewBuilder private var summaryText: some View {
        if let summary, !summary.isEmpty {
            VStack(spacing: 12) {
                section("Key Topics", summary.topics)
                section("Decisions", summary.decisions)
                section("Action Items", summary.actions)
            }
            Text(SummarySource.credit(for: meeting.summarySource)).font(.footnote).foregroundStyle(Theme.muted).padding(.horizontal, 20).padding(.top, 12)
        } else if model.summarizing.contains(meeting.id) {
            HStack(spacing: 12) { ProgressView(); Text("Writing the summary") }.padding(20).frame(maxWidth: .infinity, alignment: .leading).pane()
        } else if (meeting.durationMs ?? 0) < AppleSummarizer.shortestMeetingMs {
            EmptyNote(title: "No summary", detail: "Meetings shorter than 30 seconds get a transcript only.")
        } else if let obstacle = AppleSummarizer.obstacle(turns) {
            EmptyNote(title: "No summary", detail: obstacle)
        } else {
            EmptyNote(title: "No summary", detail: "The transcript has everything that was said.")
            Button("Write Summary") { Task { await model.summarize(meeting.id) } }.buttonStyle(GlassButtonStyle(isMain: true)).padding(.top, 12)
        }
    }

    @ViewBuilder private func section(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent).accessibilityAddTraits(.isHeader)
                ForEach(items, id: \.self) { Text($0) }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .pane()
        }
    }

    private var transcript: some View {
        LazyVStack(alignment: .leading, spacing: 4) { ForEach(spoken) { turn in
            if turn.channelValue == .pause {
                Text(turn.text).font(.subheadline).foregroundStyle(Theme.muted).padding(.vertical, 8).frame(maxWidth: .infinity)
            } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Button(turn.speakerName) { sheet = .speaker(turn.speakerName) }.buttonStyle(.plain).font(.headline)
                    Text(DurationFormatter.clock(turn.startMs)).font(.subheadline).foregroundStyle(Theme.muted).monospacedDigit()
                }
                Text(model.search.isEmpty ? AttributedString(turn.text) : MeetingList.marked(turn.text, model.search))
            }
            .padding(.leading, 14)
            .overlay(alignment: .leading) {
                Capsule().fill(Theme.voice(map.person(named: turn.speakerName) ?? 0, scheme)).frame(width: 3)
            }
            .padding(.vertical, 8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(turn.speakerName), \(DurationFormatter.clock(turn.startMs)). \(turn.text)")
            .accessibilityAction(named: "Change name") { sheet = .speaker(turn.speakerName) }
            }
        } }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pane()
    }
}
