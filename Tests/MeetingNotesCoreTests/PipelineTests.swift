import XCTest
@testable import MeetingNotesCore

final class PipelineTests: XCTestCase {
    func testReferenceIsDroppedFromItsStartWhenTheMicStartedLater() {
        let system = (0..<32_000).map { Float($0) }
        let ref = MeetingProcessor.alignedReference(system: system, micStartOffset: 0.5, length: 20_000)
        XCTAssertEqual(ref.count, 20_000)
        XCTAssertEqual(ref[0], 8_000, "0.5 s = 8000 samples dropped")
    }

    func testReferenceIsPaddedWhenTheMicStartedFirst() {
        let system = [Float](repeating: 1, count: 16_000)
        let ref = MeetingProcessor.alignedReference(system: system, micStartOffset: -0.25, length: 20_000)
        XCTAssertEqual(ref.count, 20_000)
        XCTAssertEqual(ref[3_999], 0)
        XCTAssertEqual(ref[4_000], 1)
        XCTAssertEqual(ref[19_999], 1)
    }

    func testReferenceIsPaddedToTheMicLength() {
        let ref = MeetingProcessor.alignedReference(system: [1, 1, 1], micStartOffset: 0, length: 5)
        XCTAssertEqual(ref, [1, 1, 1, 0, 0])
    }

    func testWordsOverDigitalSilenceAreDropped() {
        var samples = [Float](repeating: 0, count: 48_000)           // 3 s
        for i in 0..<16_000 { samples[i] = 0.1 }                       // speech only in the first second
        let words = [TimedWord(word: "real", start: 0.2, end: 0.6), TimedWord(word: "edge", start: 0.9, end: 1.3),
                     TimedWord(word: "ghost", start: 1.5, end: 2.0)]
        let kept = MeetingProcessor.removingWordsOverDigitalSilence(words, samples: samples)
        XCTAssertEqual(kept.map(\.word), ["real", "edge"])
    }

    func testSpikeEventsGiveTheMicOffset() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mn-spike-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try """
        {"event":"channel","name":"system","start_ms":1000000}
        {"event":"channel","name":"mic","start_ms":1000150,"aec":false}
        """.write(to: dir.appendingPathComponent("events.jsonl"), atomically: true, encoding: .utf8)
        XCTAssertEqual(SpikeFolder.micStartOffset(in: dir), 0.15, accuracy: 1e-9)
        XCTAssertEqual(SpikeFolder.micStartOffset(in: dir.appendingPathComponent("missing")), 0)
    }

    func testWavWriterProducesAReadableFileWithPatchedHeader() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mn-wav-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try WavWriter(url: url)
        writer.append([Int16](repeating: 1000, count: 8_000))
        writer.append([Int16](repeating: -1000, count: 8_000))
        writer.finish()
        XCTAssertEqual(writer.sampleCount, 16_000)
        XCTAssertFalse(try WavFile.repair(url), "a finished file needs no repair")
        let samples = try AudioIO.load16kMono(url)
        XCTAssertEqual(samples.count, 16_000)
        XCTAssertEqual(samples[0], 1000.0 / 32768, accuracy: 1e-4)
    }
}
