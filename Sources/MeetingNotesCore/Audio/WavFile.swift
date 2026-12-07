// WavFile.swift
//
// The recorder's 16 kHz mono 16-bit WAV files. A file grows while recording, so the header is
// written first with zero sizes, refreshed about once a second, and patched on stop. A crash can
// still leave a header that disagrees with the data; `WavFile.repair` fixes it from the file
// length, and the session store calls it when it loads a session that was recording.

import Foundation

public enum WavFile {
    public static let headerSize = 44
    public static let sampleRate = 16_000

    /// A canonical 44-byte PCM header for `dataBytes` of 16-bit mono 16 kHz audio.
    static func header(dataBytes: UInt32) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 &+ dataBytes)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(dataBytes)
        return d
    }

    /// Samples in a file written by `WavWriter`, counted from its length (the header is not trusted).
    public static func sampleCount(at url: URL) -> Int {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        return max(0, size - headerSize) / 2
    }

    /// Patches the size fields of a canonical header that disagree with the file length (a crash
    /// leaves them at zero). Only the 44-byte header is rewritten; audio bytes are never touched.
    /// Returns true when something was patched. Files with another layout are left alone.
    @discardableResult
    public static func repair(_ url: URL) throws -> Bool {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        guard let head = try handle.read(upToCount: headerSize), head.count == headerSize,
              head.prefix(4) == Data("RIFF".utf8), head[8..<12] == Data("WAVE".utf8),
              head[36..<40] == Data("data".utf8) else { return false }
        let fileSize = try handle.seekToEnd()
        let dataBytes = UInt32((max(0, Int(fileSize) - headerSize) / 2) * 2)
        let expected = header(dataBytes: dataBytes)
        guard head != expected else { return false }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: expected)
        return true
    }
}

/// Appends 16-bit mono samples to a WAV file from a private serial queue so the audio threads never
/// block on disk. The header is kept roughly current so a crash loses little.
public final class WavWriter: @unchecked Sendable {
    private let handle: FileHandle
    private let queue = DispatchQueue(label: "dev.meetingnotes.wav.writer", qos: .userInitiated)
    private let lock = NSLock()
    private var total = 0
    private var failure: String?
    private var closed = false
    private var lastHeaderPatch = Date()

    /// Creates (or truncates) the file and writes the zero-size header.
    public init(url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: WavFile.header(dataBytes: 0)) else {
            throw MeetingNotesError.audioFailed("cannot create \(url.lastPathComponent)")
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }

    /// Samples accepted so far.
    public var sampleCount: Int { lock.lock(); defer { lock.unlock() }; return total }

    /// The first write error, if any (disk full, file removed).
    public var writeError: String? { lock.lock(); defer { lock.unlock() }; return failure }

    /// Test seam: behaves as if the first write had failed.
    func injectFailure(_ message: String) { lock.lock(); failure = message; lock.unlock() }

    /// Queues samples for writing.
    public func append(_ samples: [Int16]) {
        guard !samples.isEmpty else { return }
        lock.lock(); total += samples.count; lock.unlock()
        queue.async { [self] in
            guard !closed, writeError == nil else { return }
            do {
                try handle.write(contentsOf: samples.withUnsafeBufferPointer { Data(buffer: $0).littleEndianInt16() })
                if Date().timeIntervalSince(lastHeaderPatch) >= 1 { try patchHeader(); lastHeaderPatch = Date() }
            } catch {
                lock.lock(); failure = error.localizedDescription; lock.unlock()
            }
        }
    }

    /// Waits for queued writes, patches the header sizes and closes the file.
    public func finish() {
        queue.sync {
            guard !closed else { return }
            try? patchHeader()
            try? handle.close()
            closed = true
        }
    }

    private func patchHeader() throws {
        let end = try handle.offset()
        let bytes = UInt32(max(0, Int(end) - WavFile.headerSize))
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: WavFile.header(dataBytes: bytes))
        try handle.seek(toOffset: end)
    }
}

private extension Data {
    /// The samples are native Int16 on a little-endian CPU; kept explicit for clarity.
    func littleEndianInt16() -> Data { self }
}
