// NoiseGate.swift
//
// The noise gate that follows echo removal. LocalVQE leaves a faint residue of the call (about
// -80 dBFS) that Parakeet can still read, so everything below about -42 dBFS is muted; the owner's
// own voice is far above that. This mirrors the spike's ffmpeg filter
//   agate=threshold=0.008:ratio=9000:range=0:attack=5:release=150
// with its defaults: RMS detection (an envelope follower on the squared signal, attack and release
// coefficients derived from the times as ffmpeg does) and a soft knee around the threshold.
// range 0 means the gain below the knee is zero: the output is muted.

import Foundation

public enum NoiseGate {
    public static func apply(_ samples: [Float], sampleRate: Int = AudioIO.sampleRate,
                             threshold: Float = 0.008, attackMs: Double = 5, releaseMs: Double = 150) -> [Float] {
        let rate = Double(sampleRate)
        let attack = min(1, 1 / (attackMs * rate / 4000))
        let release = min(1, 1 / (releaseMs * rate / 4000))
        // ffmpeg's default knee of 2.828 widens the transition by its square root on each side.
        let kneeRoot = 2.828427.squareRoot()
        let lower = Double(threshold) / kneeRoot
        let upper = Double(threshold) * kneeRoot
        var envelope = 0.0   // follows the squared signal
        var out = [Float](repeating: 0, count: samples.count)
        for i in 0..<samples.count {
            let x = Double(samples[i])
            let power = x * x
            envelope += (power - envelope) * (power > envelope ? attack : release)
            let level = envelope.squareRoot()
            let gain: Double
            if level >= upper { gain = 1 }
            else if level <= lower { gain = 0 }
            else { gain = (level - lower) / (upper - lower) }
            out[i] = Float(x * gain)
        }
        return out
    }
}
