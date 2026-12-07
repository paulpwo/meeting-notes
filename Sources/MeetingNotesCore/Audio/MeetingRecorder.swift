// MeetingRecorder.swift
//
// Records one meeting into a new session folder: the chosen microphone (by UID; nil or a missing
// UID falls back to the system default, the latter with a warning) and, unless room mode is on,
// everything the Mac plays through a global process tap. Each channel is written as 16 kHz mono
// 16-bit WAV (mic.wav, system.wav) while recording. About ten times a second the recorder reports
// the RMS level of the last ~100 ms per channel, and it warns when the microphone has delivered
// pure digital silence for more than five seconds.
//
// The first-sample host time of each channel gives the session's micStartOffset, which the
// pipeline uses to align the system channel with the microphone for echo removal.

import CoreAudio
import Foundation

public final class MeetingRecorder: @unchecked Sendable {
    private let store: SessionStore
    private let lock = NSLock()
    private var active: ActiveRecording?
    /// Result of a recording that ended by itself (a failure); a later stop() hands it back once.
    private var lastFailed: MeetingSession?

    /// Test seams: how channel sinks are created and whether the real audio devices are started.
    var sinkFactory: (URL) throws -> ChannelSink = { try ChannelSink(url: $0) }
    var usesHardware = true

    /// Seconds of pure digital silence on the microphone before a warning.
    static let silenceWarningSeconds = 5.0

    public init(store: SessionStore) { self.store = store }

    public var isRecording: Bool { lock.lock(); defer { lock.unlock() }; return active != nil }

    private final class ActiveRecording: @unchecked Sendable {
        private var _session: MeetingSession
        private let sessionLock = NSLock()
        let queue = DispatchQueue(label: "dev.meetingnotes.recorder.levels", qos: .utility)
        /// Set under the recorder lock by whoever finalizes first (stop or a failure).
        var claimed = false
        var result: MeetingSession?
        let finished = DispatchGroup()
        let folder: URL
        let mic: ChannelSink
        let system: ChannelSink?
        let micCapture = MicrophoneCapture()
        let tap: SystemAudioTap?
        var timer: DispatchSourceTimer?
        var silenceWarned = false
        var noAudioWarned = false
        var offsetSaved = false
        var failedReported = false
        let startedUptime = Date()
        init(session: MeetingSession, folder: URL, mic: ChannelSink, system: ChannelSink?, tap: SystemAudioTap?) {
            self._session = session; self.folder = folder; self.mic = mic; self.system = system; self.tap = tap
            finished.enter()
        }

        /// The session is touched by the levels timer, stop() and start(), so every access is locked.
        var session: MeetingSession {
            sessionLock.lock(); defer { sessionLock.unlock() }; return _session
        }
        @discardableResult
        func update(_ body: (inout MeetingSession) -> Void) -> MeetingSession {
            sessionLock.lock(); defer { sessionLock.unlock() }
            body(&_session)
            return _session
        }
    }

    /// Creates the session and starts recording. Throws when a recording is already running, the
    /// microphone is denied or a device cannot start; the session folder then stays on disk with
    /// status failed (nothing is ever deleted).
    public func start(title: String?, options: RecordingOptions,
                      onEvent: @escaping @Sendable (RecorderEvent) -> Void) throws -> MeetingSession {
        lock.lock()
        guard active == nil else { lock.unlock(); throw MeetingNotesError.audioFailed("a recording is already running") }
        lastFailed = nil
        lock.unlock()

        // Resolve the microphone first so a missing device warns before anything is created.
        var deviceID: AudioDeviceID?
        if let uid = options.micDeviceID {
            deviceID = CoreAudioDeviceCatalog.deviceID(forUID: uid)
            if deviceID == nil {
                onEvent(.warning("The selected microphone (\(uid)) is not connected; recording the system default input instead."))
            }
        }

        var session = try store.create(title: title)
        store.markActive(session.id)
        let folder = store.folder(for: session)
        var recording: ActiveRecording?
        // Kept outside the do block so the catch can finish whatever was created.
        var micSink: ChannelSink?
        var systemSink: ChannelSink?
        do {
            let mic = try sinkFactory(folder.appendingPathComponent(SessionFiles.mic))
            micSink = mic
            let system = options.captureSystemAudio ? try sinkFactory(folder.appendingPathComponent(SessionFiles.system)) : nil
            systemSink = system
            let rec = ActiveRecording(session: session, folder: folder, mic: mic, system: system,
                                      tap: options.captureSystemAudio ? SystemAudioTap() : nil)
            recording = rec
            if usesHardware {
                let used = try rec.micCapture.start(deviceID: deviceID) { samples, host in mic.push(samples, hostSeconds: host) }
                if let used { session.micDeviceName = CoreAudioDeviceCatalog.name(of: used) }
                if let tap = rec.tap, let system {
                    try tap.start { samples, host in system.push(samples, hostSeconds: host) }
                }
            }
            rec.update { $0 = session }
            try store.save(session)
            lock.lock(); active = rec; lock.unlock()
            startTimer(rec, onEvent: onEvent)
            return session
        } catch {
            recording?.micCapture.stop()
            recording?.tap?.stop()
            micSink?.writer.finish()
            systemSink?.writer.finish()
            session.status = .failed
            session.errorMessage = error.localizedDescription
            try? store.save(session)
            store.markInactive(session.id)
            throw error
        }
    }

