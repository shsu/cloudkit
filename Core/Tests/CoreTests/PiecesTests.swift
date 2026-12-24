import Foundation
import Testing

@testable import Core

@Suite struct PiecesTests {
    @Test(arguments: [(0, 0), (1, 1), (10, 1), (11, 2), (20, 2), (25, 3)] as [(Int64, Int)])
    func countsPieces(size: Int64, expected: Int) {
        #expect(Pieces(fileSize: size, pieceSize: 10).count == expected)
    }

    @Test func lastPieceIsShort() {
        let pieces = Pieces(fileSize: 25, pieceSize: 10)
        #expect((0..<3).map(pieces.length) == [10, 10, 5])
    }

    /// A player asks for any byte range, such as the index at the end of a video.
    @Test func everyRangeReadsBackExactly() {
        let file = Array(0..<25)
        let pieces = Pieces(fileSize: 25, pieceSize: 10)
        for offset in 0...25 {
            for length in 0...30 {
                let read = pieces.parts(from: Int64(offset), length: Int64(length)).flatMap { part in
                    Array(
                        file[(part.index * 10)..<(part.index * 10 + pieces.length(part.index))][
                            (part.index * 10 + part.range.lowerBound)..<(part.index * 10 + part.range.upperBound)])
                }
                #expect(read == Array(file[offset..<min(offset + length, 25)]))
            }
        }
    }

    @Test(arguments: [(-5, 10), (30, 10), (Int64.max, 1)] as [(Int64, Int64)])
    func nonsenseRangesReadNothing(offset: Int64, length: Int64) {
        #expect(Pieces(fileSize: 25, pieceSize: 10).parts(from: offset, length: length).isEmpty)
    }

    @Test(
        arguments: [(50.0, 30.0, 100.0, 80.0), (50, 60, 100, 100), (10, -30, 100, 0), (50, 60, .nan, 110), (50, 30, .infinity, 80)]
            as [(Double, Double, Double, Double)])
    func skipsStayInsideTheRecording(now: Double, by: Double, duration: Double, expected: Double) {
        #expect(skipTarget(from: now, by: by, duration: duration) == expected)
    }
}
