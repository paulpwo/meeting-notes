// Contracts.swift
//
// The shared vocabulary of the app: value types every part uses, and the protocols that let the
// pipeline, the voice print and the UI be built independently. Concrete classes live in their own
// files (Audio/, Pipeline/, Session/, VoicePrint/, Minutes/). Change this file only by agreement:
// the CLI, the app and the tests all compile against it.

import Foundation

// MARK: - Audio devices

/// How an input device is connected; shown next to its name so the owner can tell a USB or a
/// Bluetooth microphone from the built-in one.
public enum AudioTransport: String, Codable, Sendable, CaseIterable {
    case builtIn, usb, bluetooth, virtual, aggregate, other
}

/// One microphone the owner can pick. `id` is the Core Audio device UID, stable across launches,
/// so a saved choice survives a restart and a reconnect.
public struct AudioInputDevice: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let transport: AudioTransport
    public let isSystemDefault: Bool

    public init(id: String, name: String, transport: AudioTransport, isSystemDefault: Bool) {
        self.id = id
        self.name = name
        self.transport = transport
        self.isSystemDefault = isSystemDefault
    }
}

/// Lists the input devices. Implemented by `CoreAudioDeviceCatalog` (Audio/).
public protocol AudioDeviceListing: Sendable {
    /// Every device with at least one input channel, the system default first. Private devices
    /// (the recorder's own aggregate) are never listed.
    func inputDevices() -> [AudioInputDevice]
}

// MARK: - Recording

public struct RecordingOptions: Sendable, Equatable {
    /// UID of the microphone to record; nil records the system default input.
    public var micDeviceID: String?
    /// Records everything the Mac plays (the other participants of a call). Off: room mode.
    public var captureSystemAudio: Bool

    public init(micDeviceID: String? = nil, captureSystemAudio: Bool = true) {
        self.micDeviceID = micDeviceID
        self.captureSystemAudio = captureSystemAudio
    }
}

/// Live levels while recording, about ten times a second.
public struct ChannelLevels: Sendable, Equatable {
    /// RMS level of the last ~100 ms in dBFS (-160 means digital silence).
    public var micDBFS: Float
    public var systemDBFS: Float
    /// Consecutive seconds the microphone has delivered pure digital silence (all-zero samples).
    /// A real microphone is never exactly zero; above a few seconds something is wrong.
    public var micSilentSeconds: Double

    public init(micDBFS: Float, systemDBFS: Float, micSilentSeconds: Double) {
        self.micDBFS = micDBFS
        self.systemDBFS = systemDBFS
        self.micSilentSeconds = micSilentSeconds
    }
}

public enum RecorderEvent: Sendable, Equatable {
    case levels(ChannelLevels)
    /// Something the owner should know but that does not stop the recording (silent mic, a device
    /// that disconnected and fell back to the default).
    case warning(String)
    /// The recording stopped on its own; the session keeps what was captured.
    case failed(String)
}

// MARK: - Sessions

public enum SessionStatus: String, Codable, Sendable {
    case recording, recorded, processing, processed, failed
}

/// File names inside a session folder.
public enum SessionFiles {
    public static let session = "session.json"
    public static let mic = "mic.wav"
    public static let system = "system.wav"
    public static let micClean = "mic.clean.wav"
    public static let transcriptJSON = "transcript.json"
    public static let transcriptMarkdown = "transcript.md"
    public static let minutes = "minutes.md"
}

/// One recorded meeting. Sessions hold real meeting content: nothing in the app deletes them.
public struct MeetingSession: Identifiable, Codable, Hashable, Sendable {
    /// Folder name, e.g. "2026-12-07_1227"; unique.
    public let id: String
    public var title: String
    public var startedAt: Date
    public var duration: TimeInterval
    public var status: SessionStatus
    public var micDeviceName: String?
    /// Seconds the mic channel's first sample came after the system channel's (negative: before).
    public var micStartOffset: Double
    /// Display names the owner gave to labels ("Persona 1" -> "Santi").
    public var speakerNames: [String: String]
    public var errorMessage: String?

