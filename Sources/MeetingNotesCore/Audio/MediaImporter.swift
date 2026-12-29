// MediaImporter.swift
//
// Creates a session from an audio or video file (MP3, WAV, M4A, MP4, MOV and anything else macOS can
// decode) instead of a live recording. The sound of the file becomes the session's mic.wav, 16 kHz
// mono like a recording, without a system channel: processing then runs in room mode, which separates
// every speaker of the file and labels the owner when a voice print exists. Everything stays on this
// Mac, and the original file is only read.
//
// The audio is decoded in chunks into a temporary file first; the session is created only when that
// worked, so a file that cannot be read never leaves an empty meeting in the list.

import AVFoundation
import Foundation

/// Why a file could not be imported. Each case carries the file name.
public enum MediaImportError: Error, Equatable, LocalizedError {
    /// Not an audio or video file, damaged, protected, or a format macOS cannot decode (MKV, WebM).
    case unreadable(String)
    /// A video without sound, or a file whose audio is empty.
    case noAudio(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let name): return "\(name) could not be read. Use MP3, WAV, M4A, MP4 or MOV."
        case .noAudio(let name): return "\(name) has no audio to transcribe."
        }
    }
}

public enum MediaImporter {
    /// Creates a recorded session, ready to process, titled with the file's name.
    /// - progress: 0...1, called from a background thread with growing values.
    public static func importFile(_ source: URL, into store: SessionStore,
                                  progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> MeetingSession {
        let name = source.lastPathComponent
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("MeetingNotes-import-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let samples = try await extractAudio(from: source, to: scratch, progress: progress)
        guard samples > 0 else { throw MediaImportError.noAudio(name) }

        var session = try store.create(title: source.deletingPathExtension().lastPathComponent, status: .recorded,
                                       duration: Double(samples) / Double(WavFile.sampleRate), sourceFileName: name)
        do {
            try FileManager.default.moveItem(at: scratch, to: store.folder(for: session).appendingPathComponent(SessionFiles.mic))
        } catch {
            session.status = .failed
            session.errorMessage = error.localizedDescription
            try? store.save(session)
            throw error
        }
        progress(1)
        return session
    }

    /// Decodes the sound of the file into a recorder-style WAV; returns the number of samples written.
    private static func extractAudio(from source: URL, to output: URL, progress: @Sendable (Double) -> Void) async throws -> Int {
        let name = source.lastPathComponent
        // Precise timing: the length of a variable bit rate MP3 is otherwise a guess.
        let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let all: [AVAssetTrack], total: Double
        var tracks: [AVAssetTrack] = []
        do {
            all = try await asset.loadTracks(withMediaType: .audio)
            total = try await asset.load(.duration).seconds
            // Alternative tracks (other languages) come disabled; the enabled ones play together.
            for track in all where try await track.load(.isEnabled) { tracks.append(track) }
        } catch {
            throw MediaImportError.unreadable(name)
        }
        if tracks.isEmpty { tracks = all }
        guard !tracks.isEmpty else { throw MediaImportError.noAudio(name) }

        guard let reader = try? AVAssetReader(asset: asset) else { throw MediaImportError.unreadable(name) }
        let mix = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Double(WavFile.sampleRate),
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        mix.alwaysCopiesSampleData = false
        guard reader.canAdd(mix) else { throw MediaImportError.unreadable(name) }
        reader.add(mix)
        guard reader.startReading() else { throw MediaImportError.unreadable(name) }
        defer { if reader.status == .reading { reader.cancelReading() } }

        try WavFile.header(dataBytes: 0).write(to: output)
        let file = try FileHandle(forWritingTo: output)
        defer { try? file.close() }
        try file.seekToEnd()

        var bytes = 0
        var reported = 0.0
        while let buffer = mix.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            guard length > 0 else { continue }
            var data = Data(count: length)
            let status = data.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else { throw MediaImportError.unreadable(name) }
            try file.write(contentsOf: data)
            bytes += length
            let fraction = total > 0 ? min(0.99, Double(bytes / 2) / Double(WavFile.sampleRate) / total) : 0
            if fraction - reported >= 0.01 {
                reported = fraction
                progress(fraction)
            }
        }
        // A reader that stopped halfway (damaged or protected file) must not pass as a short meeting.
        guard reader.status == .completed else { throw MediaImportError.unreadable(name) }
        try file.seek(toOffset: 0)
        try file.write(contentsOf: WavFile.header(dataBytes: UInt32(clamping: bytes)))
        return bytes / 2
    }
}
