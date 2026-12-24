#if canImport(Speech)
    import AVFoundation
    import Speech
    import Subtitles

    enum Listener {
        private static func transcriber(_ locale: Locale) -> SpeechTranscriber {
            SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        }

        /// The system may have to download the language once. After that, everything runs without a connection.
        static func prepare(_ locale: Locale) async throws {
            guard let download = try await AssetInventory.assetInstallationRequest(supporting: [transcriber(locale)]) else { return }
            print("  Downloading the language…")
            try await download.downloadAndInstall()
        }

        /// The words of a recording with their times.
        static func words(in asset: AVURLAsset, locale: Locale) async throws -> [Word] {
            guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { return [] }
            let transcriber = transcriber(locale)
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
