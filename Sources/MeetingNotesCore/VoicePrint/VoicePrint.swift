import Foundation

/// The owner's voice print. STUB: replaced by W2.
public struct VoicePrint: Codable, Sendable, Equatable {
    public var embedding: [Float]
    public var createdAt: Date
    public var seconds: Double
    public var threshold: Float
    public init(embedding: [Float], createdAt: Date, seconds: Double, threshold: Float) {
        self.embedding = embedding; self.createdAt = createdAt; self.seconds = seconds; self.threshold = threshold
    }
}

public final class VoicePrintStore: @unchecked Sendable {
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MeetingNotes/voiceprint.json")
    }
    public init(url: URL = VoicePrintStore.defaultURL) {}
    public func load() -> VoicePrint? { nil }
    public func save(_ print: VoicePrint) throws { throw MeetingNotesError.notImplemented("VoicePrintStore.save") }
    public func clear() throws {}
}

public final class VoicePrintEnroller: @unchecked Sendable {
    public init() {}
    public func enroll(audioURL: URL) async throws -> VoicePrint { throw MeetingNotesError.notImplemented("VoicePrintEnroller.enroll") }
}

public struct OwnerVoiceMatcher: OwnerVoiceMatching {
    public init(print: VoicePrint) {}
    public func ownerSpeakerIDs(in segments: [SpeakerSegment]) -> Set<String> { [] }
}
