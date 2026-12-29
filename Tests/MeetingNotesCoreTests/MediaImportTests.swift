import AVFoundation
import XCTest
@testable import MeetingNotesCore

/// A session created from an audio or video file instead of a live recording.
final class MediaImportTests: XCTestCase {
    private var root: URL!
    private var store: SessionStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("import-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = SessionStore(root: root.appendingPathComponent("Sessions"))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    // MARK: Helpers

    private func fixture(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil))
    }

    /// A stereo file (WAV or AAC, by its extension) with a 440 Hz tone on both channels.
    private func writeTone(_ name: String, rate: Double = 44_100, seconds: Double = 2) throws -> URL {
        let url = root.appendingPathComponent(name)
        let isWav = url.pathExtension == "wav"
        var settings: [String: Any] = [AVFormatIDKey: isWav ? kAudioFormatLinearPCM : kAudioFormatMPEG4AAC,
                                       AVSampleRateKey: rate, AVNumberOfChannelsKey: 2]
        if isWav { settings[AVLinearPCMBitDepthKey] = 24 }
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = Int(seconds * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for channel in 0..<2 {
            let p = buffer.floatChannelData![channel]
            for i in 0..<frames { p[i] = 0.4 * Float(sin(2 * Double.pi * 440 * Double(i) / rate)) }
        }
        try file.write(from: buffer)
        return url
    }

    /// Imports the file and checks everything a session needs to be processed and played.
    private func assertImports(_ source: URL, title: String, line: UInt = #line) async throws {
        let before = try Data(contentsOf: source)
        let session = try await MediaImporter.importFile(source, into: store)

        XCTAssertEqual(session.title, title, line: line)
        XCTAssertEqual(session.sourceFileName, source.lastPathComponent, line: line)
        XCTAssertEqual(session.status, .recorded, line: line)
        XCTAssertEqual(session.duration, 2, accuracy: 0.15, line: line)
        XCTAssertNil(session.micDeviceName, line: line)
        // What was returned is what is stored, and it is listed.
        let stored = try store.load(id: session.id)
        XCTAssertEqual(stored.sourceFileName, session.sourceFileName, line: line)
        XCTAssertEqual(stored.status, .recorded, line: line)
        XCTAssertEqual(stored.duration, session.duration, accuracy: 0.001, line: line)
        XCTAssertTrue(store.list().contains { $0.id == session.id }, line: line)

        // The audio is the recorder's own format: 16 kHz mono 16-bit with a correct header.
        let mic = store.folder(for: session).appendingPathComponent(SessionFiles.mic)
        let file = try AVAudioFile(forReading: mic)
        XCTAssertEqual(file.fileFormat.sampleRate, 16_000, line: line)
        XCTAssertEqual(file.fileFormat.channelCount, 1, line: line)
        XCTAssertEqual(Int(file.length), WavFile.sampleCount(at: mic), line: line)
        XCTAssertFalse(try WavFile.repair(mic), "the header must already be right", line: line)
        let samples = try AudioIO.load16kMono(mic)
        XCTAssertGreaterThan(AudioIO.meanDBFS(samples), -40, line: line)
        let middle = samples[8_000..<24_000]
        let crossings = zip(middle, middle.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        XCTAssertEqual(Double(crossings), 440, accuracy: 4, "pitch and speed must not change", line: line)
        // Room mode: no system channel, so the speakers in the file are separated.
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.folder(for: session).appendingPathComponent(SessionFiles.system).path), line: line)
        XCTAssertEqual(try Data(contentsOf: source), before, "the original file is only read", line: line)
    }

    private func assertFails(_ source: URL, with expected: MediaImportError, line: UInt = #line) async {
        do {
            _ = try await MediaImporter.importFile(source, into: store)
            XCTFail("the import should fail", line: line)
        } catch {
            XCTAssertEqual(error as? MediaImportError, expected, line: line)
        }
        XCTAssertTrue(store.list().isEmpty, "a failed import leaves no session", line: line)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: store.root.path)) ?? [], [], line: line)
    }

    // MARK: Formats

    func testImportsMP3() async throws { try await assertImports(fixture("import-tone.mp3"), title: "import-tone") }

    func testImportsWAV() async throws { try await assertImports(writeTone("Reunión de equipo.wav", rate: 48_000), title: "Reunión de equipo") }

    func testImportsM4A() async throws { try await assertImports(writeTone("Nota de voz.m4a"), title: "Nota de voz") }

    func testImportsTheAudioOfAVideo() async throws { try await assertImports(fixture("import-video.mp4"), title: "import-video") }

    // MARK: Behaviour

    func testReportsProgressUpToOne() async throws {
        let seen = Seen()
        _ = try await MediaImporter.importFile(writeTone("a.wav", seconds: 20), into: store) { seen.add($0) }
        let values = seen.values
        XCTAssertEqual(values.last, 1)
        XCTAssertGreaterThan(values.count, 1)
        XCTAssertEqual(values, values.sorted())
    }

    func testTwoImportsOfOneFileAreTwoSessions() async throws {
        let url = try writeTone("a.wav")
        let first = try await MediaImporter.importFile(url, into: store)
        let second = try await MediaImporter.importFile(url, into: store)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(store.list().count, 2)
    }

    func testAVideoWithoutSoundIsRefused() async throws {
        await assertFails(try fixture("import-silent-video.mp4"), with: .noAudio("import-silent-video.mp4"))
    }

    func testAFileThatIsNotMediaIsRefused() async throws {
        let url = root.appendingPathComponent("notes.mp3")
        try Data("this is not audio".utf8).write(to: url)
        await assertFails(url, with: .unreadable("notes.mp3"))
    }

    func testAMissingFileIsRefused() async {
        await assertFails(root.appendingPathComponent("gone.wav"), with: .unreadable("gone.wav"))
    }

    /// Sessions written before imports existed have no sourceFileName.
    func testSessionsWithoutASourceStillLoad() throws {
        let created = try store.create(title: "Grabada")
        XCTAssertEqual(created.status, .recording)
        XCTAssertNil(created.sourceFileName)
        let json = try String(contentsOf: store.folder(for: created).appendingPathComponent(SessionFiles.session), encoding: .utf8)
        XCTAssertFalse(json.contains("sourceFileName"))
        XCTAssertNil(try store.load(id: created.id).sourceFileName)
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Double] = []
        func add(_ v: Double) { lock.lock(); stored.append(v); lock.unlock() }
        var values: [Double] { lock.lock(); defer { lock.unlock() }; return stored }
    }
}
