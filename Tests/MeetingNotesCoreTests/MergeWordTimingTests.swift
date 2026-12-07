import XCTest
@testable import MeetingNotesCore

/// Word timings carried by transcript turns (used to highlight the word being played).
final class MergeWordTimingTests: XCTestCase {
    private func word(_ w: String, _ s: Double, _ e: Double) -> TimedWord { TimedWord(word: w, start: s, end: e) }

    private func sampleTranscript() -> (Transcript, Int) {
        let mic = [word("Hola,", 0.0, 0.4), word("¿listos?", 0.5, 1.0), word("Sí", 1.4, 1.6), word("claro.", 1.6, 2.0)]
        let system = [word("Empecemos", 0.2, 0.9), word("ya.", 0.9, 1.2), word("Primer", 5.0, 5.4), word("punto", 5.4, 5.9)]
        let segments = [SpeakerSegment(speakerID: "A", start: 0, end: 10, embedding: [])]
        let t = TranscriptMerger.merge(micWords: mic, micSegments: nil, systemWords: system, systemSegments: segments,
                                       offsets: ChannelOffsets(micStartOffset: 1.5), room: false, options: ProcessingOptions())
        return (t, mic.count + system.count)
    }

    func testEveryTurnCarriesItsWordsOrderedAndInsideTheTurn() {
        let (t, total) = sampleTranscript()
        XCTAssertFalse(t.turns.isEmpty)
        var count = 0
        for turn in t.turns {
            let words = try? XCTUnwrap(turn.words)
            XCTAssertNotNil(words)
            guard let words else { continue }
            count += words.count
            XCTAssertFalse(words.isEmpty)
            XCTAssertEqual(words.first?.start, turn.start)
            XCTAssertEqual(words.last?.end, turn.end)
            for (a, b) in zip(words, words.dropFirst()) { XCTAssertLessThanOrEqual(a.start, b.start) }
            for w in words {
                XCTAssertGreaterThanOrEqual(w.start, turn.start)
                XCTAssertLessThanOrEqual(w.end, turn.end)
            }
        }
        XCTAssertEqual(count, total, "every recognized word appears in exactly one turn")
    }

    func testJoiningTheWordsReproducesTheTurnText() {
        let (t, _) = sampleTranscript()
        for turn in t.turns {
            XCTAssertEqual(turn.words?.map(\.text).joined(separator: " "), turn.text)
        }
    }

    func testWordsAreOnTheMeetingTimeline() {
        // The mic starts 1.5 s after the system channel: its word at 0.0 is heard at 1.5.
        let (t, _) = sampleTranscript()
        let first = t.turns.flatMap { $0.words ?? [] }.first { $0.text == "Hola," }
        XCTAssertEqual(first?.start ?? -1, 1.5, accuracy: 1e-9)
    }

    func testWordsSurviveJSONRoundTrip() throws {
        let (t, _) = sampleTranscript()
        let data = try JSONEncoder().encode(t)
        XCTAssertEqual(try JSONDecoder().decode(Transcript.self, from: data), t)
    }
}
