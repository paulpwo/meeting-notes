// PlaybackAudio.swift
//
// Builds the listening file of a session, playback.m4a: the RAW microphone (mic.wav, not the
// echo-cleaned copy: the owner wants to hear the room) and the system channel mixed on the meeting
// timeline. The timeline is the transcript's: time 0 is the first sample of the earlier channel, and
// the later channel is delayed by |micStartOffset| exactly like TranscriptMerger's ChannelOffsets, so
// a word at transcript time t is heard at playback time t.
//
// The mix is peak-normalised to about -1 dBFS and written as AAC mono. Both channels are streamed
// in chunks (two passes: peak, then write), so a two-hour meeting never holds the whole audio in
// memory. Concurrent callers for one session share a single creation. Recordings are only read.

import AVFoundation
import Foundation

public enum PlaybackAudio {
    /// Sample rate of the playback file; the same 16 kHz the pipeline already works at.
    public static let sampleRate = 16_000
    /// Target peak of the mix, in dBFS.
    public static let targetPeakDBFS: Float = -1
    /// Largest boost normalisation may apply, in dB. A near-silent microphone would otherwise be
    /// lifted by 100 dB or more: the owner's ears must never be blasted by amplified noise.
    public static let maxGainDB: Float = 24
    /// Playback files built before this instant came from a reader that lost about 0.7 s of audio per
    /// 30 s chunk (the playback drifted ahead of the transcript), so they are rebuilt. playback.m4a is
    /// a derived file: rebuilding it never touches the recordings (S6).
    static let formatEpoch = Date(timeIntervalSince1970: 1_796_679_000) // 2026-12-07T21:30:00Z
    /// AAC bit rate in bits per second.
    public static let bitRate = 48_000

    /// Returns the URL of playback.m4a, creating it first when missing or older than the recordings.
    public static func ensure(for session: MeetingSession, store: SessionStore) async throws -> URL {
        let folder = store.folder(for: session)
        return try await coordinator.run(key: folder.path) {
            try createIfNeeded(in: folder)
        }
    }

    /// True when playback.m4a exists and is not older than mic.wav or system.wav.
    public static func isUpToDate(in folder: URL) -> Bool {
        let fm = FileManager.default
        let playback = folder.appendingPathComponent(SessionFiles.playback)
        guard let built = modificationDate(playback), built >= formatEpoch else { return false }
        for name in [SessionFiles.mic, SessionFiles.system] {
            if let source = modificationDate(folder.appendingPathComponent(name)), source > built { return false }
        }
        return fm.fileExists(atPath: playback.path)
    }

    private static func modificationDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private static let coordinator = Coordinator()

    /// One creation at a time per session: a second caller waits for the running one and shares its result.
    private actor Coordinator {
        private var running: [String: Task<URL, Error>] = [:]

        func run(key: String, _ work: @escaping @Sendable () throws -> URL) async throws -> URL {
            if let task = running[key] { return try await task.value }
            let task = Task.detached(priority: .utility) { try work() }
            running[key] = task
            do {
                let url = try await task.value
                running[key] = nil
                return url
            } catch {
                running[key] = nil
                throw error
            }
        }
    }

    // MARK: Creation

