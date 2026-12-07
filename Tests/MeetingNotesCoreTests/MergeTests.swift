import XCTest
@testable import MeetingNotesCore

/// Owner matcher that marks fixed diarizer speaker IDs as the owner.
private struct FakeOwner: OwnerVoiceMatching {
    var ids: Set<String>
    func ownerSpeakerIDs(in segments: [SpeakerSegment]) -> Set<String> { ids }
}

private func word(_ w: String, _ s: Double, _ e: Double) -> TimedWord { TimedWord(word: w, start: s, end: e) }
private func seg(_ id: String, _ s: Double, _ e: Double) -> SpeakerSegment { SpeakerSegment(speakerID: id, start: s, end: e, embedding: []) }

final class MergeTests: XCTestCase {
    func testSentenceSplitsAtPunctuation() {
        let words = [word("Hola", 0, 0.3), word("mundo.", 0.3, 0.8), word("¿Qué", 0.9, 1.1), word("tal?", 1.1, 1.5),
                     word("Bien!", 1.6, 2.0), word("sí…", 2.0, 2.3), word("claro", 2.4, 2.8)]
        let sentences = TranscriptMerger.sentences(words).map { $0.map(\.word) }
        XCTAssertEqual(sentences, [["Hola", "mundo."], ["¿Qué", "tal?"], ["Bien!"], ["sí…"], ["claro"]])
    }

    func testSentenceSplitsAtPauseOverOneAndAHalfSeconds() {
        let split = TranscriptMerger.sentences([word("uno", 0, 0.5), word("dos", 2.1, 2.5)])
        XCTAssertEqual(split.count, 2)
        let kept = TranscriptMerger.sentences([word("uno", 0, 0.5), word("dos", 2.0, 2.5)])
        XCTAssertEqual(kept.count, 1, "a pause of exactly 1.5 s does not split")
    }

    func testFirstWordInGapBeforeSegmentStaysWithItsSentence() {
        // "Hola" starts before the diarizer's segment for speaker B and is nearer to A's segment.
        let segments = [seg("A", 0, 0.5), seg("B", 1.0, 4.0)]
        let words = [word("Hola", 0.6, 0.9), word("que", 1.0, 1.3), word("tal.", 1.3, 1.8)]
        XCTAssertEqual(TranscriptMerger.speaker(of: words, segments: segments), "B")
        let t = TranscriptMerger.merge(micWords: [], micSegments: nil, systemWords: words, systemSegments: segments,
                                       offsets: ChannelOffsets(mic: 0, system: 0), room: false, options: ProcessingOptions())
        XCTAssertEqual(t.turns.count, 1)
        XCTAssertEqual(t.turns[0].text, "Hola que tal.")
    }

    func testNearestSegmentWhenNoneOverlaps() {
        let segments = [seg("A", 0, 1), seg("B", 10, 11)]
        XCTAssertEqual(TranscriptMerger.speaker(of: [word("x", 8, 8.5)], segments: segments), "B")
        XCTAssertNil(TranscriptMerger.speaker(of: [word("x", 8, 8.5)], segments: []))
    }

    func testSentencesOrderedByStartKeepWholeSentencesWhenSpeakersOverlap() {
        let system = [word("Uno", 1.0, 1.5), word("dos", 1.5, 2.0), word("tres.", 2.0, 3.0), word("Cuatro.", 3.2, 4.0)]
        let mic = [word("Yo", 2.0, 2.5), word("hablo.", 2.5, 4.0)]
        let t = TranscriptMerger.merge(micWords: mic, micSegments: nil, systemWords: system,
                                       systemSegments: [seg("S", 0, 5)], offsets: ChannelOffsets(mic: 0, system: 0),
                                       room: false, options: ProcessingOptions())
        XCTAssertEqual(t.turns.map(\.text), ["Uno dos tres.", "Yo hablo.", "Cuatro."])
        XCTAssertEqual(t.turns.map(\.speaker), ["Persona 1", "Yo", "Persona 1"])
        XCTAssertEqual(t.turns.map(\.channel), [.system, .mic, .system])
    }

    func testSameSpeakerTurnsMergeWhenGapIsAtMostOneAndAHalfSeconds() {
        let seg = [seg("S", 0, 20)]
        func run(gap: Double) -> Transcript {
            let words = [word("Primero.", 0, 1), word("Segundo.", 1 + gap, 2 + gap)]
            return TranscriptMerger.merge(micWords: [], micSegments: nil, systemWords: words, systemSegments: seg,
                                          offsets: ChannelOffsets(mic: 0, system: 0), room: false, options: ProcessingOptions())
        }
        XCTAssertEqual(run(gap: 1.0).turns.map(\.text), ["Primero. Segundo."])
        XCTAssertEqual(run(gap: 1.5).turns.map(\.text), ["Primero. Segundo."])
        XCTAssertEqual(run(gap: 1.6).turns.count, 2)
    }

