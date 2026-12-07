import Foundation

/// The listening file of a session (playback.m4a). STUB: replaced by writer WA.
public enum PlaybackAudio {
    /// Returns the URL of playback.m4a, creating it first when missing or older than the recordings.
    public static func ensure(for session: MeetingSession, store: SessionStore) async throws -> URL {
        throw MeetingNotesError.notImplemented("PlaybackAudio.ensure")
    }
}
