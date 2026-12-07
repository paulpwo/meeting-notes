import Foundation

/// Session folders under Application Support. STUB: replaced by W1.
public final class SessionStore: @unchecked Sendable {
    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MeetingNotes/Sessions", isDirectory: true)
    }
    public let root: URL
    public init(root: URL = SessionStore.defaultRoot) { self.root = root }
    public func folder(for session: MeetingSession) -> URL { root.appendingPathComponent(session.id, isDirectory: true) }
    public func list() -> [MeetingSession] { [] }
    public func create(title: String?) throws -> MeetingSession { throw MeetingNotesError.notImplemented("SessionStore.create") }
    public func save(_ session: MeetingSession) throws { throw MeetingNotesError.notImplemented("SessionStore.save") }
    public func load(id: String) throws -> MeetingSession { throw MeetingNotesError.notImplemented("SessionStore.load") }
    public func transcript(for session: MeetingSession) -> Transcript? { nil }
}
