import XCTest
@testable import MeetingNotesCore

private struct SinkError: Error {}

private final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [RecorderEvent] = []
    func add(_ e: RecorderEvent) { lock.lock(); items.append(e); lock.unlock() }
    var failures: [String] {
        lock.lock(); defer { lock.unlock() }
        return items.compactMap { if case .failed(let t) = $0 { return t } else { return nil } }
    }
}

final class RecorderTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("mn-recorder-tests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// W4: when the system sink cannot be created, the mic sink that already exists is finished
    /// (its header patched, its handle closed) and the session is marked failed.
    func testStartFailureFinishesTheMicSinkThatWasCreated() throws {
        let store = SessionStore(root: root)
        let recorder = MeetingRecorder(store: store)
        var created: [ChannelSink] = []
        recorder.usesHardware = false
        recorder.sinkFactory = { url in
            if url.lastPathComponent == SessionFiles.system { throw SinkError() }
            let sink = try ChannelSink(url: url)
            created.append(sink)
            return sink
        }
        XCTAssertThrowsError(try recorder.start(title: nil, options: RecordingOptions(micDeviceID: nil, captureSystemAudio: true),
                                                onEvent: { _ in }))
        XCTAssertEqual(created.count, 1)
        // finish() closed the file: a second finish is a no-op, and appending after it never reaches disk.
        let sessions = store.list()
        XCTAssertEqual(sessions.first?.status, .failed)
        let mic = store.folder(for: sessions[0]).appendingPathComponent(SessionFiles.mic)
        created[0].writer.append([1, 2, 3])
        created[0].writer.finish()
        XCTAssertEqual(WavFile.sampleCount(at: mic), 0, "the writer was already closed by the catch")
    }

    /// C1: a write failure makes the recorder stop and finalize itself before .failed is emitted;
    /// a later stop() returns the finished session and a new recording can start.
    func testWriteFailureStopsTheRecorderAndAllowsANewRecording() async throws {
        let store = SessionStore(root: root)
        let recorder = MeetingRecorder(store: store)
        recorder.usesHardware = false
        var mic: ChannelSink?
        recorder.sinkFactory = { url in let s = try ChannelSink(url: url); mic = s; return s }
        let events = Events()
        let first = try recorder.start(title: nil, options: RecordingOptions(micDeviceID: nil, captureSystemAudio: false),
                                       onEvent: { events.add($0) })
        XCTAssertTrue(recorder.isRecording)
        mic!.writer.injectFailure("disk full")
        for _ in 0..<50 where events.failures.isEmpty { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertEqual(events.failures.count, 1)
        XCTAssertFalse(recorder.isRecording, "the recorder is finalized before .failed is reported")
        let saved = try store.load(id: first.id)
        XCTAssertEqual(saved.status, .recorded)
        XCTAssertTrue(saved.errorMessage?.contains("disk full") == true, saved.errorMessage ?? "nil")
        let stopped = try await recorder.stop()
        XCTAssertEqual(stopped.id, first.id)
        do { _ = try await recorder.stop(); XCTFail("second stop must throw") } catch {}
        let second = try recorder.start(title: nil, options: RecordingOptions(micDeviceID: nil, captureSystemAudio: false),
                                        onEvent: { _ in })
        XCTAssertNotEqual(second.id, first.id)
        _ = try await recorder.stop()
    }
}
