#if canImport(FoundationModels)
    import CoreGraphics
    import FoundationModels

    /// The only tags that the model can choose. Change the list to try others.
    @Generable enum Tag {
        case person, group, family, portrait, pet, animal, food, party, concert, sport, travel, beach, mountains, city, nature, snow, water
        case home, car, document, screenshot, art, night, music, speech, lecture, meeting, interview
    }

    @Generable struct Tags {
        @Guide(description: "What the file shows or is about, most important first", .maximumCount(5)) var tags: [Tag]
        @Guide(description: "One short, plain sentence that describes the file") var summary: String
    }

    enum Tagger {
        /// Why this Mac can't run the trial, or nil if it has the large model.
        static var problem: String? {
            let model = SystemLanguageModel.default
            guard case .available = model.availability else { return "Apple’s on-device model isn’t ready: \(model.availability)" }
            guard model.variant == .coreAdvanced3 else {
                return "This Mac has \(model.variant.displayName). The trial needs the large model, which runs on an M3 or later with at least 12 GB of memory."
            }
            return nil
        }

        /// A new session each time, so that one file can't influence the next. Uses fewer pictures if they don't fit.
        static func tag(_ pictures: [CGImage], transcript: String) async throws -> Tags {
            var pictures = pictures
            var waits = 0
            while true {
                do {
                    let session = LanguageModelSession(
                        instructions: "You label files of a private photo, video and audio library. Use only what you see or read.")
                    return try await session.respond(generating: Tags.self, options: GenerationOptions(samplingMode: .greedy)) {
                        "Choose the tags that fit this file."
                        if !transcript.isEmpty { "What people say in it: \(transcript.prefix(1500))" }
                        for picture in pictures { Attachment(picture) }
                    }.content
                } catch LanguageModelError.contextSizeExceeded where pictures.count > 1 {
                    pictures = [pictures[pictures.count / 2]]
                } catch LanguageModelError.rateLimited where waits < 5 {
                    waits += 1
                    try await Task.sleep(for: .seconds(10))
                }
            }
        }
    }
#endif
