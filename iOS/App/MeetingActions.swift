import AVFoundation
import BackgroundTasks
import OpenWisprKit
import SwiftUI

extension AppModel {
    nonisolated static let preparingTask = "com.openwispr.ios.transcript"

    // MARK: Recording

    func record() async {
        if recorder.isActive { return withAnimation(.smooth(duration: 0.5)) { showsRecording = true } }
        guard models.state == .ready else { return show("Finish setup first. Speech recognition is not on this iPhone yet.") }
        microphone.setMeeting(true)
        do {
            try await recorder.start()
            withAnimation(.smooth(duration: 0.5)) { showsRecording = true }
        } catch {
            microphone.setMeeting(false)
            show(error.localizedDescription)
        }
        reload()
    }

    func recordingStopped(_ id: String, _ reason: String?) {
        microphone.setMeeting(false)
        withAnimation(.smooth(duration: 0.5)) {
            showsRecording = false
            tab = .meetings
            openMeeting = id
        }
        reload()
        if let reason {
            show(reason)
            if !isInFront { MeetingRecorder.notify("Recording stopped", "Storage is almost full. Everything until then is saved.", id: id) }
        }
        askForTimeInBackground()
        prepareTranscripts()
    }

    // MARK: Transcripts

    /// Meetings the app was recording when it ended, then every meeting without a finished transcript.
    func recoverMeetings() {
        for shared in (try? FileManager.default.contentsOfDirectory(at: .temporaryDirectory, includingPropertiesForKeys: nil)) ?? [] where ["md", "m4a"].contains(shared.pathExtension) {
            try? FileManager.default.removeItem(at: shared) // Copies made for sharing.
        }
        for var meeting in (try? database.allMeetings()) ?? [] {
            // iOS moves the app's folder when it updates, so the saved path is always made again.
            let folder = MeetingProgress.folder(meeting.id).path
            if meeting.audioDir != nil, meeting.audioDir != folder {
                meeting.audioDir = folder
                try? database.updateMeeting(meeting)
            }
            guard meeting.statusValue == .recording || meeting.statusValue == .interrupted else { continue }
            let ms = AudioChunkStore.chunkFiles(in: MeetingProgress.folder(meeting.id), channel: .remote).reduce(Int64(0)) { sum, file in
                sum + Int64(((try? CAFWriter.readSamples(from: file))?.count ?? 0) / 16)
            }
            try? database.setMeetingStatus(id: meeting.id, status: .finalizing, endedAt: meeting.startedAt + ms)
            recovered.insert(meeting.id)
        }
        progress = Dictionary(uniqueKeysWithValues: ((try? database.meetings(withStatus: .finalizing)) ?? []).map { ($0.id, MeetingProgress.load($0.id)) })
    }

    func prepareTranscripts() {
        guard preparing == nil, models.state == .ready, !recorder.isActive else { return }
        preparing = Task {
            while let next = (try? database.meetings(withStatus: .finalizing))?.first(where: { !MeetingProgress.load($0.id).hasFailed }), !Task.isCancelled {
                await prepare(next)
            }
            preparing = nil
        }
    }

    private func prepare(_ meeting: Meeting) async {
        let id = meeting.id, database = database
        progress[id] = MeetingProgress.load(id)
        await Task.detached { VoiceLevels.save(meetingID: id, database: database) }.value
        let isDone = await processor.process(id)
        await diarizer.unload()
        // It was deleted meanwhile.
        guard (try? database.meeting(id: id)) != nil else { return }
        guard isDone else {
            progress[id] = MeetingProgress.load(id)
            return reload()
        }
        try? database.setMeetingStatus(id: id, status: .completed, endedAt: meeting.endedAt)
        progress[id] = nil
        reload()
        await summarize(id)
        if !isInFront { MeetingRecorder.notify("Your transcript is ready", "Open OpenWispr to read it.", id: id) }
    }

    func summarize(_ id: String) async {
        guard let meeting = try? database.meeting(id: id), (meeting.durationMs ?? 0) >= AppleSummarizer.shortestMeetingMs,
              let turns = try? database.turns(meetingID: id), turns.contains(where: { !$0.text.isEmpty && $0.channelValue != .pause }),
              AppleSummarizer.obstacle(turns) == nil, summarizing.insert(id).inserted else { return }
        defer { summarizing.remove(id) }
        do {
            let summary = try await AppleSummarizer.summarize(turns)
            try database.setSummary(meetingID: id, summary: summary, source: .appleOnDevice)
            reload()
        } catch {
            if isInFront { show("The summary could not be written. Try again later.") }
        }
    }

    func tryAgain(_ meeting: Meeting) {
        var next = MeetingProgress.load(meeting.id)
        next.failures = 0
        next.save(meeting.id)
        progress[meeting.id] = next
        prepareTranscripts()
    }

    // MARK: Time in the background

