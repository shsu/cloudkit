import AVFoundation
import Observation
import Speech
import SwiftUI

/// Subtitles for one recording. The device makes them while the recording is open, and nothing saves them.
@Observable final class Subtitles {
    private var cues: [Cue] = []
    private var status: String?
    private var isMaking = false

    /// What to show at this time: a subtitle, or why there is none.
    func text(at seconds: Double) -> String {
        if let cue = cue(in: cues, at: seconds) { return cue.text }
        // Silence, in a part that is done.
        if isMaking, let last = cues.last, seconds < last.end { return "" }
        return status ?? ""
    }

    /// Ends early when the task is cancelled, for example because the recording closes.
    func make(for item: Item, language: String, model: VaultModel) async {
        (cues, status, isMaking) = ([], nil, false)
        guard !language.isEmpty else { return }
        (status, isMaking) = ("Making subtitles…", true)
        do {
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else {
                (status, isMaking) = ("Subtitles in this language aren’t available on this device.", false)
                return
            }
            let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
            if let download = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                status = "Downloading the language from Apple…"
                try await download.downloadAndInstall()
                status = "Making subtitles…"
            }
            try await model.withCopy(of: item) { try await listen(to: $0, with: transcriber) }
            if !Task.isCancelled { (status, isMaking) = (cues.isEmpty ? "No speech found." : nil, false) }
        } catch {
            if !Task.isCancelled { (status, isMaking) = ("Subtitles stopped: \(error.localizedDescription)", false) }
        }
    }

    private func listen(to file: URL, with transcriber: SpeechTranscriber) async throws {
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        // Shows each phrase as soon as it is ready.
        let reading = Task {
            for try await result in transcriber.results {
                let words = result.text.runs.compactMap { run in
                    run.audioTimeRange.map { Word(String(result.text[run.range].characters), start: $0.start.seconds, end: $0.end.seconds) }
                }
                cues += makeCues(words)
            }
        }
        try await withTaskCancellationHandler {
            do {
                let input = try await AssetInputSequenceProvider.provider(from: AVURLAsset(url: file), compatibleWith: [transcriber])
                if let last = try await analyzer.analyzeSequence(input.analyzerInputs) {
                    try await analyzer.finalizeAndFinish(through: last)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } catch {
                await analyzer.cancelAndFinishNow()  // ends the results, which `reading` waits for
                reading.cancel()
                throw error
            }
            try await reading.value
        } onCancel: {
            reading.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}

/// What a recording shows instead of a picture.
struct RecordingView: View {
    let model: VaultModel
    let item: Item
    let player: AVPlayer
    @AppStorage(SubtitlePicker.key) private var language = ""
    @State private var subtitles = Subtitles()
    @State private var text = ""

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform").font(.system(size: 80)).accessibilityHidden(true)
            Text(item.name)
            if !language.isEmpty {
                Text(text).font(.title2).multilineTextAlignment(.center).frame(maxWidth: 640, minHeight: 72, alignment: .top).padding(.horizontal)
            }
        }
        .task(id: language) { await subtitles.make(for: item, language: language, model: model) }
        .task {
            while !Task.isCancelled {
                text = subtitles.text(at: player.currentTime().seconds)
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }
}

/// Each device remembers its choice, for every recording.
struct SubtitlePicker: View {
    static let key = "subtitles"
    @AppStorage(key) private var language = ""

    var body: some View {
        Picker("Subtitles", selection: $language) {
            Text("Off").tag("")
            Text("Chinese (Mainland)").tag("zh-CN")
            Text("Chinese (Taiwan)").tag("zh-TW")
            Text("English (US)").tag("en-US")
        }
    }
}

struct SubtitleMenu: View {
    @AppStorage(SubtitlePicker.key) private var language = ""

    var body: some View {
        Menu("Subtitles", systemImage: language.isEmpty ? "captions.bubble" : "captions.bubble.fill") { SubtitlePicker().pickerStyle(.inline) }
            .menuIndicator(.hidden)
            .fixedSize()
    }
}
