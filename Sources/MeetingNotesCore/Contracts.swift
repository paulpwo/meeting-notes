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
    /// Both channels mixed on one timeline for listening (mic raw, not gated, plus system).
    public static let playback = "playback.m4a"
    /// Topics, decisions and tasks extracted with the minutes; drives the decisions map.
    public static let insights = "insights.json"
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
    /// Name of the audio or video file the session was imported from; nil for a live recording.
    public var sourceFileName: String?

    public init(id: String, title: String, startedAt: Date, duration: TimeInterval = 0,
                status: SessionStatus = .recording, micDeviceName: String? = nil,
                micStartOffset: Double = 0, speakerNames: [String: String] = [:], errorMessage: String? = nil,
                sourceFileName: String? = nil) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.duration = duration
        self.status = status
        self.micDeviceName = micDeviceName
        self.micStartOffset = micStartOffset
        self.speakerNames = speakerNames
        self.errorMessage = errorMessage
        self.sourceFileName = sourceFileName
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
    /// Word timings on the meeting timeline, for highlighting the word being played. Absent in
    /// transcripts written before playback existed; then the whole turn is highlighted.
    public var words: [TranscriptWord]?

    public init(speaker: String, start: Double, end: Double, text: String, channel: Channel,
                words: [TranscriptWord]? = nil) {
        self.speaker = speaker
        self.start = start
        self.end = end
        self.text = text
        self.channel = channel
        self.words = words
    }
}

/// One recognized word with its time on the meeting timeline (seconds).
public struct TranscriptWord: Codable, Hashable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double

    public init(text: String, start: Double, end: Double) {
        self.text = text
        self.start = start
        self.end = end
    }
}

public struct Transcript: Codable, Sendable, Equatable {
    /// Labels in order of first appearance.
    public var speakers: [String]
    public var turns: [TranscriptTurn]
    /// The speech recognition engine that produced the words ("nemotron" or "parakeet"). Absent in
    /// transcripts written before engines were selectable (they came from Parakeet v3).
    public var asrEngine: String?

    public init(speakers: [String], turns: [TranscriptTurn], asrEngine: String? = nil) {
        self.speakers = speakers
        self.turns = turns
        self.asrEngine = asrEngine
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
    /// Waiting for another session to finish; set by the app, never reported by the processor.
    case queued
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
    /// Engine for this run only; nil uses the active engine chosen in Settings.
    public var asrEngine: AsrEngine?

    public init(labels: SpeakerLabels = SpeakerLabels(), ownerVoice: (any OwnerVoiceMatching)? = nil,
                asrEngine: AsrEngine? = nil) {
        self.labels = labels
        self.ownerVoice = ownerVoice
        self.asrEngine = asrEngine
    }
}

// MARK: - Insights (decisions map)

/// Structured content of a meeting, extracted together with the minutes. Times are seconds on the
/// meeting timeline when the model could place them (nil otherwise), so the map can jump the
/// player to the moment something was said.
public struct MeetingInsights: Codable, Sendable, Equatable {
    public struct Topic: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var summary: String
        public var start: Double?
        public init(id: String, title: String, summary: String, start: Double? = nil) {
            self.id = id; self.title = title; self.summary = summary; self.start = start
        }
    }
    public struct Decision: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var text: String
        public var topicID: String?
        public var madeBy: String?
        public var at: Double?
        public init(id: String, text: String, topicID: String? = nil, madeBy: String? = nil, at: Double? = nil) {
            self.id = id; self.text = text; self.topicID = topicID; self.madeBy = madeBy; self.at = at
        }
    }
    public struct ActionItem: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var text: String
        /// Display name of the person responsible, as the transcript names them.
        public var owner: String?
        /// True when the owner is inferred rather than stated.
        public var ownerInferred: Bool
        public var due: String?
        public var decisionID: String?
        public var topicID: String?
        public var at: Double?
        public init(id: String, text: String, owner: String? = nil, ownerInferred: Bool = false, due: String? = nil,
                    decisionID: String? = nil, topicID: String? = nil, at: Double? = nil) {
            self.id = id; self.text = text; self.owner = owner; self.ownerInferred = ownerInferred; self.due = due
            self.decisionID = decisionID; self.topicID = topicID; self.at = at
        }
    }

    public var topics: [Topic]
    public var decisions: [Decision]
    public var tasks: [ActionItem]

    public init(topics: [Topic] = [], decisions: [Decision] = [], tasks: [ActionItem] = []) {
        self.topics = topics; self.decisions = decisions; self.tasks = tasks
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
    /// No speech recognition model is downloaded (or the requested one is not): the app shows
    /// "download a model in Settings".
    case noModelDownloaded(String)
    /// A model cannot be deleted while a transcription is using it.
    case modelInUse(String)

    public var errorDescription: String? {
        switch self {
        case .notImplemented(let s), .permissionDenied(let s), .deviceUnavailable(let s),
             .audioFailed(let s), .processingFailed(let s), .notFound(let s),
             .noModelDownloaded(let s), .modelInUse(let s):
            return s
        }
    }
}
