// MinutesWithInsights.swift
//
// One claude run, two outputs: the minutes (minutes.md, with the Mermaid decisions map appended)
// and the structured insights (insights.json) that drive the in-app decisions map. A missing or
// malformed JSON block never fails the run: the owner keeps the minutes and the map is simply absent.
// PRIVACY: same as ClaudeCLIMinutesGenerator, this sends the transcript to Anthropic.

import Foundation

/// Minutes plus the decisions map from one claude run.
public struct MinutesResult: Sendable, Equatable {
    /// The text written to minutes.md.
    public var markdown: String
    public var insights: MeetingInsights?
    public init(markdown: String, insights: MeetingInsights?) { self.markdown = markdown; self.insights = insights }
}

extension ClaudeCLIMinutesGenerator {
    /// Runs claude once, writes minutes.md and insights.json into the session folder and returns both.
    /// When the answer holds no usable JSON, insights.json from an earlier run (a derived file that no
    /// longer matches the new minutes) is removed and `insights` is nil.
    public func minutesWithInsights(for transcript: Transcript, session: MeetingSession,
                                    store: SessionStore = SessionStore()) async throws -> MinutesResult {
        guard FileManager.default.isExecutableFile(atPath: cliURL.path) else {
            throw MeetingNotesError.notFound("the claude CLI was not found at \(cliURL.path)")
        }
        let prompt = MinutesPrompt.build(for: transcript, session: session, ownerLabel: ownerLabel, includeInsights: true)
        let output = try await Self.run(cli: cliURL, stdin: prompt, timeout: timeout)
        let split = MinutesOutputParser.split(output)
        guard !split.markdown.isEmpty else {
            throw MeetingNotesError.processingFailed("the claude CLI returned empty minutes")
        }
        let insights = split.json.flatMap(MinutesOutputParser.parse(json:))
        var markdown = split.markdown
        if let insights {
            markdown = InsightsMermaid.appending(to: markdown, insights: insights, spanish: MinutesLanguage.looksSpanish(transcript))
        }
        markdown += "\n"

        let folder = store.folder(for: session)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(markdown.utf8).write(to: folder.appendingPathComponent(SessionFiles.minutes), options: .atomic)
        let insightsURL = folder.appendingPathComponent(SessionFiles.insights)
        if let insights {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(insights).write(to: insightsURL, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: insightsURL)
        }
        return MinutesResult(markdown: markdown, insights: insights)
    }
}

extension SessionStore {
    /// Decoded insights.json of a session, nil when absent or unreadable.
    public func insights(for session: MeetingSession) -> MeetingInsights? {
        guard let data = try? Data(contentsOf: folder(for: session).appendingPathComponent(SessionFiles.insights)) else { return nil }
        return try? JSONDecoder().decode(MeetingInsights.self, from: data)
    }
}
