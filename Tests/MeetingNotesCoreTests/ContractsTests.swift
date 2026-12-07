import XCTest
@testable import MeetingNotesCore

final class ContractsTests: XCTestCase {
    func testDefaultLabelsAreSpanish() {
        let labels = SpeakerLabels()
        XCTAssertEqual(labels.owner, "Yo")
        XCTAssertEqual(labels.remotePrefix, "Persona")
    }
}
