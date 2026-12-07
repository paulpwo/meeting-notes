// MinutesTests.swift
//
// The minutes prompt (pure function) and the CLI runner, exercised against a fake `claude`
// script in a scratch folder: the real CLI is never called.

import XCTest
@testable import MeetingNotesCore

final class MinutesTests: XCTestCase {
    private let transcript = Transcript(
        speakers: ["Yo", "Persona 1"],
        turns: [
            TranscriptTurn(speaker: "Yo", start: 3, end: 9, text: "Hola, empecemos.", channel: .mic),
            TranscriptTurn(speaker: "Persona 1", start: 75.4, end: 80, text: "Yo preparo el informe.", channel: .system),
        ])
    private var session: MeetingSession {
        MeetingSession(id: "2026-12-07_1000", title: "Weekly sync", startedAt: Date(timeIntervalSince1970: 1_796_000_000),
                       speakerNames: ["Persona 1": "Santi"])
    }

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("minutes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func fakeCLI(_ body: String, in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent("claude")
        try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    // MARK: prompt

    func testPromptHasEverySectionAndRenamedSpeakers() {
        let prompt = MinutesPrompt.build(for: transcript, session: session)
        for section in ["# <title>", "## Participants", "Likely identity", "How it was deduced", "## Summary",
                        "## Decisions", "## Tasks", "probable", "## Other data", "## Transcript quality",
                        "Never invent", "same language"] {
            XCTAssertTrue(prompt.contains(section), "missing: \(section)")
        }
        XCTAssertTrue(prompt.contains("**Yo** [00:03]: Hola, empecemos."))
        XCTAssertTrue(prompt.contains("**Santi** [01:15]: Yo preparo el informe."))
        XCTAssertFalse(prompt.contains("**Persona 1**"))
        XCTAssertTrue(prompt.contains("Weekly sync"))
    }

    // MARK: CLI

    func testLocateCLIReturnsAnExecutableOrNil() {
        if let url = ClaudeCLIMinutesGenerator.locateCLI() {
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: url.path))
        }
    }

    func testSuccessReturnsMarkdownAndSendsPromptOnStdin() async throws {
        let dir = try scratch()
        let captured = dir.appendingPathComponent("stdin.txt")
        let cli = try fakeCLI("echo \"$@\" > '\(dir.path)/args.txt'\ncat > '\(captured.path)'\necho '# Minutes'\necho 'Fixed body'", in: dir)
        let text = try await ClaudeCLIMinutesGenerator(cliURL: cli).minutes(for: transcript, session: session)
        XCTAssertEqual(text, "# Minutes\nFixed body\n")
        XCTAssertEqual(try String(contentsOf: captured, encoding: .utf8), MinutesPrompt.build(for: transcript, session: session))
        let args = try String(contentsOf: dir.appendingPathComponent("args.txt"), encoding: .utf8)
        XCTAssertTrue(args.contains("-p"))
    }

    func testNonZeroExitMapsToErrorWithStderrTail() async throws {
        let dir = try scratch()
        let cli = try fakeCLI("cat > /dev/null\necho 'not logged in' >&2\nexit 1", in: dir)
        do {
            _ = try await ClaudeCLIMinutesGenerator(cliURL: cli).minutes(for: transcript, session: session)
            XCTFail("expected an error")
        } catch let error as MeetingNotesError {
            guard case .processingFailed(let message) = error else { return XCTFail("wrong case \(error)") }
            XCTAssertTrue(message.contains("not logged in"))
            XCTAssertTrue(message.contains("status 1"))
        }
    }

    func testEmptyOutputIsAnError() async throws {
        let dir = try scratch()
        let cli = try fakeCLI("cat > /dev/null\nprintf '  \\n'", in: dir)
        do {
            _ = try await ClaudeCLIMinutesGenerator(cliURL: cli).minutes(for: transcript, session: session)
            XCTFail("expected an error")
        } catch let error as MeetingNotesError {
            XCTAssertEqual(error, .processingFailed("the claude CLI returned empty minutes"))
        }
    }

    func testTimeoutIsAnError() async throws {
        let dir = try scratch()
        let cli = try fakeCLI("echo 'partial' >&2\nexec sleep 30", in: dir)
        let started = Date()
        do {
            _ = try await ClaudeCLIMinutesGenerator(cliURL: cli, timeout: 1).minutes(for: transcript, session: session)
            XCTFail("expected an error")
        } catch let error as MeetingNotesError {
            guard case .processingFailed(let message) = error else { return XCTFail("wrong case") }
            XCTAssertTrue(message.contains("timed out"))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testMissingCLIIsNotFound() async {
        let cli = URL(fileURLWithPath: "/nonexistent/claude")
        do {
            _ = try await ClaudeCLIMinutesGenerator(cliURL: cli).minutes(for: transcript, session: session)
            XCTFail("expected an error")
        } catch let error as MeetingNotesError {
            guard case .notFound = error else { return XCTFail("wrong case") }
        } catch { XCTFail("\(error)") }
    }
}
