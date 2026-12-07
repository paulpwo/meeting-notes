// SpikeFolder.swift
//
// Reads the capture times of a spike-style recording folder: events.jsonl lines such as
// {"event":"channel","name":"mic","start_ms":1000150}. Used by the CLI's `process --folder` to
// reproduce spike runs; sessions recorded by this app keep micStartOffset in session.json instead.

import Foundation

public enum SpikeFolder {
    /// Seconds the microphone's first sample came after the system's, or 0 when either is missing.
    public static func micStartOffset(in folder: URL) -> Double {
        guard let text = try? String(contentsOf: folder.appendingPathComponent("events.jsonl"), encoding: .utf8) else { return 0 }
        var starts: [String: Double] = [:]
        for line in text.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  event["event"] as? String == "channel",
                  let name = event["name"] as? String,
                  let ms = event["start_ms"] as? Double ?? (event["start_ms"] as? Int).map(Double.init) else { continue }
            starts[name] = ms / 1000
        }
        guard let mic = starts["mic"], let system = starts["system"] else { return 0 }
        return mic - system
    }
}
