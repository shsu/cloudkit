#if canImport(Speech)
    import AVFoundation
    import Speech
    import Subtitles

    @main enum Main {
        static func main() async {
            let arguments = CommandLine.arguments.dropFirst()
            guard let language = arguments.first, arguments.count > 1 else { stop("Usage: subtitle-trial <language, such as zh-CN> <files>") }
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else {
                let others = await SpeechTranscriber.supportedLocales.map { $0.identifier(.bcp47) }.sorted().joined(separator: ", ")
                stop("Speech doesn’t support \(language) on this Mac. It supports: \(others.isEmpty ? "nothing" : others)")
            }
            for path in arguments.dropFirst() {
                let file = URL(filePath: path)
                print("\n\(file.lastPathComponent) (\(locale.identifier(.bcp47)))")
                do { try await show(file, locale: locale) } catch { print("  Failed: \(error.localizedDescription)") }  // the next file still gets its turn
            }
        }

        private static func stop(_ message: String) -> Never {
            print(message)
            exit(1)
        }

        /// Prints the subtitles and keeps nothing.
        private static func show(_ file: URL, locale: Locale) async throws {
            let asset = AVURLAsset(url: file)
            try await Listener.prepare(locale)  // so that a download doesn't count
            let start = ContinuousClock.now
            let found = cues(try await Listener.words(in: asset, locale: locale))
            let took = (ContinuousClock.now - start) / .seconds(1)
            for cue in found { print("  \(time(cue.start)) – \(time(cue.end))  \(cue.text)") }
            let length = try await asset.load(.duration).seconds
            print(
                "  \(found.count) subtitles. \(time(length)) of sound took \(String(format: "%.1f", took)) s, \(String(format: "%.0f", length / took)) times as fast as playing it."
            )
        }

        private static func time(_ seconds: Double) -> String { Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)) }
    }
#else
    @main enum Main {
        static func main() { print("This trial only runs on a Mac.") }
    }
#endif
