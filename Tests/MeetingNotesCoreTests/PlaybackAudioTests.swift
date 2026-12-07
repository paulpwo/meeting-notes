import AVFoundation
import XCTest
@testable import MeetingNotesCore

/// playback.m4a: the raw mic and the system channel mixed on the meeting timeline.
final class PlaybackAudioTests: XCTestCase {
    private var root: URL!
    private var store: SessionStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("playback-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = SessionStore(root: root)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    // MARK: Helpers

    /// A tone of `toneSeconds` at the start of a `totalSeconds` mono 16-bit WAV.
    private func writeWav(_ name: String, in folder: URL, rate: Double, freq: Double, amplitude: Float,
                          toneSeconds: Double, totalSeconds: Double) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        let file = try AVAudioFile(forWriting: folder.appendingPathComponent(name), settings: settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = Int(totalSeconds * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        let p = buffer.floatChannelData![0]
        for i in 0..<frames {
            p[i] = Double(i) / rate < toneSeconds ? amplitude * Float(sin(2 * Double.pi * freq * Double(i) / rate)) : 0
        }
        try file.write(from: buffer)
    }

    private func makeSession(offset: Double, mic: (Float, Double, Double, Double), system: (Float, Double, Double, Double)?,
                             micRate: Double = 48_000) throws -> (MeetingSession, URL) {
        var session = try store.create(title: "t")
        session.micStartOffset = offset
        session.status = .recorded
        try store.save(session)
        let folder = store.folder(for: session)
        try writeWav(SessionFiles.mic, in: folder, rate: micRate, freq: 440, amplitude: mic.0, toneSeconds: mic.1, totalSeconds: mic.2)
        if let system {
            try writeWav(SessionFiles.system, in: folder, rate: 16_000, freq: 880, amplitude: system.0, toneSeconds: system.1, totalSeconds: system.2)
        }
        return (session, folder)
    }

    /// Decoded samples of the m4a (at its own sample rate) and that rate.
    private func decode(_ url: URL) throws -> ([Float], Double) {
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return (Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))), file.processingFormat.sampleRate)
    }

    private func rms(_ samples: [Float], rate: Double, from: Double, to: Double) -> Float {
        let slice = samples[Int(from * rate)..<min(samples.count, Int(to * rate))]
        return Float((slice.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, slice.count))).squareRoot())
    }

    // MARK: Tests

    func testMixesBothChannelsOnTheMeetingTimeline() async throws {
        // Timeline 0 = system's first sample. The mic starts 1.5 s later.
        // system: 0.3 amplitude tone for 1 s in a 2 s file  -> timeline 0.0-1.0 (file ends at 2.0)
        // mic:    0.6 amplitude tone for 2 s in a 4 s file  -> timeline 1.5-3.5 (file ends at 5.5)
        let (session, folder) = try makeSession(offset: 1.5, mic: (0.6, 2, 4, 0), system: (0.3, 1, 2, 0))
        let url = try await PlaybackAudio.ensure(for: session, store: store)
        XCTAssertEqual(url, folder.appendingPathComponent(SessionFiles.playback))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        let (samples, rate) = try decode(url)
        XCTAssertEqual(Double(samples.count) / rate, 5.5, accuracy: 0.05, "duration equals the timeline length")

        let systemTone = rms(samples, rate: rate, from: 0.1, to: 0.9)
        let gap = rms(samples, rate: rate, from: 1.15, to: 1.4)
        let micTone = rms(samples, rate: rate, from: 1.7, to: 3.3)
        let tail = rms(samples, rate: rate, from: 3.7, to: 5.3)
        XCTAssertGreaterThan(systemTone, 0.05, "system tone is at the start of the timeline")
        XCTAssertLessThan(gap, 0.01, "nothing plays between the system tone and the mic tone")
        XCTAssertGreaterThan(micTone, 0.1, "mic tone starts 1.5 s after the system channel")
        XCTAssertGreaterThan(micTone, systemTone * 1.5, "relative levels are kept (0.6 vs 0.3)")
        XCTAssertLessThan(tail, 0.01)

        let peak = samples.map { abs($0) }.max() ?? 0
        XCTAssertLessThan(peak, 1.0, "no sample at or above 0 dBFS")
        XCTAssertEqual(peak, 0.89, accuracy: 0.08, "peak-normalised to about -1 dBFS")
    }

    func testLoudOverlappingChannelsDoNotClip() async throws {
        let (session, _) = try makeSession(offset: 0, mic: (1.0, 2, 2, 0), system: (1.0, 2, 2, 0), micRate: 16_000)
        let url = try await PlaybackAudio.ensure(for: session, store: store)
        let (samples, _) = try decode(url)
        XCTAssertLessThan(samples.map { abs($0) }.max() ?? 0, 1.0)
    }

    func testRoomModeUsesTheMicrophoneOnly() async throws {
        let (session, folder) = try makeSession(offset: 0, mic: (0.5, 1, 2, 0), system: nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(SessionFiles.system).path))
        let url = try await PlaybackAudio.ensure(for: session, store: store)
        let (samples, rate) = try decode(url)
        XCTAssertEqual(Double(samples.count) / rate, 2.0, accuracy: 0.05)
        XCTAssertGreaterThan(rms(samples, rate: rate, from: 0.1, to: 0.9), 0.1)
        XCTAssertLessThan(rms(samples, rate: rate, from: 1.2, to: 1.9), 0.01)
    }

    func testSecondCallDoesNotRewriteButNewerRecordingsDo() async throws {
        let (session, folder) = try makeSession(offset: 0, mic: (0.5, 1, 2, 0), system: (0.5, 1, 2, 0))
        let url = try await PlaybackAudio.ensure(for: session, store: store)
        // Pin the build time after the format epoch so the test does not depend on the wall clock.
        let pinned = max(Date(), PlaybackAudio.formatEpoch).addingTimeInterval(3600)
        try FileManager.default.setAttributes([.modificationDate: pinned], ofItemAtPath: url.path)
        let first = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as! Date
        _ = try await PlaybackAudio.ensure(for: session, store: store)
        let second = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as! Date
        XCTAssertEqual(first, second, "an up-to-date file is left alone")

        try FileManager.default.setAttributes([.modificationDate: pinned.addingTimeInterval(60)],
                                              ofItemAtPath: folder.appendingPathComponent(SessionFiles.mic).path)
        _ = try await PlaybackAudio.ensure(for: session, store: store)
        let third = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as! Date
        XCTAssertNotEqual(third, first, "a recording newer than playback.m4a rebuilds it")
    }

    func testConcurrentCallsShareOneCreation() async throws {
        let (session, _) = try makeSession(offset: 0.5, mic: (0.5, 1, 3, 0), system: (0.5, 1, 3, 0))
        let store = self.store!
        let urls = try await withThrowingTaskGroup(of: URL.self) { group in
            for _ in 0..<4 { group.addTask { try await PlaybackAudio.ensure(for: session, store: store) } }
            var all: [URL] = []
            for try await u in group { all.append(u) }
            return all
        }
        XCTAssertEqual(Set(urls).count, 1)
        let (samples, rate) = try decode(urls[0])
        XCTAssertEqual(Double(samples.count) / rate, 3.5, accuracy: 0.05)
    }

    /// Writes a 16 kHz mono WAV of `totalSeconds` with a 5 ms burst at each click time.
    private func writeClicks(_ name: String, in folder: URL, at times: [Double], totalSeconds: Double) throws {
        let rate = 16_000.0
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        let file = try AVAudioFile(forWriting: folder.appendingPathComponent(name), settings: settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = Int(totalSeconds * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        let p = buffer.floatChannelData![0]
        for i in 0..<frames { p[i] = 0 }
        for t in times { for i in 0..<80 { p[Int(t * rate) + i] = i % 2 == 0 ? 0.8 : -0.8 } }
        try file.write(from: buffer)
    }

    /// A 16 kHz file (every real recording) must keep its timing across 30 s chunk borders.
    func testClicksStayOnTheTimelineAcrossChunks() async throws {
        let clicks = [5.0, 35.0, 65.0]
        let (session, folder) = try makeSession(offset: 0, mic: (0, 0, 1, 0), system: nil, micRate: 16_000)
        try writeClicks(SessionFiles.system, in: folder, at: clicks, totalSeconds: 70)
        let url = try await PlaybackAudio.ensure(for: session, store: store)
        let (samples, rate) = try decode(url)
        XCTAssertEqual(Double(samples.count) / rate, 70, accuracy: 0.1)
        for click in clicks {
            let lo = Int((click - 1) * rate), hi = min(samples.count, Int((click + 1) * rate))
            let loudest = (lo..<hi).max { abs(samples[$0]) < abs(samples[$1]) }!
            let peak = abs(samples[loudest])
            XCTAssertGreaterThan(peak, 0.2, "a click is audible near \(click) s")
            let first = try XCTUnwrap((lo..<hi).first { abs(samples[$0]) > peak * 0.5 }, "click at \(click) s")
            XCTAssertEqual(Double(first) / rate, click, accuracy: 0.02, "click at \(click) s")
        }
    }

    /// A very quiet input must not be amplified into the owner's ears.
    func testVeryQuietInputStaysQuiet() async throws {
        let (session, _) = try makeSession(offset: 0, mic: (0.0005, 2, 2, 0), system: nil, micRate: 16_000)
        let url = try await PlaybackAudio.ensure(for: session, store: store)
        let (samples, _) = try decode(url)
        XCTAssertLessThan(samples.map { abs($0) }.max() ?? 0, 0.1, "gain is capped, peak far below -1 dBFS")
    }

    /// A playback file built before the format epoch (the lossy reader) is rebuilt even when newer than the recordings.
    func testPlaybackOlderThanTheFormatEpochIsRebuilt() async throws {
        let (session, folder) = try makeSession(offset: 0, mic: (0.5, 1, 2, 0), system: nil, micRate: 16_000)
        let url = try await PlaybackAudio.ensure(for: session, store: store)
        let old = PlaybackAudio.formatEpoch.addingTimeInterval(-3600)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        XCTAssertFalse(PlaybackAudio.isUpToDate(in: folder))
    }

    func testMissingMicrophoneFileThrows() async throws {
        let session = try store.create(title: "empty")
        do {
            _ = try await PlaybackAudio.ensure(for: session, store: store)
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error is MeetingNotesError)
        }
    }
}
