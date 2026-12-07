// VoicePrintCalibrationTests.swift
//
// Threshold calibration experiments (docs/voiceprint.md). They need audio that is not in the
// repository, so they run only when MEETING_NOTES_CALIBRATION_DIR points at a folder of sets:
//   <dir>/<set>/enroll.wav  the owner alone
//   <dir>/<set>/same.wav    the owner speaking something else
//   <dir>/<set>/other.wav   other voices only
//   <dir>/<set>/mixed.wav   owner and others taking turns
// For each set the test enrols on enroll.wav and prints, per file, every diarized speaker with its
// seconds and its cosine similarity to the print (lines starting with CALIB). It asserts nothing
// about the numbers: it is a measuring tool.

import XCTest
@testable import MeetingNotesCore

final class VoicePrintCalibrationTests: XCTestCase {
    func testPrintSimilaritiesForEverySet() async throws {
        guard let path = ProcessInfo.processInfo.environment["MEETING_NOTES_CALIBRATION_DIR"] else {
            throw XCTSkip("MEETING_NOTES_CALIBRATION_DIR is not set")
        }
        let root = URL(fileURLWithPath: path)
        let sets = try FileManager.default.contentsOfDirectory(atPath: path).sorted()
            .filter { FileManager.default.fileExists(atPath: root.appendingPathComponent($0 + "/enroll.wav").path) }
        XCTAssertFalse(sets.isEmpty)
        for set in sets {
            let dir = root.appendingPathComponent(set)
            let print = try await VoicePrintEnroller().enroll(audioURL: dir.appendingPathComponent("enroll.wav"))
            NSLog("CALIB %@ enrolled seconds=%.1f", set, print.seconds)
            let matcher = OwnerVoiceMatcher(print: print)
            for name in ["same", "other", "mixed"] {
                let url = dir.appendingPathComponent(name + ".wav")
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                let segments = try await SpeakerDiarizer.shared.segments(samples: try AudioIO.load16kMono(url))
                let similarities = matcher.similarities(in: segments)
                for (speaker, value) in similarities.sorted(by: { $0.key < $1.key }) {
                    let own = segments.filter { $0.speakerID == speaker }
                    let seconds = own.reduce(0) { $0 + ($1.end - $1.start) }
                    let perSegment = own.map { VoiceEmbedding.cosineSimilarity($0.embedding, print.embedding) }
                    NSLog("CALIB %@/%@ speaker=%@ seconds=%.1f similarity=%.3f segments=%d segMin=%.3f segMax=%.3f",
                          set, name, speaker, seconds, value, own.count, perSegment.min() ?? 0, perSegment.max() ?? 0)
                }
            }
        }
    }
}
