import Foundation
import Testing

@testable import Core

@Suite struct PinLockTests {
    let start = Date(timeIntervalSince1970: 1_000_000)

    @Test func acceptsOnlySixDigits() {
        #expect(PinLock(pin: "123456") != nil)
        for bad in ["12345", "1234567", "12345a", "", "１２３４５６"] { #expect(PinLock(pin: bad) == nil) }
    }

    @Test func fifthWrongPinStartsAWaitThatEvenTheRightPinCannotSkip() throws {
        var lock = try #require(PinLock(pin: "123456"))
        for left in [4, 3, 2, 1] { #expect(lock.attempt("000000", now: start) == .wrong(triesLeft: left)) }
        #expect(lock.attempt("000000", now: start) == .wait(until: start + 60))
        #expect(lock.attempt("123456", now: start + 59) == .wait(until: start + 60))
        #expect(lock.attempt("123456", now: start + 60) == .open)
        #expect(lock.attempt("000000", now: start + 61) == .wrong(triesLeft: 4), "a correct PIN clears the count")
    }

    @Test func eachFurtherMistakeDoublesTheWaitUpToAnHour() throws {
        var lock = try #require(PinLock(pin: "123456"))
        var now = start
        var waits: [TimeInterval] = []
        for _ in 0..<14 {
            if case .wait(let until) = lock.attempt("000000", now: now) {
                waits.append(until.timeIntervalSince(now))
                now = until
            }
        }
        #expect(waits == [60, 120, 240, 480, 960, 1920, 3600, 3600, 3600, 3600])
    }

    @Test func waitSurvivesRestart() throws {
        var lock = try #require(PinLock(pin: "123456"))
        for _ in 0..<5 { _ = lock.attempt("000000", now: start) }
        var reloaded = try JSONDecoder().decode(PinLock.self, from: JSONEncoder().encode(lock))
        #expect(reloaded.attempt("123456", now: start + 1) == .wait(until: start + 60))
    }
}
