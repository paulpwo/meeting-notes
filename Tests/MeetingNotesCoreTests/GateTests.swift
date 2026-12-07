import XCTest
@testable import MeetingNotesCore

final class GateTests: XCTestCase {
    private func db(_ x: [Float]) -> Float { AudioIO.meanDBFS(x) }

    func testNoiseAtMinus80DBFSIsMuted() {
        // Uniform noise scaled so its RMS is -80 dBFS (the echo residue LocalVQE leaves).
        var g = SystemRandomNumberGenerator()
        let amp = Float(1e-4 * 3.0.squareRoot())
        let noise = (0..<32_000).map { _ in Float.random(in: -amp...amp, using: &g) }
        XCTAssertEqual(db(noise), -80, accuracy: 1.5)
        let gated = NoiseGate.apply(noise)
        XCTAssertEqual(gated.map { abs($0) }.max() ?? 1, 0, accuracy: 1e-9)
    }

    func testToneAtMinus30DBFSPassesUntouched() {
        let amp = Float(0.0316228 * 2.0.squareRoot())
        let tone = (0..<32_000).map { amp * sinf(2 * .pi * 440 * Float($0) / 16_000) }
        let gated = NoiseGate.apply(tone)
        XCTAssertEqual(db(tone), -30, accuracy: 0.1)
        // After the attack (a few ms) the gate is fully open and the output equals the input.
        for i in 800..<tone.count { XCTAssertEqual(gated[i], tone[i], accuracy: 1e-7) }
        XCTAssertEqual(db(Array(gated[800...])), db(Array(tone[800...])), accuracy: 0.01)
    }

    func testGateClosesAfterSpeechEnds() {
        let amp = Float(0.05)
        let speech = (0..<16_000).map { amp * sinf(2 * .pi * 300 * Float($0) / 16_000) }
        let tail = [Float](repeating: 1e-4, count: 16_000)
        let gated = NoiseGate.apply(speech + tail)
        XCTAssertGreaterThan(gated[8_000...15_999].map { abs($0) }.max() ?? 0, 0.04)
        XCTAssertEqual(gated[(16_000 + 8_000)...].map { abs($0) }.max() ?? 1, 0, accuracy: 1e-9, "released after about 150 ms")
    }
}
