import Foundation

/// How a file is split for storage, so that video can start before all of it has arrived.
nonisolated struct Pieces {
    let fileSize: Int64
    let pieceSize: Int64

    var count: Int { Int((fileSize + pieceSize - 1) / pieceSize) }

    func length(_ index: Int) -> Int { Int(min(pieceSize, fileSize - Int64(index) * pieceSize)) }

    /// The pieces that hold a byte range, with the bytes to take from each.
    func parts(from offset: Int64, length: Int64) -> [(index: Int, range: Range<Int>)] {
        guard offset >= 0, offset < fileSize, length > 0 else { return [] }
        let end = offset + min(length, fileSize - offset)
        return (Int(offset / pieceSize)...Int((end - 1) / pieceSize)).map { index in
            let start = Int64(index) * pieceSize
            return (index, Int(max(offset, start) - start)..<Int(min(end, start + pieceSize) - start))
        }
    }
}

/// The duration is not a number until the player has read enough of the file.
nonisolated func skipTarget(from now: Double, by seconds: Double, duration: Double) -> Double {
    let target = max(0, now + seconds)
    return duration.isFinite ? min(target, duration) : target
}
