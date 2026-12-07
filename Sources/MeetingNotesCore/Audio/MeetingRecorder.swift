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

    /// Seconds of pure digital silence on the microphone before a warning.
    static let silenceWarningSeconds = 5.0

    public init(store: SessionStore) { self.store = store }

    public var isRecording: Bool { lock.lock(); defer { lock.unlock() }; return active != nil }

    private final class ActiveRecording: @unchecked Sendable {
        var session: MeetingSession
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
            self.session = session; self.folder = folder; self.mic = mic; self.system = system; self.tap = tap
        }
    }

    /// Creates the session and starts recording. Throws when a recording is already running, the
    /// microphone is denied or a device cannot start; the session folder then stays on disk with
    /// status failed (nothing is ever deleted).
    public func start(title: String?, options: RecordingOptions,
                      onEvent: @escaping @Sendable (RecorderEvent) -> Void) throws -> MeetingSession {
        lock.lock()
        guard active == nil else { lock.unlock(); throw MeetingNotesError.audioFailed("a recording is already running") }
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
        do {
            let mic = try ChannelSink(url: folder.appendingPathComponent(SessionFiles.mic))
            let system = options.captureSystemAudio ? try ChannelSink(url: folder.appendingPathComponent(SessionFiles.system)) : nil
            let rec = ActiveRecording(session: session, folder: folder, mic: mic, system: system,
                                      tap: options.captureSystemAudio ? SystemAudioTap() : nil)
            recording = rec
            let used = try rec.micCapture.start(deviceID: deviceID) { samples, host in mic.push(samples, hostSeconds: host) }
            if let used { session.micDeviceName = CoreAudioDeviceCatalog.name(of: used) }
            if let tap = rec.tap, let system {
                try tap.start { samples, host in system.push(samples, hostSeconds: host) }
            }
            rec.session = session
            try store.save(session)
            lock.lock(); active = rec; lock.unlock()
            startTimer(rec, onEvent: onEvent)
            return session
        } catch {
            recording?.micCapture.stop()
            recording?.tap?.stop()
            recording?.mic.writer.finish()
            recording?.system?.writer.finish()
            session.status = .failed
            session.errorMessage = error.localizedDescription
            try? store.save(session)
            store.markInactive(session.id)
            throw error
        }
    }

    /// Stops both channels, patches the WAV headers and saves the session as recorded.
    @discardableResult
    public func stop() async throws -> MeetingSession {
        lock.lock()
        guard let rec = active else { lock.unlock(); throw MeetingNotesError.audioFailed("no recording is running") }
        active = nil
        lock.unlock()
        rec.timer?.cancel()
        rec.timer = nil
        rec.micCapture.stop()
        rec.tap?.stop()
        rec.mic.writer.finish()
        rec.system?.writer.finish()

        var session = rec.session
        session.micStartOffset = Self.offset(mic: rec.mic, system: rec.system)
        session.duration = SessionStore.duration(micSamples: rec.mic.writer.sampleCount,
                                                 systemSamples: rec.system?.writer.sampleCount ?? 0,
                                                 micStartOffset: session.micStartOffset)
        session.status = .recorded
        try store.save(session)
        store.markInactive(session.id)
        return session
    }

    /// Seconds the mic's first sample came after the system's (0 without a system channel).
    private static func offset(mic: ChannelSink, system: ChannelSink?) -> Double {
        guard let m = mic.firstSampleSeconds, let s = system?.firstSampleSeconds else { return 0 }
        return m - s
    }

    private func startTimer(_ rec: ActiveRecording, onEvent: @escaping @Sendable (RecorderEvent) -> Void) {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "dev.meetingnotes.recorder.levels", qos: .utility))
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
                rec.session.micStartOffset = Self.offset(mic: rec.mic, system: rec.system)
                try? self.store.save(rec.session)
            }
            if !rec.failedReported, let error = rec.mic.writer.writeError ?? rec.system?.writer.writeError {
                rec.failedReported = true
                onEvent(.failed("Writing the recording failed: \(error)"))
            }
        }
        rec.timer = timer
        timer.resume()
    }
}
