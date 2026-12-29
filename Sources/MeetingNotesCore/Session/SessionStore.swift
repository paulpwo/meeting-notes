// SessionStore.swift
//
// Session folders under a root directory (Application Support by default). A session is a folder
// named by its id, "yyyy-MM-dd_HHmm" plus "-2", "-3" when taken, holding session.json (ISO-8601
// dates), the recorded WAV files and everything derived from them. Sessions hold real meeting
// content, so this type has no delete API: nothing in the app removes a session or its audio.

import Foundation

public final class SessionStore: @unchecked Sendable {
    /// ~/Library/Application Support/MeetingNotes/Sessions, or the folder in the
    /// MEETING_NOTES_SESSIONS_DIR environment variable (demos and screenshots with sample data only).
    public static var defaultRoot: URL {
        if let custom = ProcessInfo.processInfo.environment["MEETING_NOTES_SESSIONS_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MeetingNotes/Sessions", isDirectory: true)
    }

    public let root: URL
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    /// Ids of sessions a recorder in this process is writing right now; they must not be mistaken
    /// for a crashed recording when the list is read.
    private var activeIDs = Set<String>()

    public init(root: URL = SessionStore.defaultRoot, now: @escaping @Sendable () -> Date = { Date() }) {
        self.root = root
        self.now = now
    }

    public func folder(for session: MeetingSession) -> URL { root.appendingPathComponent(session.id, isDirectory: true) }

    // MARK: Active recordings

    /// Marks a session as being recorded by this process (the recorder calls this).
    public func markActive(_ id: String) { lock.lock(); activeIDs.insert(id); lock.unlock() }
    public func markInactive(_ id: String) { lock.lock(); activeIDs.remove(id); lock.unlock() }
    private func isActive(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return activeIDs.contains(id) }

    // MARK: Create, save, load

    /// Creates the folder and session.json of a new session starting now: a recording by default, or
    /// one that already has its audio (an imported file) with its status, duration and source.
    public func create(title: String?, status: SessionStatus = .recording, duration: TimeInterval = 0,
                       sourceFileName: String? = nil) throws -> MeetingSession {
        let started = now()
        let base = Self.idFormatter.string(from: started)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var id = base
        var n = 1
        // createDirectory without intermediates fails when the folder exists: that makes the check atomic.
        while true {
            do {
                try FileManager.default.createDirectory(at: root.appendingPathComponent(id), withIntermediateDirectories: false)
                break
            } catch CocoaError.fileWriteFileExists {
                n += 1
                id = "\(base)-\(n)"
            }
        }
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (trimmed?.isEmpty == false) ? trimmed! : "Meeting \(Self.titleFormatter.string(from: started))"
        let session = MeetingSession(id: id, title: name, startedAt: started, duration: duration, status: status,
                                     sourceFileName: sourceFileName)
        try save(session)
        return session
    }

    public func save(_ session: MeetingSession) throws {
        let folder = folder(for: session)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.encoder.encode(session).write(to: folder.appendingPathComponent(SessionFiles.session), options: .atomic)
    }

    /// Reads one session. A session still marked recording that no recorder of this process owns is
    /// a crash: its WAV headers are repaired and it becomes recorded, with the duration of the audio.
    public func load(id: String) throws -> MeetingSession {
        guard !id.isEmpty, !id.contains("/"), !id.contains("..") else { throw MeetingNotesError.notFound("invalid session id: \(id)") }
        let url = root.appendingPathComponent(id).appendingPathComponent(SessionFiles.session)
        guard let data = try? Data(contentsOf: url) else { throw MeetingNotesError.notFound("session not found: \(id)") }
        var session: MeetingSession
        do { session = try Self.decoder.decode(MeetingSession.self, from: data) } catch {
            throw MeetingNotesError.notFound("session.json unreadable in \(id): \(error.localizedDescription)")
        }
        if session.status == .recording, !isActive(id) {
            session = recoverCrashed(session)
        }
        return session
    }

    /// Every readable session, newest first. Folders without a readable session.json are skipped.
    public func list() -> [MeetingSession] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        let sessions = names.compactMap { try? load(id: $0) }
        return sessions.sorted { ($0.startedAt, $0.id) > ($1.startedAt, $1.id) }
    }

    /// The transcript.json of a processed session, or nil when absent or unreadable.
    public func transcript(for session: MeetingSession) -> Transcript? {
        let url = folder(for: session).appendingPathComponent(SessionFiles.transcriptJSON)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Transcript.self, from: data)
    }

    // MARK: Crash recovery

    private func recoverCrashed(_ session: MeetingSession) -> MeetingSession {
        let dir = folder(for: session)
        var samples: [String: Int] = [:]
        for name in [SessionFiles.mic, SessionFiles.system] {
            let url = dir.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            _ = try? WavFile.repair(url)
            samples[name] = WavFile.sampleCount(at: url)
        }
        var fixed = session
        fixed.duration = Self.duration(micSamples: samples[SessionFiles.mic] ?? 0,
                                       systemSamples: samples[SessionFiles.system] ?? 0,
                                       micStartOffset: session.micStartOffset)
        fixed.status = .recorded
        try? save(fixed)
        return fixed
    }

    /// Meeting length from the samples of both channels and the offset between their first samples.
    static func duration(micSamples: Int, systemSamples: Int, micStartOffset: Double) -> TimeInterval {
        let rate = Double(WavFile.sampleRate)
        let mic = Double(micSamples) / rate + max(0, micStartOffset)
        let system = Double(systemSamples) / rate + max(0, -micStartOffset)
        return max(mic, system)
    }

    // MARK: Coding

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private static let idFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HHmm"
        return f
    }()

    private static let titleFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()
}
