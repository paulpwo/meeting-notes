// AudioIO.swift
//
// The one place audio files are read and written for processing. Everything downstream (ASR,
// diarization, echo removal, voice print) works on 16 kHz mono Float samples, so both the pipeline
// and the voice print load audio here and share the same conversion.

import AVFoundation
import FluidAudio
import Foundation

public enum AudioIO {
    /// Sample rate of every processing step.
    public static let sampleRate = 16_000

    /// Loads any audio file Core Audio can read as 16 kHz mono Float samples in [-1, 1].
    public static func load16kMono(_ url: URL) throws -> [Float] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MeetingNotesError.notFound("audio file missing: \(url.lastPathComponent)")
        }
        return try AudioConverter(sampleRate: Double(sampleRate)).resampleAudioFile(url)
    }

    /// Writes 16 kHz mono samples as a 16-bit PCM WAV file, replacing any existing file.
    public static func writeWav16kMono(_ samples: [Float], to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Double(sampleRate),
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false) else {
            throw MeetingNotesError.audioFailed("no 16 kHz mono format")
        }
        let chunk = 65_536
        var index = 0
        while index < samples.count {
            let count = min(chunk, samples.count - index)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else {
                throw MeetingNotesError.audioFailed("cannot allocate an audio buffer")
            }
            buffer.frameLength = AVAudioFrameCount(count)
            samples.withUnsafeBufferPointer { source in
                buffer.floatChannelData![0].update(from: source.baseAddress! + index, count: count)
            }
            try file.write(from: buffer)
            index += count
        }
    }

    /// Mean level in dBFS (RMS over the whole signal); -160 for empty or all-zero audio.
    public static func meanDBFS(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return -160 }
        var sum: Double = 0
        for s in samples { sum += Double(s) * Double(s) }
        let rms = (sum / Double(samples.count)).squareRoot()
        return rms > 0 ? Float(20 * log10(rms)) : -160
    }
}
