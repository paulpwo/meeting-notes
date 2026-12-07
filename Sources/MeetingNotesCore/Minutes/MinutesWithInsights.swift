import Foundation

/// Minutes plus the decisions map from one claude run. STUB: replaced by writer WC.
public struct MinutesResult: Sendable, Equatable {
    public var markdown: String
    public var insights: MeetingInsights?
    public init(markdown: String, insights: MeetingInsights?) { self.markdown = markdown; self.insights = insights }
}

extension ClaudeCLIMinutesGenerator {
    /// Writes minutes.md and insights.json for the session; returns both.
    public func minutesWithInsights(for transcript: Transcript, session: MeetingSession) async throws -> MinutesResult {
        throw MeetingNotesError.notImplemented("minutesWithInsights")
    }
}

extension SessionStore {
    /// Decoded insights.json of a session, nil when absent or unreadable.
    public func insights(for session: MeetingSession) -> MeetingInsights? { nil }
}
