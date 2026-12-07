import XCTest
@testable import MeetingNotesCore

final class PipelineStatusTests: XCTestCase {
    /// W1: a rename saved while processing runs survives the status saves; only status and error change.
    func testStatusSaveKeepsTitleAndSpeakerNamesEditedMeanwhile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mn-status-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(root: root)
        let processor = MeetingProcessor(store: store)
        let snapshot = try store.create(title: "Planning")      // what process(_:) received
        var edited = snapshot
        edited.title = "Planning with Santi"
        edited.speakerNames = ["Persona 1": "Santi"]
        try store.save(edited)                                   // the owner renames during the run

        try processor.saveStatus(.processed, error: nil, for: snapshot)
        var loaded = try store.load(id: snapshot.id)
        XCTAssertEqual(loaded.status, .processed)
        XCTAssertEqual(loaded.title, "Planning with Santi")
        XCTAssertEqual(loaded.speakerNames, ["Persona 1": "Santi"])

        try processor.saveStatus(.failed, error: "boom", for: snapshot)
        loaded = try store.load(id: snapshot.id)
        XCTAssertEqual(loaded.status, .failed)
        XCTAssertEqual(loaded.errorMessage, "boom")
        XCTAssertEqual(loaded.speakerNames, ["Persona 1": "Santi"])
    }
}
