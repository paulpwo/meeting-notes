// ProcessRunner.swift
//
// Runs a command line tool once: prompt on stdin, stdout collected, a timeout, and errors that
// carry the end of stderr. Used by every agent engine (claude, pi, gentle-shell, opencode) and by
// their model listings.

import Foundation

enum ProcessRunner {
    /// Folders where command line tools usually live. GUI apps start with a minimal PATH, so these
    /// are searched first and also handed to the child (pi and gentle-shell are shell launchers
    /// that need node from the same places).
    static var commonBinDirectories: [String] {
        let home = NSHomeDirectory()
        return [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", home + "/.bun/bin",
                home + "/.npm-global/bin", home + "/.opencode/bin", home + "/.volta/bin", "/usr/bin", "/bin"]
    }

    /// The first executable named `name` in the common folders or the PATH.
    static func locate(_ name: String) -> URL? {
        let fromPath = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let fileManager = FileManager.default
        for dir in commonBinDirectories + fromPath {
            let path = dir + "/" + name
            if fileManager.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        return nil
    }

    /// Runs `executable` with `arguments`, writes `stdin` to it and returns stdout. `label` names
    /// the tool in errors ("the claude CLI"). Extra environment entries are added to the app's.
    static func run(executable: URL, arguments: [String], stdin prompt: String, timeout: TimeInterval,
                    label: String, environment extra: [String: String] = [:],
                    workingDirectory: URL? = nil) async throws -> String {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        let path = ([executable.deletingLastPathComponent().path] + commonBinDirectories
                    + (environment["PATH"] ?? "").split(separator: ":").map(String.init))
        var seen = Set<String>()
        environment["PATH"] = path.filter { seen.insert($0).inserted }.joined(separator: ":")
        for (key, value) in extra { environment[key] = value }
        process.environment = environment
        process.currentDirectoryURL = workingDirectory ?? isolatedWorkingDirectory()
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
                        "\(label) timed out after \(Int(timeout)) s\(stderrTail.isEmpty ? "" : ": " + stderrTail)"))
                } else if finished.terminationStatus != 0 {
                    continuation.resume(throwing: MeetingNotesError.processingFailed(
                        "\(label) exited with status \(finished.terminationStatus)\(stderrTail.isEmpty ? "" : ": " + stderrTail)"))
                } else {
                    continuation.resume(returning: String(decoding: outBuffer.data, as: UTF8.self))
                }
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: MeetingNotesError.processingFailed("could not start \(label): \(error.localizedDescription)"))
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
final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()
    func append(_ data: Data) { lock.lock(); storage.append(data); lock.unlock() }
    var data: Data { lock.lock(); defer { lock.unlock() }; return storage }
}

final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.lock(); flag = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

/// An empty folder under the user's caches where agents run, so they find no project files.
func isolatedWorkingDirectory() -> URL {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    let folder = caches.appendingPathComponent("MeetingNotes/claude-run", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}
