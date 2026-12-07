// PcmConverter.swift
//
// The shared audio path of both recorded channels: any capture format -> 16 kHz mono signed 16-bit
// PCM. Resampler state is kept between calls so a stream cut into many small buffers stays
// continuous. Adapted from the quality spike's capture helper.

import AVFoundation
import Foundation

final class PcmConverter: @unchecked Sendable {
    static let sampleRate = 16_000.0
    static let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate,
                                            channels: 1, interleaved: true)!

    private let converter: AVAudioConverter
    private let inputRate: Double

    /// Returns nil when Core Audio has no conversion path from `format`.
    init?(from format: AVAudioFormat) {
        guard format.sampleRate > 0, format.channelCount > 0,
              let converter = AVAudioConverter(from: format, to: Self.outputFormat) else { return nil }
        self.converter = converter
        self.inputRate = format.sampleRate
    }

    /// Converts one buffer; the result may be empty while the resampler primes.
    func convert(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        guard buffer.frameLength > 0 else { return [] }
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * Self.sampleRate / inputRate).rounded(.up)) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.outputFormat, frameCapacity: capacity) else { return [] }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let samples = out.int16ChannelData, out.frameLength > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: samples[0], count: Int(out.frameLength)))
    }
}
