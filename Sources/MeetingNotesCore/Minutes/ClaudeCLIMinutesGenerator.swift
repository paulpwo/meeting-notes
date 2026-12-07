// ClaudeCLIMinutesGenerator.swift
//
// Meeting minutes through the local `claude` CLI (`claude -p`, prompt on stdin, no tools).
//
// PRIVACY: this sends the whole transcript to Anthropic. It must only run when the owner asks for
// minutes; the caller decides. Never call it from enrolment, recording or processing.

import Foundation

/// Builds the instructions and the transcript text sent to the model. Pure, so it can be tested.
public enum MinutesPrompt {
    /// The transcript as "**speaker** [mm:ss]: text" lines, with the owner's renamed labels applied.
    public static func transcriptLines(for transcript: Transcript, session: MeetingSession) -> String {
        transcript.turns.map { turn in
            let name = session.speakerNames[turn.speaker] ?? turn.speaker
            let total = max(Int(turn.start), 0)
            let stamp = String(format: "%02d:%02d", total / 60, total % 60)
            return "**\(name)** [\(stamp)]: \(turn.text)"
        }.joined(separator: "\n")
    }

    /// The full prompt: English instructions, output in the transcript's language.
    public static func build(for transcript: Transcript, session: MeetingSession, ownerLabel: String = SpeakerLabels().owner) -> String {
        let ownerName = session.speakerNames[ownerLabel] ?? ownerLabel
        let names = transcript.speakers.map { session.speakerNames[$0] ?? $0 }
        let date = DateFormatter.minutesDate.string(from: session.startedAt)
        return """
        You write meeting minutes from an automatic transcript. Write the whole answer in the same \
        language as the transcript. Output only Markdown, with no preamble and no closing remarks.

        Rules:
        - Use only what the transcript says. Never invent facts, names, dates, figures or decisions.
        - The transcript is automatic and may contain recognition errors; fix an obvious error only when \
        the context makes it certain, and mention the doubtful passages in the quality note.
        - Speaker labels come from an automatic speaker separation and may be wrong.
        - The label "\(ownerName)" is the person who recorded the meeting (the owner of these notes); \
        in Participants give it the identity "the person who recorded the meeting" unless the transcript names them.

        Produce exactly these sections, in this order:
        1. A title line: "# <title>" (use "\(session.title)" unless the content clearly calls for a better one).
        2. A line with the date: \(date).
        3. "## Participants": a table with the columns Label | Likely identity | How it was deduced. \
        Give a likely identity only when the transcript itself says it (someone is addressed or introduces \
        themselves by name); otherwise write "unknown". Say how it was deduced, quoting the evidence.
        4. "## Summary": a short summary of what the meeting was about.
        5. "## Decisions": the decisions that were made, or say that none were made.
        6. "## Tasks": a numbered list of the tasks that came out of the meeting, each with its owner when \
        the transcript says who, or "(probable: <name>)" when you infer it, or "(owner not stated)".
        7. "## Other data": other data mentioned (dates, figures, names, links, open questions).
        8. "## Transcript quality": a short note on quality problems that affect reliability (recognition \
        errors, cut-off sentences, doubtful speaker labels).

        Meeting: \(session.title)
        Date: \(date)
        Participants (labels): \(names.joined(separator: ", "))

        Transcript:

        \(transcriptLines(for: transcript, session: session))
        """
    }
}

extension DateFormatter {
    fileprivate static let minutesDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()
}

/// Minutes through the local `claude` CLI. See the privacy note at the top of the file.
public struct ClaudeCLIMinutesGenerator: MinutesGenerating {
    private let cliURL: URL
    private let timeout: TimeInterval

