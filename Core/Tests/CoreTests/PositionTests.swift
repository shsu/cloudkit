import Foundation
import Testing

@testable import Core

@Suite struct PositionTests {
    @Test(
        arguments: [
            (9.9, 1000, nil), (10, 1000, 10), (949, 1000, 949), (950, 1000, nil), (1000, 1000, nil),
            (30, 59, nil), (30, 60, 30), (200, 0, 200), (200, .nan, 200), (200, .infinity, 200), (9, 0, nil), (.nan, 1000, nil),
        ] as [(Double, Double, Double?)])
    func resumesWhereItMakesSense(seconds: Double, duration: Double, expected: Double?) {
        #expect(Position(seconds: seconds, duration: duration, saved: .now).resume == expected)
    }

    /// JSON has no value for "not a number", so one unknown length would stop every position from being saved.
    @Test(arguments: [(200, .nan), (200, .infinity), (.nan, 1000)] as [(Double, Double)])
    func unknownValuesCanBeSaved(seconds: Double, duration: Double) throws {
        let position = Position(seconds: seconds, duration: duration, saved: Date(timeIntervalSinceReferenceDate: 5))
        #expect(position.seconds == (seconds.isFinite ? seconds : 0) && position.duration == (duration.isFinite ? duration : 0))
        #expect(try JSONDecoder().decode(Position.self, from: JSONEncoder().encode(position)) == position)
    }
}
