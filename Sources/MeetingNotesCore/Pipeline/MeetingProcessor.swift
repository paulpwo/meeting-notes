import Foundation

/// Turns a recorded session into a transcript. STUB: replaced by W1.
public final class MeetingProcessor: @unchecked Sendable {
    public init(store: SessionStore) {}
    public func process(_ session: MeetingSession, options: ProcessingOptions,
                        progress: @escaping @Sendable (ProcessingStage) -> Void) async throws -> Transcript {
        throw MeetingNotesError.notImplemented("MeetingProcessor.process")
    }
}
