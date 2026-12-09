// SpeakerRenameTests.swift
//
// Naming speakers changes the transcript, the minutes and the decisions map, whole names only.

import XCTest
@testable import MeetingNotesCore

final class SpeakerRenameTests: XCTestCase {
    func testReplacesWholeNamesOnly() {
        let text = "Persona 1 y Persona 10 hablaron; **Persona 1** decide. Personas 1"
        XCTAssertEqual(SpeakerRename.apply(["Persona 1": "Santi"], to: text),
                       "Santi y Persona 10 hablaron; **Santi** decide. Personas 1")
    }

    func testSwapsTwoNamesInOnePass() {
        XCTAssertEqual(SpeakerRename.apply(["Ana": "Luz", "Luz": "Ana"], to: "Ana habla con Luz"), "Luz habla con Ana")
    }

    func testIgnoresEmptyAndUnchangedNames() {
        XCTAssertEqual(SpeakerRename.apply(["": "x", "Ana": "Ana", "Yo": ""], to: "Yo y Ana"), "Yo y Ana")
    }

    func testChangesUseTheShownNames() {
        let session = MeetingSession(id: "s", title: "t", startedAt: Date(), speakerNames: ["Persona 1": "Santi"])
        XCTAssertEqual(SpeakerRename.changes(from: session, to: ["Persona 1": "Santiago", "Persona 2": "Luz", "Yo": ""]),
                       ["Santi": "Santiago", "Persona 2": "Luz"])
        XCTAssertEqual(SpeakerRename.changes(from: session, to: ["Persona 1": " "]), ["Santi": "Persona 1"],
                       "an empty name restores the label")
    }

    func testStoreRewritesTranscriptMinutesAndMap() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rename-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(root: root)
        let session = MeetingSession(id: "s1", title: "Sync", startedAt: Date(timeIntervalSince1970: 0), duration: 60)
        try store.save(session)
        let folder = store.folder(for: session)
        let transcript = Transcript(speakers: ["Yo", "Persona 1", "Persona 2"], turns: [
            TranscriptTurn(speaker: "Persona 1", start: 1, end: 2, text: "Hola", channel: .system),
            TranscriptTurn(speaker: "Persona 2", start: 3, end: 4, text: "Buenas", channel: .system),
        ])
        try JSONEncoder().encode(transcript).write(to: folder.appendingPathComponent(SessionFiles.transcriptJSON))
        try "# Minuta\n\n- Persona 1 envía el informe a Persona 2\n- Persona 10 no estaba\n"
            .write(to: folder.appendingPathComponent(SessionFiles.minutes), atomically: true, encoding: .utf8)
        let insights = MeetingInsights(
            topics: [.init(id: "t", title: "Informe de Persona 1", summary: "s")],
            decisions: [.init(id: "d", text: "Persona 2 aprueba", madeBy: "Persona 2")],
            tasks: [.init(id: "a", text: "Enviar", owner: "Persona 1")])
        try JSONEncoder().encode(insights).write(to: folder.appendingPathComponent(SessionFiles.insights))

        let saved = try store.renameSpeakers(["Persona 1": "Santi", "Persona 2": "  Luz "], in: session)
        XCTAssertEqual(saved.speakerNames, ["Persona 1": "Santi", "Persona 2": "Luz"])
        XCTAssertEqual(try store.load(id: "s1").speakerNames, ["Persona 1": "Santi", "Persona 2": "Luz"])
        let minutes = try String(contentsOf: folder.appendingPathComponent(SessionFiles.minutes), encoding: .utf8)
        XCTAssertEqual(minutes, "# Minuta\n\n- Santi envía el informe a Luz\n- Persona 10 no estaba\n")
        let map = try XCTUnwrap(store.insights(for: saved))
        XCTAssertEqual(map.topics[0].title, "Informe de Santi")
        XCTAssertEqual(map.decisions[0].text, "Luz aprueba")
        XCTAssertEqual(map.decisions[0].madeBy, "Luz")
        XCTAssertEqual(map.tasks[0].owner, "Santi")
        let transcriptMD = try String(contentsOf: folder.appendingPathComponent(SessionFiles.transcriptMarkdown), encoding: .utf8)
        XCTAssertTrue(transcriptMD.contains("**Santi** [00:01]: Hola"))
        XCTAssertTrue(transcriptMD.contains("**Luz** [00:03]: Buenas"))

