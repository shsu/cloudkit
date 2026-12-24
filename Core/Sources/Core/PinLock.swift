import Foundation

/// The PIN guards the app on one device. It is not an encryption key.
nonisolated struct PinLock: Codable {
    enum Outcome: Equatable {
        case open
        case wrong(triesLeft: Int)
        case wait(until: Date)
    }

    static let freeTries = 5
    private let pin: String
    private var failures = 0
    private var waitUntil: Date?

    init?(pin: String) {
        guard pin.utf8.count == 6, pin.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        self.pin = pin
    }

    mutating func attempt(_ guess: String, now: Date = .now) -> Outcome {
        if let waitUntil, now < waitUntil { return .wait(until: waitUntil) }
        if guess == pin {
            (failures, waitUntil) = (0, nil)
            return .open
        }
        failures += 1
        guard failures >= Self.freeTries else { return .wrong(triesLeft: Self.freeTries - failures) }
        let until = now + min(60 * pow(2, Double(failures - Self.freeTries)), 3600)
        waitUntil = until
        return .wait(until: until)
    }
}
