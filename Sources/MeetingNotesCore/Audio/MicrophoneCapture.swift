// MicrophoneCapture.swift
//
// The microphone through AVAudioEngine. A non-default microphone is selected by setting
// kAudioOutputUnitProperty_CurrentDevice on the engine's input unit before the tap is installed;
// after start the property is read back so the caller knows which device really records.
//
// macOS voice processing is never enabled: on macOS 27 it records pure zeros, and echo is removed
// after the meeting by the pipeline instead.

import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

final class MicrophoneCapture: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private var tapInstalled = false
    private var observer: NSObjectProtocol?

    /// Starts capturing `deviceID` (nil: the system default input) and returns the device that is
    /// actually recording. Throws when the microphone is denied or the device cannot start.
    func start(deviceID: AudioDeviceID?, sink: @escaping @Sendable ([Int16], Double?) -> Void) throws -> AudioDeviceID? {
        try Self.ensurePermission()
        let input = engine.inputNode
        // Bind the device explicitly, the default included: left unbound, AVAudioEngine reports a
        // private "CADefaultDeviceAggregate" and the real device could not be named.
        if var id = deviceID ?? CoreAudioDeviceCatalog.defaultInputDeviceID(), let unit = input.audioUnit {
            let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                              &id, UInt32(MemoryLayout<AudioDeviceID>.size))
            guard status == noErr else { throw MeetingNotesError.deviceUnavailable("cannot select the microphone (status \(status))") }
        }
        // After binding a device the node's output format can still describe the previous one
        // (44.1 kHz against the built-in microphone's 48 kHz) and the tap then never fires, so the
        // tap uses the hardware's own format and the converter follows the buffers it receives.
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw MeetingNotesError.deviceUnavailable("the microphone has no usable input format")
        }
        guard PcmConverter(from: format) != nil else {
            throw MeetingNotesError.audioFailed("no conversion from the microphone format")
        }
        let converters = ConverterCache()
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, time in
            guard let converter = converters.converter(for: buffer.format) else { return }
            let host: Double? = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime) : nil
            sink(converter.convert(buffer), host)
        }
        tapInstalled = true
        // Binding a device can make the engine reconfigure itself and stop; restart it when that happens.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            guard let self, self.tapInstalled, !self.engine.isRunning else { return }
            self.engine.prepare()
            try? self.engine.start()
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            stop()
            throw MeetingNotesError.deviceUnavailable("microphone failed to start: \(error.localizedDescription)")
        }
        return activeDeviceID()
    }

    /// The device the input unit is bound to right now.
    func activeDeviceID() -> AudioDeviceID? {
        guard let unit = engine.inputNode.audioUnit else { return nil }
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, &size)
        return status == noErr && id != 0 ? id : nil
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        engine.stop()
    }

    /// Asks for microphone access (blocking, only the first time) and fails on a denial.
    private static func ensurePermission() throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return
        case .notDetermined:
            let done = DispatchSemaphore(value: 0)
            let granted = GrantBox()
            AVCaptureDevice.requestAccess(for: .audio) { ok in granted.value = ok; done.signal() }
            done.wait()
            if !granted.value { throw MeetingNotesError.permissionDenied("microphone access was denied") }
        default:
            throw MeetingNotesError.permissionDenied("microphone access is denied or restricted; allow it in System Settings > Privacy & Security")
        }
    }
}

/// Keeps one converter per incoming buffer format, so resampler state survives between buffers.
private final class ConverterCache: @unchecked Sendable {
    private var format: AVAudioFormat?
    private var cached: PcmConverter?

    func converter(for incoming: AVAudioFormat) -> PcmConverter? {
        if let format, format.sampleRate == incoming.sampleRate, format.channelCount == incoming.channelCount, let cached {
            return cached
        }
        format = incoming
        cached = PcmConverter(from: incoming)
        return cached
    }
}

private final class GrantBox: @unchecked Sendable { var value = false }
