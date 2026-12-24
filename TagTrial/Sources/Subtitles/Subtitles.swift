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
        if let cue = open, cue.text.count + word.text.count > longest || word.end - cue.start > seconds || word.start - cue.end >= pause { close() }
        open = Cue(text: (open?.text ?? "") + word.text, start: open?.start ?? word.start, end: word.end)
        if let last = word.text.trimmingCharacters(in: .whitespaces).last, ".?!。？！".contains(last) { close() }
    }
    close()
    return cues
}

/// The text of an SRT file.
public func srt(_ cues: [Cue]) -> String {
    func time(_ seconds: Double) -> String {
        let all = Int((max(seconds, 0) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", all / 3_600_000, all / 60_000 % 60, all / 1000 % 60, all % 1000)
    }
    return cues.enumerated().map { "\($0.offset + 1)\n\(time($0.element.start)) --> \(time($0.element.end))\n\($0.element.text)\n" }.joined(separator: "\n")
}
