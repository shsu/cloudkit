import Foundation

/// A piece of recognized speech, usually one word. The text keeps the space that separates it from its neighbor.
nonisolated struct Word: Sendable {
    var text: String
    var start: Double
    var end: Double

    init(_ text: String, start: Double, end: Double) { (self.text, self.start, self.end) = (text, start, end) }
}

/// One subtitle.
nonisolated struct Cue: Equatable, Sendable {
    var text: String
    var start: Double
    var end: Double
}

/// Starts a new subtitle after a sentence, at a pause, and before one gets too long to read.
nonisolated func makeCues(_ words: [Word], longest: Int = 84, seconds: Double = 6, pause: Double = 1) -> [Cue] {
    var cues: [Cue] = []
    var open: Cue?
    func close() {
        if var cue = open {
            cue.text = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cue.text.isEmpty { cues.append(cue) }
        }
        open = nil
    }
    for word in words {
        if let cue = open, width(cue.text) + width(word.text) > longest || word.end - cue.start > seconds || word.start - cue.end >= pause { close() }
        open = Cue(text: (open?.text ?? "") + word.text, start: open?.start ?? word.start, end: word.end)
        if let last = word.text.trimmingCharacters(in: .whitespaces).last, ".?!。？！".contains(last) { close() }
    }
    close()
    return cues
}

/// In letters. Chinese, Japanese and Korean characters take the room of two.
private nonisolated func width(_ text: String) -> Int { text.unicodeScalars.reduce(0) { $0 + ($1.value >= 0x2E80 ? 2 : 1) } }

/// The subtitle at this time. It stays for a moment, so that the last word can be read.
nonisolated func cue(in cues: [Cue], at seconds: Double) -> Cue? {
    cues.last { $0.start <= seconds }.flatMap { seconds < $0.end + 0.5 ? $0 : nil }
}
