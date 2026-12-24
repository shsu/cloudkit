import Testing

@testable import Core

@Suite struct IdleLockTests {
    @Test(
        arguments: [
            (299, false, nil, false), (300, false, nil, false), (301, false, nil, true),
            (301, true, nil, false), (9000, true, 9000, false),
            (9000, false, 0, false), (9000, false, 299, false), (9000, false, 300, false), (9000, false, 301, true),
            (0, false, 9000, false), (300, false, 9000, false),
        ] as [(Double, Bool, Double?, Bool)])
    func locksAfterFiveMinutesWithoutInputOrPlayback(idle: Double, isPlaying: Bool, sincePlayback: Double?, expected: Bool) {
        #expect(IdleLock.shouldLock(idle: idle, isPlaying: isPlaying, sincePlayback: sincePlayback) == expected)
    }
}
