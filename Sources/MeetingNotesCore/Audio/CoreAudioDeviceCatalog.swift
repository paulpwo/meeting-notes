// CoreAudioDeviceCatalog.swift
//
// Lists the microphones the owner can pick, straight from Core Audio, and notifies when the list
// or the system default input changes so the UI can refresh. Names come from the device, the
// transport (built-in, USB, Bluetooth, virtual...) from kAudioDevicePropertyTransportType, and the
// id is the device UID, which survives restarts and reconnects.

import CoreAudio
import Foundation

/// UIDs of devices this process created for its own recording (the private aggregate that carries
/// the system-audio tap). They are never offered as microphones.
enum PrivateAudioDevices {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var uids = Set<String>()

    /// Name of the recorder's own aggregate device; used as a second line of defence.
    static let aggregateName = "Meeting notes capture"

    static func register(_ uid: String) { lock.lock(); uids.insert(uid); lock.unlock() }
    static func unregister(_ uid: String) { lock.lock(); uids.remove(uid); lock.unlock() }
    static func contains(_ uid: String) -> Bool { lock.lock(); defer { lock.unlock() }; return uids.contains(uid) }
}

/// Small typed wrappers over AudioObjectGetPropertyData.
enum CoreAudioProperty {
    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, default fallback: T) -> T? {
        var addr = address(selector, scope: scope)
        var out = fallback
        var size = UInt32(MemoryLayout<T>.size)
        let status = AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &out)
        return status == noErr ? out : nil
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &ref)
        guard status == noErr, let ref else { return nil }
        return ref.takeRetainedValue() as String
    }
}

/// Lists input devices through Core Audio.
public struct CoreAudioDeviceCatalog: AudioDeviceListing {
    public init() {}

    /// Every device with at least one input channel, the system default first. Hidden devices and
    /// the recorder's own private aggregate are never listed.
    public func inputDevices() -> [AudioInputDevice] {
        let defaultID = Self.defaultInputDeviceID()
        var devices: [AudioInputDevice] = []
        for id in Self.allDeviceIDs() {
            guard Self.inputChannelCount(id) > 0,
                  let uid = CoreAudioProperty.string(id, kAudioDevicePropertyDeviceUID),
                  !PrivateAudioDevices.contains(uid) else { continue }
            let name = CoreAudioProperty.string(id, kAudioObjectPropertyName) ?? uid
            if name == PrivateAudioDevices.aggregateName || name.hasPrefix("CADefaultDeviceAggregate") { continue }
            if let hidden: UInt32 = CoreAudioProperty.value(id, kAudioDevicePropertyIsHidden, default: 0), hidden != 0 { continue }
            devices.append(AudioInputDevice(id: uid, name: name, transport: Self.transport(of: id),
                                            isSystemDefault: id == defaultID))
        }
        // Default first; the rest keep Core Audio's order, which is stable between calls.
        return devices.filter(\.isSystemDefault) + devices.filter { !$0.isSystemDefault }
    }

    /// Core Audio device id for a UID, or nil when that device is not connected.
    public static func deviceID(forUID uid: String) -> AudioDeviceID? {
        allDeviceIDs().first { CoreAudioProperty.string($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    /// Name of the device with this id, for messages.
    static func name(of id: AudioDeviceID) -> String? { CoreAudioProperty.string(id, kAudioObjectPropertyName) }

    static func uid(of id: AudioDeviceID) -> String? { CoreAudioProperty.string(id, kAudioDevicePropertyDeviceUID) }

    static func defaultInputDeviceID() -> AudioDeviceID? {
        let id: AudioDeviceID? = CoreAudioProperty.value(AudioObjectID(kAudioObjectSystemObject),
                                                         kAudioHardwarePropertyDefaultInputDevice,
                                                         default: AudioDeviceID(kAudioObjectUnknown))
        guard let id, id != AudioDeviceID(kAudioObjectUnknown) else { return nil }
        return id
    }

    static func allDeviceIDs() -> [AudioDeviceID] {
        var addr = CoreAudioProperty.address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids
    }

    /// Total input channels over all input streams of the device.
    static func inputChannelCount(_ id: AudioDeviceID) -> Int {
        var addr = CoreAudioProperty.address(kAudioDevicePropertyStreamConfiguration, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func transport(of id: AudioDeviceID) -> AudioTransport {
        guard let type: UInt32 = CoreAudioProperty.value(id, kAudioDevicePropertyTransportType, default: 0) else { return .other }
        switch type {
        case kAudioDeviceTransportTypeBuiltIn: return .builtIn
        case kAudioDeviceTransportTypeUSB: return .usb
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return .bluetooth
        case kAudioDeviceTransportTypeVirtual: return .virtual
        case kAudioDeviceTransportTypeAggregate: return .aggregate
        default: return .other
        }
    }
}

/// Calls `onChange` (on a background queue) whenever a device appears or disappears or the system
/// default input changes. Observation ends when the object is released.
public final class AudioDeviceChangeObserver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.meetingnotes.devices.observer")
    private let listener: AudioObjectPropertyListenerBlock
    private let selectors: [AudioObjectPropertySelector] = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice]

    public init(onChange: @escaping @Sendable () -> Void) {
        listener = { _, _ in onChange() }
        for selector in selectors {
            var addr = CoreAudioProperty.address(selector)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, listener)
        }
    }

    deinit {
        for selector in selectors {
            var addr = CoreAudioProperty.address(selector)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, listener)
        }
    }
}
