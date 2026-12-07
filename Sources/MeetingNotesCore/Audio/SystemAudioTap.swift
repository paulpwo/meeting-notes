// SystemAudioTap.swift
//
// Everything the Mac plays, captured with a global Core Audio process tap (macOS 14.2+). The tap is
// unmuted so the owner keeps hearing the call, and private so no other app sees it. The sequence
// (tap -> private aggregate device -> IO proc) follows the approach of NoteAudio.swift in
// github.com/Louis-CFM/coucou (MIT); the code is our own except the way the IO proc picks the tap's
// buffers out of the aggregate's input list.
//
// The IO proc delivers frames at the aggregate's rate (its main sub-device's, e.g. 44.1 kHz), which
// can differ from the rate the tap reports (e.g. 48 kHz). Converting with the tap's rate made the
// spike's audio 8.8 % short and high-pitched, so the aggregate's nominal rate wins.

import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

final class SystemAudioTap: @unchecked Sendable {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateUID: String?
    private var procID: AudioDeviceIOProcID?
    private var scratch: UnsafeMutableAudioBufferListPointer?
    private let queue = DispatchQueue(label: "dev.meetingnotes.capture.system", qos: .userInitiated)

    /// Builds tap, aggregate device and IO proc and starts delivering chunks (samples, host seconds
    /// of the first one). Anything half-built is destroyed before a failure is thrown.
    func start(sink: @escaping @Sendable ([Int16], Double?) -> Void) throws {
        do { try build(sink: sink) } catch { stop(); throw error }
    }

    private func build(sink: @escaping @Sendable ([Int16], Double?) -> Void) throws {
        let outputUID = try Self.defaultOutputUID()

        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.name = PrivateAudioDevices.aggregateName
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var tap = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr else {
            throw MeetingNotesError.audioFailed("cannot tap the system audio (Core Audio status \(status)); allow system audio recording for this app")
        }
        tapID = tap

        var formatAddress = CoreAudioProperty.address(kAudioTapPropertyFormat)
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        status = AudioObjectGetPropertyData(tap, &formatAddress, 0, nil, &size, &asbd)
        guard status == noErr else { throw MeetingNotesError.audioFailed("tap format unavailable (status \(status))") }

        let uid = UUID().uuidString
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: PrivateAudioDevices.aggregateName,
            kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        PrivateAudioDevices.register(uid)
        aggregateUID = uid
        var device = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device)
        guard status == noErr else { throw MeetingNotesError.audioFailed("cannot create the capture device (status \(status))") }
        aggregateID = device

        var deviceRate = Float64(0)
        var rateAddress = CoreAudioProperty.address(kAudioDevicePropertyNominalSampleRate)
        size = UInt32(MemoryLayout<Float64>.size)
        if AudioObjectGetPropertyData(device, &rateAddress, 0, nil, &size, &deviceRate) == noErr, deviceRate > 0 {
            asbd.mSampleRate = deviceRate
        }
        guard let format = AVAudioFormat(streamDescription: &asbd), let converter = PcmConverter(from: format) else {
            throw MeetingNotesError.audioFailed("no conversion from the tap format")
        }

        // The aggregate's input list holds the output device's own inputs (a headset mic) first and
        // the tap's buffers last; copy the tap's buffers into a scratch list of the right length.
        let tapBuffers = format.isInterleaved ? 1 : Int(format.channelCount)
        let list = AudioBufferList.allocate(maximumBuffers: tapBuffers)
        scratch = list
        var proc: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { _, input, inputTime, _, _ in
            let all = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            var source = input
            if all.count > tapBuffers {
                for i in 0..<tapBuffers { list[i] = all[all.count - tapBuffers + i] }
                source = UnsafePointer(list.unsafePointer)
            }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: source, deallocator: nil) else { return }
            var host: Double?
            if inputTime.pointee.mFlags.contains(.hostTimeValid) {
                host = AVAudioTime.seconds(forHostTime: inputTime.pointee.mHostTime)
            }
            sink(converter.convert(buffer), host)
        }
        guard status == noErr, let proc else { throw MeetingNotesError.audioFailed("cannot start the capture (IO proc status \(status))") }
        procID = proc
        status = AudioDeviceStart(device, proc)
        guard status == noErr else { throw MeetingNotesError.audioFailed("cannot start the capture device (status \(status))") }
    }

    /// Stops the IO proc and destroys the aggregate device and the tap. Idempotent.
    func stop() {
        if aggregateID != AudioObjectID(kAudioObjectUnknown) {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != AudioObjectID(kAudioObjectUnknown) { AudioHardwareDestroyProcessTap(tapID) }
        if let aggregateUID { PrivateAudioDevices.unregister(aggregateUID) }
        aggregateUID = nil
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        if let scratch { free(scratch.unsafeMutablePointer) }
        scratch = nil
    }

    /// UID of the current default output device, which anchors the aggregate's clock.
    private static func defaultOutputUID() throws -> String {
        let device: AudioObjectID? = CoreAudioProperty.value(AudioObjectID(kAudioObjectSystemObject),
                                                             kAudioHardwarePropertyDefaultOutputDevice,
                                                             default: AudioObjectID(kAudioObjectUnknown))
        guard let device, device != AudioObjectID(kAudioObjectUnknown),
              let uid = CoreAudioProperty.string(device, kAudioDevicePropertyDeviceUID) else {
            throw MeetingNotesError.deviceUnavailable("no default output device to tap")
        }
        return uid
    }
}
