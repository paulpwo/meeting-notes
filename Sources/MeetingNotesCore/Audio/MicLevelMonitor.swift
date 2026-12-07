// MicLevelMonitor.swift
//
// A live level of one microphone without recording anything: the menu bar panel uses it so the
// owner can check, before pressing Record, that the chosen microphone actually hears them. Nothing
// is written to disk. It uses the same capture path as the recorder (no voice processing).

import Foundation

public final class MicLevelMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var capture: MicrophoneCapture?
    private var timer: DispatchSourceTimer?
    private var sumSquares: Double = 0
    private var count = 0

    public init() {}

    /// Starts metering the microphone with this UID (nil or a disconnected UID: the system default)
    /// and calls `onLevel` about ten times a second with the RMS level of the last ~100 ms in dBFS
    /// (-160 for digital silence). Restarts cleanly when already running. Throws when the
    /// microphone is denied or cannot start. Call it off the main thread: the first call may wait
    /// for the microphone permission prompt.
    public func start(micDeviceID: String?, onLevel: @escaping @Sendable (Float) -> Void) throws {
        stop()
        let id = micDeviceID.flatMap { CoreAudioDeviceCatalog.deviceID(forUID: $0) }
        let fresh = MicrophoneCapture()
        _ = try fresh.start(deviceID: id) { [weak self] samples, _ in self?.accumulate(samples) }
        let tick = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "dev.meetingnotes.monitor", qos: .utility))
        tick.schedule(deadline: .now() + 0.1, repeating: 0.1)
        tick.setEventHandler { [weak self] in
            guard let self else { return }
            onLevel(self.takeLevel())
        }
        lock.lock()
        capture = fresh
        timer = tick
        lock.unlock()
        tick.resume()
    }

    /// Stops metering; safe to call when not running.
    public func stop() {
        lock.lock()
        let oldTimer = timer
        let oldCapture = capture
        timer = nil
        capture = nil
        sumSquares = 0
        count = 0
        lock.unlock()
        oldTimer?.cancel()
        oldCapture?.stop()
    }

    private func accumulate(_ samples: [Int16]) {
        var sum: Double = 0
        for s in samples { let v = Double(s) / 32768; sum += v * v }
        lock.lock()
        sumSquares += sum
        count += samples.count
        lock.unlock()
    }

    private func takeLevel() -> Float {
        lock.lock()
        let sum = sumSquares, n = count
        sumSquares = 0
        count = 0
        lock.unlock()
        guard n > 0, sum > 0 else { return -160 }
        return Float(20 * log10((sum / Double(n)).squareRoot()))
    }
}
