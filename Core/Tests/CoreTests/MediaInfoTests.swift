import Foundation
import Testing

@testable import Core

@Suite struct MediaInfoTests {
    @Test(
        arguments: [
            (0x6876_6331, "HEVC"), (0x6865_7631, "HEVC"), (0x6176_6331, "H.264"), (0x6170_6368, "ProRes 422 HQ"), (0x6161_6320, "AAC"), (0x2E6D_7033, "MP3"),
            (0x7A7A_7A31, "zzz1"), (0, "Unknown"),
        ] as [(UInt32, String)])
    func namesCodecs(code: UInt32, name: String) {
        #expect(codecName(code) == name)
    }

    @Test(arguments: [(24_600_000, "24.6 Mbps"), (1_000_000, "1.0 Mbps"), (256_000, "256 kbps")] as [(Double, String)])
    func showsBitrate(bits: Double, text: String) {
        #expect(bitrateText(bits) == text)
    }

    @Test(
        arguments: [
            (65, "1:05"), (3725, "1:02:05"), (0.4, "0:00"), (59.6, "1:00"), (.nan, "--:--"), (.infinity, "--:--"), (-.infinity, "--:--"), (1e300, "--:--"),
        ] as [(Double, String)])
    func showsLength(seconds: Double, text: String) {
        #expect(lengthText(seconds) == text)
    }

    @Test(
        arguments: [
            (0, "Less than 1 min left"), (59.9, "Less than 1 min left"), (60, "1 min left"), (2519, "41 min left"), (3599.9, "59 min left"),
            (3600, "1 h 0 min left"), (3720, "1 h 2 min left"), (86_400, "24 h 0 min left"),
        ] as [(Double, String)])
    func showsWhatIsLeft(seconds: Double, text: String) {
        #expect(leftText(seconds) == text)
    }

    /// Starting over beats resuming when barely begun or nearly finished.
    @Test(
        arguments: [(5, 600, nil), (300, 600, 300), (590, 600, nil), (7000, 7200, nil), (6000, 7200, 6000), (20, 30, nil), (50, .nan, 50), (.nan, 600, nil)]
            as [(Double, Double, Double?)])
    func resumesOnlyFromTheMiddle(stopped: Double, duration: Double, expected: Double?) {
        #expect(resumePoint(stopped: stopped, duration: duration) == expected)
    }
}