    private static func createIfNeeded(in folder: URL) throws -> URL {
        let output = folder.appendingPathComponent(SessionFiles.playback)
        if isUpToDate(in: folder) { return output }

        let micURL = folder.appendingPathComponent(SessionFiles.mic)
        guard FileManager.default.fileExists(atPath: micURL.path) else {
            throw MeetingNotesError.notFound("audio file missing: \(SessionFiles.mic)")
        }
        let systemURL = folder.appendingPathComponent(SessionFiles.system)
        let hasSystem = FileManager.default.fileExists(atPath: systemURL.path)

        // The session's offset decides who starts first; read it from session.json next to the audio.
        let offset = (try? storedOffset(in: folder)) ?? 0
        let offsets = ChannelOffsets(micStartOffset: offset)
        var sources = [try ChannelSource(url: micURL, leadingSeconds: offsets.mic)]
        if hasSystem { sources.append(try ChannelSource(url: systemURL, leadingSeconds: offsets.system)) }
        let total = sources.map(\.endSample).max() ?? 0

        // Pass 1: peak of the mix.
        var peak: Float = 0
        try mix(sources, total: total) { chunk in
            for s in chunk { peak = max(peak, abs(s)) }
        }
        let target = Float(pow(10, Double(targetPeakDBFS) / 20))
        let maxGain = Float(pow(10, Double(maxGainDB) / 20))
        let gain: Float = peak > 1e-6 ? min(target / peak, maxGain) : 1

        // Pass 2: normalise and encode into a partial file, then move it into place.
        let partial = folder.appendingPathComponent(".playback.partial.m4a")
        try? FileManager.default.removeItem(at: partial)
        do {
            try encode(sources: sources, total: total, gain: gain, to: partial)
            if FileManager.default.fileExists(atPath: output.path) {
                _ = try FileManager.default.replaceItemAt(output, withItemAt: partial)
            } else {
                try FileManager.default.moveItem(at: partial, to: output)
            }
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        return output
    }

    private static func storedOffset(in folder: URL) throws -> Double {
        let data = try Data(contentsOf: folder.appendingPathComponent(SessionFiles.session))
        struct Offset: Decodable { var micStartOffset: Double }
        return try JSONDecoder().decode(Offset.self, from: data).micStartOffset
    }

    private static let chunkSamples = sampleRate * 30

    /// Streams the mix of all sources in chunks of 30 s, from timeline sample 0 to `total`.
    private static func mix(_ sources: [ChannelSource], total: Int, _ body: ([Float]) throws -> Void) throws {
        for source in sources { try source.rewind() }
        var position = 0
        while position < total {
            let count = min(chunkSamples, total - position)
            var chunk = [Float](repeating: 0, count: count)
            for source in sources { try source.add(into: &chunk, at: position) }
            try body(chunk)
            position += count
        }
    }

    private static func encode(sources: [ChannelSource], total: Int, gain: Float, to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: Double(sampleRate),
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: bitRate,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false) else {
            throw MeetingNotesError.audioFailed("no 16 kHz mono format")
        }
        try mix(sources, total: total) { chunk in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk.count)) else {
                throw MeetingNotesError.audioFailed("cannot allocate an audio buffer")
            }
            buffer.frameLength = AVAudioFrameCount(chunk.count)
            let out = buffer.floatChannelData![0]
            for i in 0..<chunk.count { out[i] = chunk[i] * gain }
            try file.write(from: buffer)
        }
    }
}

/// One recorded channel placed on the meeting timeline: `leading` samples of silence, then the
/// file's audio converted to 16 kHz mono on the fly, chunk by chunk.
private final class ChannelSource {
    private let url: URL
    private let leading: Int
    /// Number of 16 kHz samples the file holds.
    private let count: Int
    private var reader: StreamingReader?
    private var consumed = 0   // timeline position the reader has been advanced to

    var endSample: Int { leading + count }

    init(url: URL, leadingSeconds: Double) throws {
        self.url = url
        self.leading = Int((leadingSeconds * Double(PlaybackAudio.sampleRate)).rounded())
        let file = try AVAudioFile(forReading: url)
        self.count = Int((Double(file.length) * Double(PlaybackAudio.sampleRate) / file.processingFormat.sampleRate).rounded())
    }

    func rewind() throws {
        reader = try StreamingReader(url: url)
        consumed = 0
    }

