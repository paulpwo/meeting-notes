import XCTest
@testable import MeetingNotesCore

private final class Clock: @unchecked Sendable {
    var date: Date
    init(_ d: Date) { date = d }
}

final class SessionStoreTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("mn-session-tests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: 30))!
    }

    func testIdsAreMinuteStampsWithSuffixWhenTaken() throws {
        let clock = Clock(date(2026, 12, 7, 12, 27))
        let store = SessionStore(root: root, now: { clock.date })
        XCTAssertEqual(try store.create(title: nil).id, "2026-12-07_1227")
        XCTAssertEqual(try store.create(title: nil).id, "2026-12-07_1227-2")
        XCTAssertEqual(try store.create(title: "Third").id, "2026-12-07_1227-3")
        clock.date = date(2026, 12, 7, 12, 28)
        XCTAssertEqual(try store.create(title: nil).id, "2026-12-07_1228")
    }

    func testSessionJSONUsesISO8601DatesAndRoundTrips() throws {
        let store = SessionStore(root: root, now: { self.date(2026, 12, 7, 9, 5) })
        var s = try store.create(title: "Planning")
        s.speakerNames = ["Persona 1": "Santi"]
        s.micStartOffset = 0.25
        try store.save(s)
        let raw = try String(contentsOf: store.folder(for: s).appendingPathComponent("session.json"), encoding: .utf8)
        XCTAssertTrue(raw.contains("\"startedAt\" : \"20"), raw)
        XCTAssertTrue(raw.contains("T") && raw.contains("Z\""), "ISO-8601 with time and zone")
        let loaded = try store.load(id: s.id)
        XCTAssertEqual(loaded.title, "Planning")
        XCTAssertEqual(loaded.speakerNames["Persona 1"], "Santi")
        XCTAssertEqual(loaded.micStartOffset, 0.25)
        XCTAssertEqual(loaded.startedAt.timeIntervalSince1970, s.startedAt.timeIntervalSince1970, accuracy: 1)
    }

    func testListIsNewestFirstAndSkipsFoldersWithoutReadableSessionJSON() throws {
        let clock = Clock(date(2026, 12, 1, 10, 0))
        let store = SessionStore(root: root, now: { clock.date })
        var ids: [String] = []
        for day in [1, 3, 2] {
            clock.date = date(2026, 12, day, 10, 0)
            var s = try store.create(title: "d\(day)")
            s.status = .processed
            try store.save(s)
            ids.append(s.id)
        }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("stray"), withIntermediateDirectories: true)
        let broken = root.appendingPathComponent("broken")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try "{ nope".write(to: broken.appendingPathComponent("session.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(store.list().map(\.title), ["d3", "d2", "d1"])
    }

    func testCrashedRecordingBecomesRecordedAndZeroSizeWavHeaderIsRepaired() throws {
        let store = SessionStore(root: root, now: { self.date(2026, 12, 7, 12, 27) })
        let s = try store.create(title: "Crashed")   // status stays recording: the recorder never finished
        let folder = store.folder(for: s)
        // A WAV as the recorder leaves it after a crash: header sizes still zero, 3 s of audio after it.
        let mic = folder.appendingPathComponent("mic.wav")
        var data = WavFile.header(dataBytes: 0)
        data.append(Data(count: 48_000 * 2 / 1))   // 48 000 samples of silence = 3 s
        try data.write(to: mic)
        let system = folder.appendingPathComponent("system.wav")
        var sdata = WavFile.header(dataBytes: 0)
        sdata.append(Data(count: 32_000 * 2))
        try sdata.write(to: system)

        let loaded = try store.load(id: s.id)
        XCTAssertEqual(loaded.status, .recorded)
        XCTAssertEqual(loaded.duration, 3.0, accuracy: 0.001)
        let samples = try AudioIO.load16kMono(mic)
        XCTAssertEqual(samples.count, 48_000, "the repaired header lets Core Audio read the whole file")
        XCTAssertEqual(try store.load(id: s.id).status, .recorded, "the repair is saved")
    }

    func testActiveRecordingIsNotTreatedAsCrashed() throws {
        let store = SessionStore(root: root)
        let s = try store.create(title: "Live")
        store.markActive(s.id)
        XCTAssertEqual(try store.load(id: s.id).status, .recording)
        store.markInactive(s.id)
        XCTAssertEqual(try store.load(id: s.id).status, .recorded)
    }

    func testTranscriptDecodesFromTranscriptJSON() throws {
        let store = SessionStore(root: root)
        let s = try store.create(title: "T")
        XCTAssertNil(store.transcript(for: s))
        let t = Transcript(speakers: ["Yo"], turns: [TranscriptTurn(speaker: "Yo", start: 0, end: 1, text: "Hola.", channel: .mic)])
        try JSONEncoder().encode(t).write(to: store.folder(for: s).appendingPathComponent("transcript.json"))
        XCTAssertEqual(store.transcript(for: s), t)
    }

    func testPathTraversalIsRejected() {
        XCTAssertThrowsError(try SessionStore(root: root).load(id: "../etc"))
    }
}