        // Clearing a name brings the label back everywhere.
        let restored = try store.renameSpeakers(["Persona 1": ""], in: saved)
        XCTAssertEqual(restored.speakerNames, ["Persona 2": "Luz"])
        let back = try String(contentsOf: folder.appendingPathComponent(SessionFiles.minutes), encoding: .utf8)
        XCTAssertEqual(back, "# Minuta\n\n- Persona 1 envía el informe a Luz\n- Persona 10 no estaba\n")
        XCTAssertEqual(store.insights(for: restored)?.tasks[0].owner, "Persona 1")
    }

    func testANewNameThatHoldsTheOldOneIsNotDoubled() {
        XCTAssertEqual(SpeakerRename.apply(["Ana": "Ana María"], to: "Ana María y Ana"), "Ana María y Ana María")
    }

    func testDecomposedAccentsStillMatch() {
        XCTAssertEqual(SpeakerRename.apply(["José": "Pepe"], to: "Jose\u{301} habla"), "Pepe habla")
    }

    func testTwoSpeakersCannotShareAName() throws {
        XCTAssertEqual(SpeakerRename.duplicate(speakers: ["Persona 1", "Persona 2"], current: [:], names: ["Persona 1": "persona 2"]), "Persona 2")
        XCTAssertEqual(SpeakerRename.duplicate(speakers: ["Persona 1", "Persona 2"], current: [:], names: ["Persona 1": "Ana", "Persona 2": "Ana"]), "Ana")
        XCTAssertNil(SpeakerRename.duplicate(speakers: ["Persona 1", "Persona 2"], current: ["Persona 2": "Ana"], names: ["Persona 1": "Ana", "Persona 2": "Luz"]))

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rename-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(root: root)
        let session = MeetingSession(id: "s3", title: "Sync", startedAt: Date())
        try store.save(session)
        let minutesURL = store.folder(for: session).appendingPathComponent(SessionFiles.minutes)
        try "Persona 1 y Persona 2".write(to: minutesURL, atomically: true, encoding: .utf8)
        try JSONEncoder().encode(Transcript(speakers: ["Persona 1", "Persona 2"], turns: []))
            .write(to: store.folder(for: session).appendingPathComponent(SessionFiles.transcriptJSON))
        XCTAssertThrowsError(try store.renameSpeakers(["Persona 1": "Persona 2"], in: session))
        XCTAssertEqual(try String(contentsOf: minutesURL, encoding: .utf8), "Persona 1 y Persona 2", "nothing is rewritten")
        XCTAssertEqual(try store.load(id: "s3").speakerNames, [:])
    }

    func testTheMermaidMapIsDrawnAgainWithEscapedNames() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rename-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(root: root)
        let session = MeetingSession(id: "s4", title: "Sync", startedAt: Date())
        try store.save(session)
        let folder = store.folder(for: session)
        let insights = MeetingInsights(topics: [.init(id: "t", title: "Plan", summary: "s")],
                                       tasks: [.init(id: "a", text: "Enviar el informe", owner: "Persona 1", topicID: "t")])
        try JSONEncoder().encode(insights).write(to: folder.appendingPathComponent(SessionFiles.insights))
        let minutes = InsightsMermaid.appending(to: "# Minuta\n\n- Persona 1 envía el informe\n", insights: insights, spanish: true) + "\n"
        try minutes.write(to: folder.appendingPathComponent(SessionFiles.minutes), atomically: true, encoding: .utf8)

        try store.renameSpeakers(["Persona 1": "Ana \"La Jefa\" [PM]"], in: session)
        let renamedMap = try XCTUnwrap(store.insights(for: session))
        let expected = InsightsMermaid.appending(to: "# Minuta\n\n- Ana \"La Jefa\" [PM] envía el informe\n",
                                                 insights: renamedMap, spanish: true) + "\n"
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(SessionFiles.minutes), encoding: .utf8), expected)
        XCTAssertTrue(expected.contains("#quot;La Jefa#quot;"))
        XCTAssertFalse(expected.contains("Ana \"La Jefa\" [PM]\"]"), "the raw name never lands in a Mermaid label")
    }

    func testNothingChangesWhenTheNamesAreTheSame() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rename-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(root: root)
        let session = MeetingSession(id: "s2", title: "Sync", startedAt: Date(), speakerNames: ["Persona 1": "Ana"])
        try store.save(session)
        let minutesURL = store.folder(for: session).appendingPathComponent(SessionFiles.minutes)
        try "Ana".write(to: minutesURL, atomically: true, encoding: .utf8)
        let before = try FileManager.default.attributesOfItem(atPath: minutesURL.path)[.modificationDate] as? Date
        XCTAssertEqual(try store.renameSpeakers(["Persona 1": "Ana"], in: session), session)
        let after = try FileManager.default.attributesOfItem(atPath: minutesURL.path)[.modificationDate] as? Date
        XCTAssertEqual(before, after)
    }
}
