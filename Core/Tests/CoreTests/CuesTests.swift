import Testing

@testable import Core

@Suite struct CuesTests {
    @Test func breaksAfterASentenceAndAtAPause() {
        let words = [
            Word("Hello", start: 1, end: 1.4), Word(" there.", start: 1.5, end: 2), Word(" We", start: 2.1, end: 2.3), Word(" are", start: 2.3, end: 2.5),
            Word(" here", start: 3.5, end: 4),
        ]
        #expect(
            makeCues(words) == [Cue(text: "Hello there.", start: 1, end: 2), Cue(text: "We are", start: 2.1, end: 2.5), Cue(text: "here", start: 3.5, end: 4)])
    }

    /// Someone who never pauses still gets short subtitles, and no word is lost.
    @Test func neverGetsTooLong() {
        let quick = (0..<100).map { Word(" word\($0)", start: Double($0) / 10, end: Double($0 + 1) / 10) }
        let slow = (0..<20).map { Word(" w\($0)", start: Double($0), end: Double($0 + 1)) }
        for words in [quick, slow] {
            let found = makeCues(words)
            #expect(found.allSatisfy { $0.text.count <= 84 && $0.end - $0.start <= 6 })
            #expect(found.map(\.text).joined(separator: " ") == words.map { $0.text.dropFirst() }.joined(separator: " "))
        }
    }

    /// A Chinese character is as wide as two letters, and Chinese has no spaces.
    @Test func keepsChineseReadable() {
        let words = (0..<60).map { Word("字", start: Double($0) / 12, end: Double($0 + 1) / 12) }
        #expect(makeCues(words).map(\.text.count) == [42, 18])
        #expect(makeCues([Word("你好", start: 0, end: 1), Word("。", start: 1, end: 1), Word("再见", start: 1.2, end: 2)]).map(\.text) == ["你好。", "再见"])
    }

    @Test func leavesOutSilence() { #expect(makeCues([Word(" ", start: 0, end: 1)]).isEmpty) }

    /// A jump back shows the earlier one again. The next subtitle replaces one that lingers.
    @Test(arguments: [(0.9, nil), (1.0, "A"), (2.4, "A"), (2.5, nil), (5.0, "B"), (6.1, "C"), (.nan, nil)] as [(Double, String?)])
    func findsTheSubtitleForATime(seconds: Double, text: String?) {
        let cues = [Cue(text: "A", start: 1, end: 2), Cue(text: "B", start: 5, end: 6), Cue(text: "C", start: 6.1, end: 7)]
        #expect(cue(in: cues, at: seconds)?.text == text)
    }
}