    /// iOS shows its own progress and lets the work go on after the person leaves the app.
    private func askForTimeInBackground() {
        let request = BGContinuedProcessingTaskRequest(identifier: Self.preparingTask + ".now", title: "Preparing transcript", subtitle: "You can keep using your iPhone")
        request.strategy = .fail
        try? BGTaskScheduler.shared.submit(request)
        askForTimeLater()
    }

    func askForTimeLater() {
        guard !progress.values.allSatisfy(\.hasFailed) || recorder.isActive || preparing != nil else { return }
        let later = BGProcessingTaskRequest(identifier: Self.preparingTask)
        later.requiresExternalPower = false
        try? BGTaskScheduler.shared.submit(later)
    }

    func registerBackgroundWork() {
        for name in [Self.preparingTask, Self.preparingTask + ".now"] {
            BGTaskScheduler.shared.register(forTaskWithIdentifier: name, using: .main) { task in
                nonisolated(unsafe) let task = task
                MainActor.assumeIsolated { self.workInBackground(task) }
            }
        }
    }

    private func workInBackground(_ task: BGTask) {
        prepareTranscripts()
        let work = preparing
        task.expirationHandler = { work?.cancel() }
        Task {
            while preparing != nil {
                if let task = task as? BGContinuedProcessingTask, let part = progress.values.filter({ !$0.hasFailed }).map(\.fraction).max() {
                    task.progress.totalUnitCount = 100
                    task.progress.completedUnitCount = Int64(part * 100)
                }
                try? await Task.sleep(for: .seconds(1))
            }
            task.setTaskCompleted(success: work?.isCancelled != true)
        }
    }

    // MARK: Changing a meeting

    func rename(_ meeting: Meeting, to title: String) {
        let title = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        guard !title.isEmpty, var next = try? database.meeting(id: meeting.id), next.title != title else { return }
        next.title = title
        try? database.updateMeeting(next)
        reload()
    }

    /// The same name for two speakers makes them one. The voice is remembered on this iPhone only.
    func name(_ speaker: String, _ name: String, in meeting: Meeting) {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard !name.isEmpty, name != speaker else { return }
        var saved = MeetingProgress.load(meeting.id)
        let voice = saved.voices.removeValue(forKey: speaker)
        _ = try? SpeakerIdentificationService.renameSpeaker(
            meetingID: meeting.id, from: speaker, to: name, rememberVoice: voice != nil, embedding: voice, database: database
        )
        if let voice {
            if saved.voices[name] == nil { saved.voices[name] = voice }
            saved.save(meeting.id)
        }
        reload()
    }

    func delete(_ meeting: Meeting) {
        try? database.deleteMeeting(id: meeting.id, audioRootDirectory: MeetingProgress.folder("x").deletingLastPathComponent())
        try? FileManager.default.removeItem(at: MeetingProgress.folder(meeting.id))
        progress[meeting.id] = nil
        withAnimation(.smooth(duration: 0.45)) { openMeeting = nil }
        reload()
        show("Meeting deleted")
    }

    // MARK: Audio

    nonisolated static func audioFiles(_ id: String) -> [URL] { AudioChunkStore.chunkFiles(in: MeetingProgress.folder(id), channel: .remote) }

    nonisolated static func audioSize(_ ids: [String]) -> Int64 {
        ids.flatMap(audioFiles).reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// Only audio that already has a transcript is ever deleted here.
    func deleteAudio(olderThan days: Int = 0) {
        let limit = Date.now.addingTimeInterval(-Double(days) * 86_400)
        for meeting in meetings where meeting.statusValue == .completed && meeting.startedAt.asDate < limit {
            let files = Self.audioFiles(meeting.id)
            guard !files.isEmpty else { continue }
            files.forEach { try? FileManager.default.removeItem(at: $0) }
            try? database.markAudioDeleted(meetingID: meeting.id)
        }
        reload()
    }

    nonisolated static func shareName(_ title: String) -> String {
        String(title.components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|").union(.newlines)).joined(separator: "-").prefix(80))
    }

    func notesFile(_ meeting: Meeting) -> URL? {
        let url = URL.temporaryDirectory.appending(path: Self.shareName(meeting.title) + ".md")
        return try? MeetingExportService(database: database).exportMarkdown(meetingID: meeting.id, to: url)
    }

    /// One small file made from the short ones the recorder writes.
    nonisolated static func audioFile(_ meeting: Meeting) async throws -> URL {
        let url = URL.temporaryDirectory.appending(path: shareName(meeting.title) + ".m4a")
        try? FileManager.default.removeItem(at: url)
        let output = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: CAFWriter.sampleRate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000,
        ])
        for file in audioFiles(meeting.id) {
            guard let samples = try? CAFWriter.readSamples(from: file), !samples.isEmpty,
                  let buffer = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)) else { continue }
            samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            try output.write(from: buffer)
        }
        output.close()
        return url
    }
}
