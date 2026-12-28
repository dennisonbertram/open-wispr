import OpenWisprKit
import SwiftUI

struct MeetingsView: View {
    @Bindable var model: AppModel
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        if width == .regular {
            HStack(spacing: 0) {
                MeetingList(model: model, isWide: true).frame(maxWidth: .infinity)
                if let meeting = current {
                    MeetingPage(model: model, meeting: meeting, isWide: true).id(meeting.id).frame(maxWidth: .infinity)
                }
            }
        } else if let meeting = model.meetings.first(where: { $0.id == model.openMeeting }) {
            MeetingPage(model: model, meeting: meeting, isWide: false).id(meeting.id)
        } else {
            MeetingList(model: model, isWide: false)
        }
    }

    private var current: Meeting? {
        model.meetings.first { $0.id == model.openMeeting } ?? model.meetings.first
    }
}

private struct MeetingList: View {
    @Bindable var model: AppModel
    let isWide: Bool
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
                    rows(model.meetings).padding(.top, 16)
                } else if let newest = model.meetings.first {
                    Button { open(newest) } label: { MeetingHeading(meeting: newest, map: map(newest)) }
                        .buttonStyle(.plain)
                        .padding(.top, LandscapeStage.titleSpace - 44)
                        .padding(.bottom, 18)
                        .rise(0)
                    rows(Array(model.meetings.dropFirst()))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, isWide ? 32 : 20)
            .padding(.bottom, 24)
        }
        .moves(model.stage, "Meetings")
        .fadesAtTop()
        .onAppear { if !isWide { model.stage.show(model.meetings.first.map(map) ?? VoiceMap()) } }
    }

    private var isTitleLarge: Bool { isWide || isSearching || model.meetings.isEmpty }

    private var header: some View {
        HStack {
            Text("Meetings").font(isTitleLarge ? .largeTitle.bold() : .title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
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

    private func open(_ meeting: Meeting) { withAnimation(.smooth(duration: 0.45)) { model.openMeeting = meeting.id } }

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
                if let line { Text(line).font(.subheadline).lineLimit(2) }
                VoiceLine(map: map(meeting))
            }
            .multilineTextAlignment(.leading)
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { if isWide, isOpen(meeting) { RoundedRectangle(cornerRadius: Pane.radius, style: .continuous).fill(Theme.accent.opacity(0.16)) } }
            .pane()
            .contentShape(.rect(cornerRadius: Pane.radius))
        }
        .buttonStyle(.plain)
    }

    private func isOpen(_ meeting: Meeting) -> Bool { meeting.id == (model.openMeeting ?? model.meetings.first?.id) }
    private func map(_ meeting: Meeting) -> VoiceMap { (try? model.database.voiceMap(meetingID: meeting.id)) ?? VoiceMap() }
}

extension Meeting {
    var when: String {
        let date = startedAt.asDate
        let day = Calendar.current.isDateInToday(date) ? "Today \(date.formatted(date: .omitted, time: .shortened))"
            : Calendar.current.isDateInYesterday(date) ? "Yesterday"
            : date.formatted(.dateTime.weekday(.wide).day().month())
        return [day, durationMs.map(DurationFormatter.shortDuration)].compactMap(\.self).joined(separator: " · ")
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

struct MeetingPage: View {
    @Bindable var model: AppModel
    let meeting: Meeting
    let isWide: Bool
    @State private var showsTranscript = false
    @State private var turns: [Turn] = []
    @Namespace private var namespace
    @State private var map = VoiceMap()
    @Environment(\.colorScheme) private var scheme

    private var summary: MeetingSummary? {
        meeting.summaryJSON.flatMap { try? JSONDecoder().decode(MeetingSummary.self, from: Data($0.utf8)) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                MeetingHeading(meeting: meeting, map: map).padding(.top, LandscapeStage.titleSpace).rise(0)
                HStack(spacing: 0) { choice("Summary", false); choice("Transcript", true) }
                    .padding(4)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.vertical, 18)
                    .rise(1)
                VStack(alignment: .leading, spacing: 0) { if showsTranscript { transcript } else { summaryText } }
                    .rise(2)
            }
            .padding(.horizontal, isWide ? 32 : 20)
            .padding(.bottom, 40)
        }
        .moves(model.stage, "Meeting")
        .fadesAtTop()
        .overlay(alignment: .topLeading) {
            if !isWide {
                IconButton(name: "Back to meetings", icon: "chevron.backward") { withAnimation(.smooth(duration: 0.45)) { model.openMeeting = nil } }
                    .glassEffect(.regular.interactive(), in: .circle)
                    .padding(.horizontal, 20)
            }
        }
        .task(id: meeting) {
            turns = (try? model.database.turns(meetingID: meeting.id)) ?? []
            map = (try? model.database.voiceMap(meetingID: meeting.id)) ?? VoiceMap()
            model.stage.show(map)
            if summary == nil { showsTranscript = true }
        }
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
        } else {
            EmptyNote(title: "No summary", detail: "The transcript has everything that was said.")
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
        LazyVStack(alignment: .leading, spacing: 4) { ForEach(turns.filter { !$0.text.isEmpty }) { turn in
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(turn.speakerName).font(.headline)
                    Text(DurationFormatter.clock(turn.startMs)).font(.subheadline).foregroundStyle(Theme.muted).monospacedDigit()
                }
                Text(turn.text)
            }
            .padding(.leading, 14)
            .overlay(alignment: .leading) {
                Capsule().fill(Theme.voice(map.person(named: turn.speakerName) ?? 0, scheme)).frame(width: 3)
            }
            .padding(.vertical, 8)
            .accessibilityElement(children: .combine)
        } }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pane()
    }
}
