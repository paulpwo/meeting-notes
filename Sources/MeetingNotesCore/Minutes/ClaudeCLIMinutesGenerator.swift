import Foundation

/// Minutes through the local `claude` CLI. STUB: replaced by W2.
public struct ClaudeCLIMinutesGenerator: MinutesGenerating {
    public static func locateCLI() -> URL? { nil }
    public init(cliURL: URL) {}
    public func minutes(for transcript: Transcript, session: MeetingSession) async throws -> String {
        throw MeetingNotesError.notImplemented("ClaudeCLIMinutesGenerator.minutes")
    }
}