    /// Adds this channel's samples for the timeline range starting at `position` into `chunk`.
    /// Ranges must be requested in order, without gaps (the mix loop does).
    func add(into chunk: inout [Float], at position: Int) throws {
        let end = position + chunk.count
        let from = max(position, leading)
        let to = min(end, endSample)
        guard from < to, let reader else { return }
        let samples = try reader.read(to - from)
        for (i, s) in samples.enumerated() where from - position + i < chunk.count {
            chunk[from - position + i] += s
        }
    }
}

/// Reads an audio file as 16 kHz mono Float in sequential pieces. Channels are averaged, then a
/// streaming AVAudioConverter resamples; a file already at 16 kHz is read straight through.
private final class StreamingReader {
    private let file: AVAudioFile
    private let monoFormat: AVAudioFormat
    private let outFormat: AVAudioFormat
    private let converter: AVAudioConverter?
    private var finished = false
    /// Samples already converted but not yet handed out, so read(count) never returns more than asked.
    private var carry: [Float] = []
    private let readFrames: AVAudioFrameCount = 32_768

    init(url: URL) throws {
        file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(PlaybackAudio.sampleRate), channels: 1, interleaved: false) else {
            throw MeetingNotesError.audioFailed("no mono format for \(url.lastPathComponent)")
        }
        monoFormat = mono
        outFormat = out
        converter = rate == Double(PlaybackAudio.sampleRate) ? nil : AVAudioConverter(from: mono, to: out)
        if rate != Double(PlaybackAudio.sampleRate), converter == nil {
            throw MeetingNotesError.audioFailed("cannot resample \(url.lastPathComponent)")
        }
    }

    /// Next mono chunk of the file at its own sample rate; nil at the end.
    private func nextMono() throws -> AVAudioPCMBuffer? {
        // AVAudioFile.read throws eofErr at the end instead of returning an empty buffer.
        guard file.framePosition < file.length,
              let raw = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: readFrames) else { return nil }
        try file.read(into: raw, frameCount: readFrames)
        guard raw.frameLength > 0, let channels = raw.floatChannelData else { return nil }
        guard let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: raw.frameLength) else { return nil }
        mono.frameLength = raw.frameLength
        let n = Int(raw.frameLength)
        let channelCount = Int(raw.format.channelCount)
        let out = mono.floatChannelData![0]
        for i in 0..<n {
            var sum: Float = 0
            for c in 0..<channelCount { sum += channels[c][i] }
            out[i] = sum / Float(channelCount)
        }
        return mono
    }

    /// Up to `count` samples, never more; fewer only when the file ends. Surplus decoded audio is
    /// kept for the next call, so no sample is lost between chunks.
    func read(_ count: Int) throws -> [Float] {
        try fill(count)
        let taken = Array(carry.prefix(count))
        carry.removeFirst(taken.count)
        return taken
    }

    /// Decodes until `carry` holds at least `count` samples or the file ends.
    private func fill(_ count: Int) throws {
        while carry.count < count, !finished {
            let want = count - carry.count
            guard let converter else {
                guard let mono = try nextMono() else { finished = true; break }
                let p = mono.floatChannelData![0]
                carry.append(contentsOf: UnsafeBufferPointer(start: p, count: Int(mono.frameLength)))
                continue
            }
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(want)) else {
                throw MeetingNotesError.audioFailed("cannot allocate an audio buffer")
            }
            var failure: Error?
            var inputDone = false
            let status = converter.convert(to: out, error: nil) { _, inputStatus in
                if inputDone { inputStatus.pointee = .endOfStream; return nil }
                do {
                    if let mono = try self.nextMono() {
                        inputStatus.pointee = .haveData
                        return mono
                    }
                } catch { failure = error }
                inputDone = true
                inputStatus.pointee = .endOfStream
                return nil
            }
            if let failure { throw failure }
            if out.frameLength > 0 {
                carry.append(contentsOf: UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
            }
            if status == .endOfStream || inputDone { finished = true }
            else if status == .error { throw MeetingNotesError.audioFailed("resampling failed") }
        }
    }
}