    /// Where `claude` usually lives. GUI apps get a minimal PATH, so the fixed paths come first.
    public static func locateCLI() -> URL? {
        let fixed = [
            NSHomeDirectory() + "/.local/bin/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
        ]
        let fromPath = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map { String($0) + "/claude" }
        let fileManager = FileManager.default
        for path in fixed + fromPath where fileManager.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    /// Label of the owner in transcripts ("Yo" by default), so the minutes know who recorded.
    private let ownerLabel: String

    public init(cliURL: URL, timeout: TimeInterval = 300, ownerLabel: String = SpeakerLabels().owner) {
        self.cliURL = cliURL
        self.ownerLabel = ownerLabel
        self.timeout = timeout
    }

    public func minutes(for transcript: Transcript, session: MeetingSession) async throws -> String {
        guard FileManager.default.isExecutableFile(atPath: cliURL.path) else {
            throw MeetingNotesError.notFound("the claude CLI was not found at \(cliURL.path)")
        }
        let prompt = MinutesPrompt.build(for: transcript, session: session, ownerLabel: ownerLabel)
        let output = try await Self.run(cli: cliURL, stdin: prompt, timeout: timeout)
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw MeetingNotesError.processingFailed("the claude CLI returned empty minutes")
        }
        return text + "\n"
    }

    /// Runs `claude -p` non-interactively: prompt on stdin, no tools, nothing saved to disk.
    private static func run(cli: URL, stdin prompt: String, timeout: TimeInterval) async throws -> String {
        let process = Process()
        process.executableURL = cli
        // Isolated from the owner's own Claude Code setup: only project settings are loaded and the run
        // happens in an empty folder of the app's caches, so user hooks, plugins, MCP servers and
        // CLAUDE.md files neither run nor reach the prompt (one of them made macOS ask for access to
        // ~/Documents). The login itself still comes from the keychain, as for any claude run.
        process.arguments = ["-p", "--output-format", "text", "--no-session-persistence", "--tools", "",
                             "--setting-sources", "project", "--strict-mcp-config"]
        process.currentDirectoryURL = isolatedWorkingDirectory()
        let input = Pipe(), output = Pipe(), error = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = error

        let outBuffer = LockedData(), errBuffer = LockedData()
        output.fileHandleForReading.readabilityHandler = { outBuffer.append($0.availableData) }
        error.fileHandleForReading.readabilityHandler = { errBuffer.append($0.availableData) }
        let timedOut = LockedFlag()

        return try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { finished in
                output.fileHandleForReading.readabilityHandler = nil
                error.fileHandleForReading.readabilityHandler = nil
                // After a timeout a grandchild may still hold the pipes open; do not wait for it.
                if !timedOut.value {
                    outBuffer.append(output.fileHandleForReading.readDataToEndOfFile())
                    errBuffer.append(error.fileHandleForReading.readDataToEndOfFile())
                }
                let stderrTail = String(decoding: errBuffer.data.suffix(2_000), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if timedOut.value {
                    continuation.resume(throwing: MeetingNotesError.processingFailed(
                        "the claude CLI timed out after \(Int(timeout)) s\(stderrTail.isEmpty ? "" : ": " + stderrTail)"))
                } else if finished.terminationStatus != 0 {
                    continuation.resume(throwing: MeetingNotesError.processingFailed(
                        "the claude CLI exited with status \(finished.terminationStatus)\(stderrTail.isEmpty ? "" : ": " + stderrTail)"))
                } else {
                    continuation.resume(returning: String(decoding: outBuffer.data, as: UTF8.self))
                }
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: MeetingNotesError.processingFailed("could not start the claude CLI: \(error.localizedDescription)"))
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if process.isRunning {
                    timedOut.set()
                    process.terminate()
                }
            }
            // Feed the prompt from a background queue so a large transcript cannot block on a full pipe.
            DispatchQueue.global().async {
                try? input.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
                try? input.fileHandleForWriting.close()
            }
        }
    }
}

/// Thread-safe byte accumulator for the pipe handlers.
private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()
    func append(_ data: Data) { lock.lock(); storage.append(data); lock.unlock() }
    var data: Data { lock.lock(); defer { lock.unlock() }; return storage }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.lock(); flag = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

/// An empty folder under the user's caches where the claude CLI runs, so it finds no project files.
private func isolatedWorkingDirectory() -> URL {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    let folder = caches.appendingPathComponent("MeetingNotes/claude-run", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}
