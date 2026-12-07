// ChannelSink.swift
//
// One recorded channel: the WAV file it writes, the level meter behind the live levels, the run of
// pure digital silence behind the "dead microphone" warning, and the host time of its first
// sample, which becomes the session's micStartOffset.

import AVFoundation
import Foundation

final class ChannelSink: @unchecked Sendable {
    let writer: WavWriter
    private let lock = NSLock()
    private var sumSquares: Double = 0
    private var meterCount = 0
    private var zeroRun = 0
    private var firstHostSeconds: Double?

    init(url: URL) throws {
        writer = try WavWriter(url: url)
    }

    /// Host time (seconds on the mach clock) of the first sample, nil until audio arrives.
    var firstSampleSeconds: Double? { lock.lock(); defer { lock.unlock() }; return firstHostSeconds }

    /// Consecutive seconds of all-zero samples at the end of what has been delivered.
    var silentSeconds: Double { lock.lock(); defer { lock.unlock() }; return Double(zeroRun) / PcmConverter.sampleRate }

    /// Feeds converted samples. `hostSeconds` is when the first of them was captured (nil: now).
    func push(_ samples: [Int16], hostSeconds: Double?) {
        guard !samples.isEmpty else { return }
        var sum: Double = 0
        var run = 0
        var trailingZeros = 0
        for s in samples {
            let v = Double(s) / 32768
            sum += v * v
            if s == 0 { run += 1 } else { run = 0 }
        }
        trailingZeros = run
        lock.lock()
        if firstHostSeconds == nil {
            let chunk = Double(samples.count) / PcmConverter.sampleRate
            firstHostSeconds = hostSeconds ?? (AVAudioTime.seconds(forHostTime: mach_absolute_time()) - chunk)
        }
        sumSquares += sum
        meterCount += samples.count
        zeroRun = trailingZeros == samples.count ? zeroRun + samples.count : trailingZeros
        lock.unlock()
        writer.append(samples)
    }

    /// RMS dBFS of the samples since the previous call (about 100 ms); -160 for none or pure silence.
    func takeLevelDBFS() -> Float {
        lock.lock()
        let sum = sumSquares, count = meterCount
        sumSquares = 0
        meterCount = 0
        lock.unlock()
        guard count > 0, sum > 0 else { return -160 }
        return Float(20 * log10((sum / Double(count)).squareRoot()))
    }
}