    /// Stops both channels, patches the WAV headers and saves the session as recorded. When the
    /// recording already ended by itself (a failure), returns that finished session instead.
    @discardableResult
    public func stop() async throws -> MeetingSession {
        let (current, failed, first) = takeForStop()
        guard let rec = current else {
            if let failed { return failed }
            throw MeetingNotesError.audioFailed("no recording is running")
        }
        if first {
            return try finalize(rec, failure: nil, drainTimer: true)
        }
        // A failure is finalizing it right now: wait for that to finish.
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            rec.finished.notify(queue: .global()) { cont.resume() }
        }
        clearLastFailed()
        if let result = rec.result { return result }
        throw MeetingNotesError.audioFailed("the recording could not be finalized")
    }

    /// Synchronous lock sections for stop(), kept out of the async function.
    private func takeForStop() -> (ActiveRecording?, MeetingSession?, Bool) {
        lock.lock(); defer { lock.unlock() }
        guard let rec = active else {
            let failed = lastFailed
            lastFailed = nil
            return (nil, failed, false)
        }
        return (rec, nil, claim(rec))
    }

    private func clearLastFailed() { lock.lock(); lastFailed = nil; lock.unlock() }

    /// Marks the recording as being finalized; true for the one caller that must do it. Call with the lock held.
    private func claim(_ rec: ActiveRecording) -> Bool {
        if rec.claimed { return false }
        rec.claimed = true
        return true
    }

    /// The shared cleanup of stop() and of a failure: timer, devices, writers, offset, duration, final
    /// save. `drainTimer` waits for a running levels handler so it cannot save after the final save;
    /// it is false when called from that handler itself (it would wait for itself).
    private func finalize(_ rec: ActiveRecording, failure: String?, drainTimer: Bool) throws -> MeetingSession {
        rec.timer?.cancel()
        rec.timer = nil
        if drainTimer { rec.queue.sync {} }
        rec.micCapture.stop()
        rec.tap?.stop()
        rec.mic.writer.finish()
        rec.system?.writer.finish()

        let offset = Self.offset(mic: rec.mic, system: rec.system)
        let final = rec.update { s in
            s.micStartOffset = offset
            s.duration = SessionStore.duration(micSamples: rec.mic.writer.sampleCount,
                                               systemSamples: rec.system?.writer.sampleCount ?? 0,
                                               micStartOffset: offset)
            s.status = .recorded
            if let failure { s.errorMessage = failure }
        }
        let saved: Result<Void, Error> = Result { try store.save(final) }
        store.markInactive(final.id)
        rec.result = final
        lock.lock()
        active = nil
        if failure != nil { lastFailed = final }
        lock.unlock()
        rec.finished.leave()
        try saved.get()
        return final
    }

    /// Seconds the mic's first sample came after the system's (0 without a system channel).
    private static func offset(mic: ChannelSink, system: ChannelSink?) -> Double {
        guard let m = mic.firstSampleSeconds, let s = system?.firstSampleSeconds else { return 0 }
        return m - s
    }

    private func startTimer(_ rec: ActiveRecording, onEvent: @escaping @Sendable (RecorderEvent) -> Void) {
        let timer = DispatchSource.makeTimerSource(queue: rec.queue)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        timer.setEventHandler { [weak self, rec] in
            guard let self else { return }
            let micLevel = rec.mic.takeLevelDBFS()
            let systemLevel = rec.system?.takeLevelDBFS() ?? -160
            let silent = rec.mic.silentSeconds
            onEvent(.levels(ChannelLevels(micDBFS: micLevel, systemDBFS: systemLevel, micSilentSeconds: silent)))

            if silent > Self.silenceWarningSeconds, !rec.silenceWarned {
                rec.silenceWarned = true
                onEvent(.warning("The microphone has delivered only digital silence for more than 5 seconds. Check that it is not muted and that another app is not blocking it."))
            } else if silent == 0 {
                rec.silenceWarned = false
            }
            if rec.mic.firstSampleSeconds == nil, Date().timeIntervalSince(rec.startedUptime) > Self.silenceWarningSeconds, !rec.noAudioWarned {
                rec.noAudioWarned = true
                onEvent(.warning("The microphone has not delivered any audio for more than 5 seconds."))
            }
            // Save the offset as soon as both channels are known, so a crash keeps alignment data.
            if !rec.offsetSaved, rec.mic.firstSampleSeconds != nil, rec.system == nil || rec.system?.firstSampleSeconds != nil {
                rec.offsetSaved = true
                let offset = Self.offset(mic: rec.mic, system: rec.system)
                try? self.store.save(rec.update { $0.micStartOffset = offset })
            }
            if !rec.failedReported, let error = rec.mic.writer.writeError ?? rec.system?.writer.writeError {
                rec.failedReported = true
                // The recording stops and keeps what was captured, then the failure is reported.
                let message = "Writing the recording failed: \(error)"
                self.lock.lock()
                let mine = self.active === rec && self.claim(rec)
                self.lock.unlock()
                if mine {
                    _ = try? self.finalize(rec, failure: message, drainTimer: false)
                    onEvent(.failed(message))
                }
            }
        }
        rec.timer = timer
        timer.resume()
    }
}
