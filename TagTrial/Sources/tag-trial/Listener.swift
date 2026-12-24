#if canImport(FoundationModels)
    import AVFoundation
    import Speech
    import Subtitles

    enum Listener {
        /// The words of a recording with their times. Everything runs on this Mac, but the system may have to download the language once.
        static func words(in asset: AVURLAsset, locale: Locale) async throws -> [Word] {
            guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { return [] }
            let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
            if let download = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                print("  Downloading the language \(locale.identifier)…")
                try await download.downloadAndInstall()
            }
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let reading = Task {
                var words: [Word] = []
                for try await result in transcriber.results {
                    for run in result.text.runs {
                        guard let time = run.audioTimeRange else { continue }
                        words.append(Word(String(result.text[run.range].characters), start: time.start.seconds, end: time.end.seconds))
                    }
                }
                return words
            }
            do {
                let input = try await AssetInputSequenceProvider.provider(from: asset, compatibleWith: [transcriber])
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
            return try await reading.value
        }
    }
#endif
