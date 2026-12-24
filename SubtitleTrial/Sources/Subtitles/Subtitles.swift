import Foundation

/// A piece of recognized speech, usually one word. The text keeps the space that separates it from its neighbor.
public struct Word: Sendable {
    public var text: String
    public var start: Double
    public var end: Double

    public init(_ text: String, start: Double, end: Double) { (self.text, self.start, self.end) = (text, start, end) }
}

/// One subtitle.
public struct Cue: Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
}

/// Starts a new subtitle after a sentence, at a pause, and before one gets too long to read.
public func cues(_ words: [Word], longest: Int = 84, seconds: Double = 6, pause: Double = 1) -> [Cue] {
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
private func width(_ text: String) -> Int { text.unicodeScalars.reduce(0) { $0 + ($1.value >= 0x2E80 ? 2 : 1) } }
