import Foundation

/// Records the chosen microphone and the system audio into a new session. STUB: replaced by W1.
public final class MeetingRecorder: @unchecked Sendable {
    public init(store: SessionStore) {}
    public var isRecording: Bool { false }
    public func start(title: String?, options: RecordingOptions,
                      onEvent: @escaping @Sendable (RecorderEvent) -> Void) throws -> MeetingSession {
        throw MeetingNotesError.notImplemented("MeetingRecorder.start")
    }
    public func stop() async throws -> MeetingSession {
        throw MeetingNotesError.notImplemented("MeetingRecorder.stop")
    }
}