    public init(id: String, title: String, startedAt: Date, duration: TimeInterval = 0,
                status: SessionStatus = .recording, micDeviceName: String? = nil,
                micStartOffset: Double = 0, speakerNames: [String: String] = [:], errorMessage: String? = nil) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.duration = duration
        self.status = status
        self.micDeviceName = micDeviceName
        self.micStartOffset = micStartOffset
        self.speakerNames = speakerNames
        self.errorMessage = errorMessage
    }
}

// MARK: - Transcript

public enum Channel: String, Codable, Sendable {
    case mic, system
}

public struct TranscriptTurn: Codable, Hashable, Sendable {
    public var speaker: String
    /// Seconds from the start of the meeting (the earlier channel's first sample).
    public var start: Double
    public var end: Double
    public var text: String
    public var channel: Channel

    public init(speaker: String, start: Double, end: Double, text: String, channel: Channel) {
        self.speaker = speaker
        self.start = start
        self.end = end
        self.text = text
        self.channel = channel
    }
}

public struct Transcript: Codable, Sendable, Equatable {
    /// Labels in order of first appearance.
    public var speakers: [String]
    public var turns: [TranscriptTurn]

    public init(speakers: [String], turns: [TranscriptTurn]) {
        self.speakers = speakers
        self.turns = turns
    }
}

/// The words used for speaker labels. Defaults are Spanish because they are meeting content
/// written for the owner, not interface text.
public struct SpeakerLabels: Sendable, Equatable {
    /// The owner (the microphone, or the voice that matches the voice print).
    public var owner: String
    /// Remote participants found on the system channel: "Persona 1", "Persona 2"...
    public var remotePrefix: String
    /// Other voices near the owner, heard by the microphone but not matching the voice print.
    public var roomPrefix: String

    public init(owner: String = "Yo", remotePrefix: String = "Persona", roomPrefix: String = "En la sala") {
        self.owner = owner
        self.remotePrefix = remotePrefix
        self.roomPrefix = roomPrefix
    }
}

// MARK: - Processing

public enum ProcessingStage: String, Sendable, CaseIterable {
    case loading, removingEcho, transcribingMic, transcribingSystem, diarizingSystem, diarizingMic, merging, done
}

/// One diarized stretch of audio with the speaker embedding the diarizer computed for it.
public struct SpeakerSegment: Codable, Sendable, Equatable {
    public var speakerID: String
    public var start: Double
    public var end: Double
    public var embedding: [Float]

    public init(speakerID: String, start: Double, end: Double, embedding: [Float]) {
        self.speakerID = speakerID
        self.start = start
        self.end = end
        self.embedding = embedding
    }
}

/// Decides which diarized speakers of the microphone channel are the owner.
/// Implemented by `OwnerVoiceMatcher` (VoicePrint/).
public protocol OwnerVoiceMatching: Sendable {
    func ownerSpeakerIDs(in segments: [SpeakerSegment]) -> Set<String>
}

public struct ProcessingOptions: Sendable {
    public var labels: SpeakerLabels
    /// nil: every word of the microphone is the owner's (no voice print enrolled).
    public var ownerVoice: (any OwnerVoiceMatching)?

    public init(labels: SpeakerLabels = SpeakerLabels(), ownerVoice: (any OwnerVoiceMatching)? = nil) {
        self.labels = labels
        self.ownerVoice = ownerVoice
    }
}

// MARK: - Minutes

/// Writes the meeting minutes (summary, participants, decisions, tasks) as Markdown.
/// Implemented by `ClaudeCLIMinutesGenerator` (Minutes/).
public protocol MinutesGenerating: Sendable {
    func minutes(for transcript: Transcript, session: MeetingSession) async throws -> String
}

public enum MeetingNotesError: Error, Equatable, LocalizedError {
    case notImplemented(String)
    case permissionDenied(String)
    case deviceUnavailable(String)
    case audioFailed(String)
    case processingFailed(String)
    case notFound(String)

    public var errorDescription: String? {
        switch self {
        case .notImplemented(let s), .permissionDenied(let s), .deviceUnavailable(let s),
             .audioFailed(let s), .processingFailed(let s), .notFound(let s):
            return s
        }
    }
}