    func testChannelOffsetsShiftBothChannelsOntoOneTimeline() {
        XCTAssertEqual(ChannelOffsets(micStartOffset: 2), ChannelOffsets(mic: 2, system: 0))
        XCTAssertEqual(ChannelOffsets(micStartOffset: -0.5), ChannelOffsets(mic: 0, system: 0.5))
        let t = TranscriptMerger.merge(micWords: [word("Yo.", 1, 2)], micSegments: nil,
                                       systemWords: [word("Ella.", 1, 2)], systemSegments: [seg("S", 0, 5)],
                                       offsets: ChannelOffsets(micStartOffset: 2), room: false, options: ProcessingOptions())
        XCTAssertEqual(t.turns.map(\.start), [1, 3])
        XCTAssertEqual(t.turns.map(\.speaker), ["Persona 1", "Yo"])
    }

    func testSystemSpeakersNumberedInOrderOfAppearance() {
        let segments = [seg("zeta", 0, 2), seg("alfa", 3, 5)]
        let t = TranscriptMerger.merge(micWords: [], micSegments: nil,
                                       systemWords: [word("Uno.", 0, 1), word("Dos.", 3, 4), word("Tres.", 0.2, 0.9)],
                                       systemSegments: segments, offsets: ChannelOffsets(mic: 0, system: 0), room: false,
                                       options: ProcessingOptions())
        XCTAssertEqual(t.speakers, ["Persona 1", "Persona 2"])
        XCTAssertEqual(t.turns.first?.speaker, "Persona 1")
    }

    func testCallModeWithoutOwnerMatcherEveryMicWordIsTheOwner() {
        let micSegs = [seg("m1", 0, 2), seg("m2", 2, 4)]
        let t = TranscriptMerger.merge(micWords: [word("Hola.", 0, 1), word("Adiós.", 2.5, 3)], micSegments: micSegs,
                                       systemWords: [], systemSegments: nil, offsets: ChannelOffsets(mic: 0, system: 0),
                                       room: false, options: ProcessingOptions())
        XCTAssertEqual(Set(t.turns.map(\.speaker)), ["Yo"])
    }

    func testCallModeWithOwnerMatcherSplitsOwnerFromRoomVoices() {
        let micSegs = [seg("m1", 0, 2), seg("m2", 2, 4), seg("m3", 4, 6)]
        let options = ProcessingOptions(ownerVoice: FakeOwner(ids: ["m2"]))
        let t = TranscriptMerger.merge(micWords: [word("Primero.", 0, 1), word("Mio.", 2.5, 3), word("Tercero.", 4.5, 5)],
                                       micSegments: micSegs, systemWords: [word("Remoto.", 7, 8)],
                                       systemSegments: [seg("s", 6, 9)], offsets: ChannelOffsets(mic: 0, system: 0),
                                       room: false, options: options)
        XCTAssertEqual(t.turns.map(\.speaker), ["En la sala 1", "Yo", "En la sala 2", "Persona 1"])
        XCTAssertEqual(t.turns.map(\.channel), [.mic, .mic, .mic, .system])
    }

    func testRoomModeLabelsMicSpeakersAsRemoteExceptTheOwner() {
        let micSegs = [seg("a", 0, 2), seg("b", 2, 4), seg("c", 4, 6)]
        let words = [word("Uno.", 0.2, 1), word("Dos.", 2.2, 3), word("Tres.", 4.2, 5)]
        let plain = TranscriptMerger.merge(micWords: words, micSegments: micSegs, systemWords: [word("Ignorada.", 0, 1)],
                                           systemSegments: [seg("s", 0, 1)], offsets: ChannelOffsets(mic: 0, system: 0),
                                           room: true, options: ProcessingOptions())
        XCTAssertEqual(plain.turns.map(\.speaker), ["Persona 1", "Persona 2", "Persona 3"])
        XCTAssertFalse(plain.turns.contains { $0.text == "Ignorada." })
        let owned = TranscriptMerger.merge(micWords: words, micSegments: micSegs, systemWords: [], systemSegments: nil,
                                           offsets: ChannelOffsets(mic: 0, system: 0), room: true,
                                           options: ProcessingOptions(labels: SpeakerLabels(owner: "Paul"), ownerVoice: FakeOwner(ids: ["b"])))
        XCTAssertEqual(owned.turns.map(\.speaker), ["Persona 1", "Paul", "Persona 2"])
    }

    func testMarkdownUsesRenamedSpeakersAndTimestamps() {
        let session = MeetingSession(id: "x", title: "Weekly", startedAt: Date(timeIntervalSince1970: 0), duration: 125,
                                     speakerNames: ["Persona 1": "Santi"])
        let t = Transcript(speakers: ["Persona 1", "Yo"], turns: [
            TranscriptTurn(speaker: "Persona 1", start: 65, end: 70, text: "Hola.", channel: .system),
            TranscriptTurn(speaker: "Yo", start: 3700, end: 3705, text: "Chao.", channel: .mic)])
        let md = MarkdownExporter.transcriptMarkdown(t, session: session)
        XCTAssertTrue(md.hasPrefix("# Weekly\n\n"))
        XCTAssertTrue(md.contains("02:05"), "duration in the header")
        XCTAssertTrue(md.contains("**Santi** [01:05]: Hola.\n\n"))
        XCTAssertTrue(md.contains("**Yo** [61:40]: Chao."))
    }
}
