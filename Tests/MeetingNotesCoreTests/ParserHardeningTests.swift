import XCTest
@testable import MeetingNotesCore

/// Time fields of the model's JSON: hostile values must never reach the UI, real numbers must survive.
final class ParserHardeningTests: XCTestCase {
    private func starts(_ values: [String]) -> [Double?] {
        let topics = values.enumerated().map { "{\"title\":\"t\($0.offset)\",\"start\":\($0.element)}" }.joined(separator: ",")
        return MinutesOutputParser.parse(json: "{\"topics\":[\(topics)]}")?.topics.map(\.start) ?? []
    }

    func testNonFiniteNegativeAndAbsurdTimesAreRejected() {
        let result = starts(["\"nan\"", "\"inf\"", "1e30", "-5", "\"-5\"", "\"99999:00\""])
        XCTAssertEqual(result.count, 6)
        for value in result { XCTAssertNil(value) }
    }

    func testZeroAndOneSurviveButBooleansAreRejected() {
        let result = starts(["0", "1", "true", "false", "\"1:30\""])
        XCTAssertEqual(result.count, 5)
        XCTAssertEqual(result[0], 0)
        XCTAssertEqual(result[1], 1)
        XCTAssertNil(result[2])
        XCTAssertNil(result[3])
        XCTAssertEqual(result[4], 90)
    }
}
