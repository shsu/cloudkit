#if canImport(FoundationModels)
    import AVFoundation
    import FoundationModels
    import ImageIO
    import Speech
    import Subtitles
    import UniformTypeIdentifiers

    @main enum Main {
        static func main() async {
            let arguments = CommandLine.arguments.dropFirst()
            guard let path = arguments.first else { stop("Usage: tag-trial <folder with test files> [language of the recordings, such as en-US]") }
            if let problem = Tagger.problem { stop(problem) }
            let wanted = arguments.dropFirst().first.map(Locale.init(identifier:)) ?? .current
            let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted)
            if locale == nil { print("Speech doesn’t support \(wanted.identifier) here, so recordings get no subtitles.") }

            let folder = URL(filePath: path, directoryHint: .isDirectory)
            let output = folder.appending(path: "Tag Trial \(UUID().uuidString.prefix(8))")  // a new one each time, so nothing is overwritten
            do {
                let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                    .filter { kind(of: $0) != nil }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                guard !files.isEmpty else { stop("There are no photos, videos or recordings directly in that folder.") }
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
                var report = "# Tag trial\n\n\(SystemLanguageModel.default.variant.displayName), \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
                var tagged = 0
                for (index, file) in files.enumerated() {
                    print("\(index + 1) of \(files.count): \(file.lastPathComponent)")
                    let result = await look(at: file, locale: locale, output: output)
                    if result.isTagged { tagged += 1 }
                    print(result.lines.map { "  " + $0 }.joined(separator: "\n"))
                    report += "\n## \(file.lastPathComponent)\n\n" + result.lines.map { "- \($0)\n" }.joined()
                    try report.write(to: output.appending(path: "report.md"), atomically: true, encoding: .utf8)  // each time, so a stop keeps the rest
                }
                print("\nTagged \(tagged) of \(files.count). The report and the subtitles are in “\(output.lastPathComponent)”.")
            } catch { stop(error.localizedDescription) }
        }

        private static func stop(_ message: String) -> Never {
            print(message)
            exit(1)
        }

        private static func kind(of file: URL) -> UTType? {
            guard let type = UTType(filenameExtension: file.pathExtension) else { return nil }
            return [.image, .movie, .audio].first { type.conforms(to: $0) }
        }

        /// What goes wrong with one file ends up in its lines, and the next file still gets its turn.
        private static func look(at file: URL, locale: Locale?, output: URL) async -> (lines: [String], isTagged: Bool) {
            var lines: [String] = []
            let clock = ContinuousClock()
            let kind = kind(of: file)
            let asset = AVURLAsset(url: file)

            var transcript = ""
            if kind != .image, let locale {
                let start = clock.now
                do {
                    let found = cues(try await Listener.words(in: asset, locale: locale))
                    transcript = found.map(\.text).joined(separator: " ")
                    if found.isEmpty {
                        lines.append("Speech: none found")
                    } else {
                        let name = file.lastPathComponent + ".srt"
                        try srt(found).write(to: output.appending(path: name), atomically: true, encoding: .utf8)
                        lines.append("Speech: \(found.count) subtitles in “\(name)”, \(seconds(since: start))")
                    }
                } catch { lines.append("Speech failed: \(error.localizedDescription)") }
            }

            let start = clock.now
            do {
                let pictures = kind == .image ? [try picture(file)] : kind == .movie ? try await frames(of: asset) : []
                guard !pictures.isEmpty || !transcript.isEmpty else { return (lines + ["Tags: nothing to go by"], false) }
                let tags = try await Tagger.tag(pictures, transcript: transcript)
                lines.append("Tags: \(tags.tags.map { "\($0)" }.joined(separator: ", "))")
                lines.append("Summary: \(tags.summary)")
                lines.append("Time: \(seconds(since: start))")
                return (lines, true)
            } catch LanguageModelError.guardrailViolation {
                return (lines + ["Tags: blocked by Apple’s safety filter"], false)
            } catch LanguageModelError.refusal {
                return (lines + ["Tags: the model refused"], false)
            } catch { return (lines + ["Tags failed: \(error.localizedDescription)"], false) }
        }

        private static func seconds(since start: ContinuousClock.Instant) -> String {
            (ContinuousClock.now - start).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1)))
        }

        private static func picture(_ file: URL) throws -> CGImage {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                let image = CGImageSourceCreateThumbnailAtIndex(
                    source, 0,
                    [
                        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 768,
                    ] as CFDictionary)
            else { throw CocoaError(.fileReadCorruptFile) }
            return image
        }

        /// Four pictures spread over the video, without the very beginning and end.
        private static func frames(of asset: AVURLAsset) async throws -> [CGImage] {
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 512, height: 512)
            let duration = try await asset.load(.duration).seconds
            var frames: [CGImage] = []
            for part in [0.1, 0.35, 0.6, 0.85] { frames.append(try await generator.image(at: CMTime(seconds: duration * part, preferredTimescale: 600)).image) }
            return frames
        }
    }
#else
    @main enum Main {
        static func main() { print("This trial only runs on a Mac.") }
    }
#endif
