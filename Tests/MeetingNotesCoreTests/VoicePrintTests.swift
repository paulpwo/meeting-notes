// VoicePrintTests.swift
//
// Rules of the voice print: store, matching, enrolment acceptance. Embeddings are hand-made so the
// tests are deterministic and need no model. The calibration experiments live in
// VoicePrintCalibrationTests (gated by MEETING_NOTES_SPIKE).

import XCTest
@testable import MeetingNotesCore

final class VoicePrintTests: XCTestCase {
    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func segment(_ id: String, _ start: Double, _ end: Double, _ embedding: [Float]) -> SpeakerSegment {
        SpeakerSegment(speakerID: id, start: start, end: end, embedding: embedding)
    }

    // MARK: store

    func testStoreRoundTripCreatesDirectories() throws {
        let url = try scratch().appendingPathComponent("a/b/voiceprint.json")
        let store = VoicePrintStore(url: url)
        let print = VoicePrint(embedding: [0.6, 0.8], createdAt: Date(timeIntervalSince1970: 1_700_000_000), seconds: 21.5, threshold: 0.42)
        try store.save(print)
        XCTAssertEqual(store.load(), print)
    }

    func testStoreMissingOrCorruptFileLoadsNil() throws {
        let dir = try scratch()
        let url = dir.appendingPathComponent("voiceprint.json")
        XCTAssertNil(VoicePrintStore(url: url).load())
        try Data("not json".utf8).write(to: url)
        XCTAssertNil(VoicePrintStore(url: url).load())
    }

    func testClearRemovesOnlyTheVoicePrintFile() throws {
        let dir = try scratch()
        let other = dir.appendingPathComponent("other.txt")
        try Data("keep".utf8).write(to: other)
        let store = VoicePrintStore(url: dir.appendingPathComponent("voiceprint.json"))
        try store.save(VoicePrint(embedding: [1, 0], createdAt: Date(), seconds: 12, threshold: 0.5))
        try store.clear()
        XCTAssertNil(store.load())
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
        XCTAssertNoThrow(try store.clear(), "clearing when absent must not fail")
    }

    // MARK: matcher

    func testMatcherOwnerSplitInTwoIDsAndOneNonOwner() {
        let print = VoicePrint(embedding: [1, 0, 0], createdAt: Date(), seconds: 20, threshold: 0.5)
        let segments = [
            segment("A", 0, 5, [0.9, 0.1, 0]),
            segment("B", 5, 9, [0.8, 0, 0.3]),   // same voice split by the diarizer
            segment("C", 9, 20, [0, 1, 0]),      // someone else
        ]
        let matcher = OwnerVoiceMatcher(print: print)
        XCTAssertEqual(matcher.ownerSpeakerIDs(in: segments), ["A", "B"])
        let similarities = matcher.similarities(in: segments)
        XCTAssertEqual(Set(similarities.keys), ["A", "B", "C"])
        XCTAssertEqual(similarities["C"] ?? 9, 0, accuracy: 1e-6)
        XCTAssertGreaterThan(similarities["A"] ?? 0, 0.9)
    }

    func testMatcherUsesDurationWeightedMean() {
        let print = VoicePrint(embedding: [1, 0], createdAt: Date(), seconds: 20, threshold: 0.9)
        // A long segment close to the print and a short one far away: the weighted mean stays close.
        let segments = [segment("A", 0, 9, [1, 0]), segment("A", 9, 10, [0, 1])]
        XCTAssertEqual(OwnerVoiceMatcher(print: print).ownerSpeakerIDs(in: segments), ["A"])
    }

    func testMatcherThresholdEdgeIsInclusive() {
        let embedding: [Float] = [0.6, 0.8]
        let at = VoicePrint(embedding: [1, 0], createdAt: Date(), seconds: 20, threshold: 0.6)
        let above = VoicePrint(embedding: [1, 0], createdAt: Date(), seconds: 20, threshold: 0.6001)
        let segments = [segment("X", 0, 5, embedding)]
        XCTAssertEqual(OwnerVoiceMatcher(print: at).ownerSpeakerIDs(in: segments), ["X"])
        XCTAssertEqual(OwnerVoiceMatcher(print: above).ownerSpeakerIDs(in: segments), [])
    }

    func testMatcherIgnoresSegmentsWithoutEmbedding() {
        let print = VoicePrint(embedding: [1, 0], createdAt: Date(), seconds: 20, threshold: 0.5)
        XCTAssertEqual(OwnerVoiceMatcher(print: print).ownerSpeakerIDs(in: [segment("A", 0, 5, [])]), [])
        XCTAssertEqual(OwnerVoiceMatcher(print: print).ownerSpeakerIDs(in: []), [])
    }

    // MARK: enrolment

    func testEnrollmentBuildsNormalizedWeightedPrint() throws {
        let print = try VoicePrintEnroller.makePrint(from: [
            segment("A", 0, 8, [3, 0]), segment("A", 8, 14, [0, 3]), segment("B", 14, 16, [1, 1]),
        ])
        XCTAssertEqual(print.seconds, 14, accuracy: 1e-9)
        XCTAssertEqual(print.threshold, VoicePrint.defaultThreshold)
        let norm = print.embedding.reduce(0) { $0 + $1 * $1 }.squareRoot()
        XCTAssertEqual(norm, 1, accuracy: 1e-5)
        XCTAssertEqual(print.embedding[0], 8 / 10, accuracy: 1e-5)  // weights 8 and 6 -> (24, 18)/30 -> (0.8, 0.6)
        XCTAssertEqual(print.embedding[1], 6 / 10, accuracy: 1e-5)
    }

    func testEnrollmentRejectsTooShortSpeech() {
        XCTAssertThrowsError(try VoicePrintEnroller.makePrint(from: [segment("A", 0, 9.5, [1, 0])])) {
            XCTAssertTrue(($0 as? MeetingNotesError)?.errorDescription?.contains("10") == true)
        }
        XCTAssertThrowsError(try VoicePrintEnroller.makePrint(from: []))
    }

    func testEnrollmentRejectsASecondSpeakerAboveQuarter() {
        // 14 s of A and 6 s of B: B holds 30 % of the speech.
        let segments = [segment("A", 0, 14, [1, 0]), segment("B", 14, 20, [0, 1])]
        XCTAssertThrowsError(try VoicePrintEnroller.makePrint(from: segments)) {
            XCTAssertTrue(($0 as? MeetingNotesError)?.errorDescription?.contains("second voice") == true)
        }
        // 15 s of A and 5 s of B is exactly 25 %: accepted.
        XCTAssertNoThrow(try VoicePrintEnroller.makePrint(from: [segment("A", 0, 15, [1, 0]), segment("B", 15, 20, [0, 1])]))
    }

    func testEnrollWithInjectedDiarizerReadsTheFile() async throws {
        let dir = try scratch()
        let wav = dir.appendingPathComponent("me.wav")
        try AudioIO.writeWav16kMono([Float](repeating: 0.01, count: 16_000 * 12), to: wav)
        let enroller = VoicePrintEnroller(diarize: { samples in
            XCTAssertEqual(samples.count, 16_000 * 12)
            return [SpeakerSegment(speakerID: "S", start: 0, end: 12, embedding: [0, 2])]
        })
        let print = try await enroller.enroll(audioURL: wav)
        XCTAssertEqual(print.embedding, [0, 1])
        XCTAssertEqual(print.seconds, 12, accuracy: 1e-9)
    }
}
