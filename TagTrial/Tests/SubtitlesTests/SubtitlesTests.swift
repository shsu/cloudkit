import Testing

@testable import Subtitles

@Suite struct SubtitlesTests {
    @Test func breaksAfterASentenceAndAtAPause() {
        let words = [
            Word("Hello", start: 1, end: 1.4), Word(" there.", start: 1.5, end: 2), Word(" We", start: 2.1, end: 2.3), Word(" are", start: 2.3, end: 2.5),
            Word(" here", start: 3.5, end: 4),
        ]
        #expect(cues(words) == [Cue(text: "Hello there.", start: 1, end: 2), Cue(text: "We are", start: 2.1, end: 2.5), Cue(text: "here", start: 3.5, end: 4)])
    }

    /// Someone who never pauses still gets short subtitles, and no word is lost.
    @Test func neverGetsTooLong() {
        let quick = (0..<100).map { Word(" word\($0)", start: Double($0) / 10, end: Double($0 + 1) / 10) }
        let slow = (0..<20).map { Word(" w\($0)", start: Double($0), end: Double($0 + 1)) }
        for words in [quick, slow] {
            let found = cues(words)
            #expect(found.allSatisfy { $0.text.count <= 84 && $0.end - $0.start <= 6 })
            #expect(found.map(\.text).joined(separator: " ") == words.map { $0.text.dropFirst() }.joined(separator: " "))
        }
    }

    @Test func writesTheTimesOfSRT() {
        #expect(
            srt([Cue(text: "A", start: 0, end: 1.5), Cue(text: "B", start: 3661.0404, end: 3662)])
                == "1\n00:00:00,000 --> 00:00:01,500\nA\n\n2\n01:01:01,040 --> 01:01:02,000\nB\n")
        #expect(srt(cues([Word(" ", start: 0, end: 1)])).isEmpty)
    }
}
