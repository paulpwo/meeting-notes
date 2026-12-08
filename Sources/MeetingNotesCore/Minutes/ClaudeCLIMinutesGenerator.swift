// ClaudeCLIMinutesGenerator.swift
//
// The minutes prompt, and the agent engines: an installed command line agent (claude, pi,
// gentle-shell or opencode) runs once, prompt on stdin, with no tools, no saved session and none of
// the owner's own extensions, hooks or MCP servers.
//
// PRIVACY: this sends the whole transcript to the agent's model provider. It must only run when the
// owner asks for minutes; the caller decides. Never call it from enrolment, recording or processing.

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

    /// Extra instructions for the decisions map: one fenced JSON block after the Markdown, matching
    /// `MeetingInsights`. Ends with a blank line so it can sit before the meeting data.
    static let insightsInstructions = """
        After the Markdown, on a new line, append exactly one fenced code block labelled json (open it with \
        ```json and close it with ```) and nothing after it. The block holds one JSON object and no other text:
        {"topics":[{"id":"t1","title":"...","summary":"one sentence","start":75}],\
        "decisions":[{"id":"d1","text":"...","topicID":"t1","madeBy":"name or null","at":75}],\
        "tasks":[{"id":"a1","text":"...","owner":"name or null","ownerInferred":false,"due":"as said, or null",\
        "decisionID":"d1 or null","topicID":"t1 or null","at":75}]}
        Rules for the JSON:
        - It describes the same decisions and tasks as the Markdown sections; do not add anything the transcript does not say.
        - ids are unique short strings (t1, t2... for topics, d1... for decisions, a1... for tasks). topicID and \
        decisionID must be ids that exist in the same object, or null. Use 3 to 8 topics, in the order discussed.
        - start and at are numbers of seconds, taken from the [mm:ss] stamp of the turn where it was said \
        (01:15 is 75); null when you are not sure.
        - owner and madeBy are the display name exactly as it appears in the transcript labels; ownerInferred is \
        true only when you inferred the owner. due is the deadline in the transcript's words, or null.
        - Write titles, summaries and texts in the same language as the transcript.

        """

    /// The full prompt: English instructions, output in the transcript's language.
    public static func build(for transcript: Transcript, session: MeetingSession, ownerLabel: String = SpeakerLabels().owner,
                             includeInsights: Bool = false) -> String {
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

        \(includeInsights ? insightsInstructions : "")Meeting: \(session.title)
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

/// Something that turns the minutes prompt into text. Every engine conforms; the minutes and the
/// decisions map are built on top of it (see MinutesWithInsights.swift).
public protocol MinutesTextGenerating: MinutesGenerating {
    /// Label of the owner in transcripts ("Yo" by default), so the minutes know who recorded.
    var ownerLabel: String { get }
    /// Names the engine in errors ("the claude CLI", "the API").
    var sourceLabel: String { get }
    func complete(prompt: String) async throws -> String
}

extension MinutesTextGenerating {
    public func minutes(for transcript: Transcript, session: MeetingSession) async throws -> String {
        let prompt = MinutesPrompt.build(for: transcript, session: session, ownerLabel: ownerLabel)
        let text = try await complete(prompt: prompt).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw MeetingNotesError.processingFailed("\(sourceLabel) returned empty minutes")
        }
        return text + "\n"
    }
}

/// An installed agent run once from the command line. See the privacy note at the top of the file.
public struct AgentCLIMinutesGenerator: MinutesTextGenerating {
    public let agent: MinutesEngine
    public let cliURL: URL
    public let model: String?
    public let effort: String?
    let timeout: TimeInterval
    public let ownerLabel: String

    /// Where `claude` usually lives.
    public static func locateCLI() -> URL? { locate(.claudeCode) }

    /// The agent's command, or nil when it is not installed (or the engine is not an agent).
    public static func locate(_ agent: MinutesEngine) -> URL? {
        agent.commandName.flatMap(ProcessRunner.locate)
    }

    public init(cliURL: URL, agent: MinutesEngine = .claudeCode, model: String? = nil, effort: String? = nil,
                timeout: TimeInterval = 600, ownerLabel: String = SpeakerLabels().owner) {
        self.agent = agent
        self.cliURL = cliURL
        self.model = model
        self.effort = effort
        self.timeout = timeout
        self.ownerLabel = ownerLabel
    }

    public var sourceLabel: String { "the \(agent.commandName ?? agent.rawValue) CLI" }

    /// Pi's system prompt replaces its default coding-assistant one.
    static let systemPrompt = "You write meeting minutes from automatic transcripts. Follow the user's instructions exactly and answer with the requested document only."

    /// OpenCode has no flag that turns every tool off, so the run gets an inline agent with all
    /// tools disabled and every permission denied.
    static let openCodeConfig: String = {
        let config: [String: Any] = [
            "permission": ["*": "deny"],
            "tools": ["*": false],
            "agent": ["meeting-notes": ["mode": "primary", "description": "Writes meeting minutes",
                                        "prompt": systemPrompt, "tools": ["*": false]]],
        ]
        let data = (try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }()

    /// The command line for one run. Pure, so it can be tested.
    public static func arguments(agent: MinutesEngine, model: String?, effort: String?) -> [String] {
        switch agent {
        case .claudeCode:
            // Isolated from the owner's own Claude Code setup: only project settings are loaded and the
            // run happens in an empty folder of the app's caches, so user hooks, plugins, MCP servers and
            // CLAUDE.md files neither run nor reach the prompt. The login still comes from the keychain.
            var args = ["-p", "--output-format", "text", "--no-session-persistence", "--tools", "",
                        "--setting-sources", "project", "--strict-mcp-config"]
            if let model { args += ["--model", model] }
            if let effort { args += ["--effort", effort] }
            return args
        case .pi, .gentleShell:
            var args = ["-p", "--mode", "text", "--no-tools", "--no-session", "--no-extensions", "--no-skills",
                        "--no-prompt-templates", "--no-context-files", "--no-mcp", "--no-approve", "--no-themes",
                        "--system-prompt", systemPrompt]
            if let model { args += ["--model", model] }
            if let effort { args += ["--thinking", effort] }
            // gentle-shell is Pi with its own home: Pi's flags go after "--".
            return agent == .gentleShell ? ["--"] + args : args
        case .opencode:
            var args = ["run", "--standalone", "--agent", "meeting-notes", "--format", "json"]
            // The effort is the model variant, so it needs a model.
            if let model { args += ["-m", effort.map { model + "#" + $0 } ?? model] }
            return args
        case .customAPI:
            return []
        }
    }

    /// Model ids are free text typed by the owner: one that looks like a flag, holds spaces or (for
    /// OpenCode) a variant marker would change the command line, so it is refused. The effort must be
    /// one the agent knows.
    public static func validate(model: String?, effort: String?, agent: MinutesEngine) throws {
        if let model, model.hasPrefix("-") || model.contains(where: \.isWhitespace) || model.contains("#") {
            throw MeetingNotesError.processingFailed("the model id \(model) is not valid")
        }
        if let effort, !agent.effortLevels().contains(effort) {
            throw MeetingNotesError.processingFailed("unknown effort \(effort); use one of \(agent.effortLevels().joined(separator: ", "))")
        }
    }

    public func complete(prompt: String) async throws -> String {
        try Self.validate(model: model, effort: effort, agent: agent)
        guard FileManager.default.isExecutableFile(atPath: cliURL.path) else {
            throw MeetingNotesError.notFound("\(sourceLabel) was not found at \(cliURL.path)")
        }
        let output = try await ProcessRunner.run(
            executable: cliURL, arguments: Self.arguments(agent: agent, model: model, effort: effort),
            stdin: prompt, timeout: timeout, label: sourceLabel,
            environment: agent == .opencode ? ["OPENCODE_CONFIG_CONTENT": Self.openCodeConfig] : [:])
        return agent == .opencode ? try Self.openCodeText(fromJSONLines: output) : output
    }

    /// The answer text from `opencode run --format json`: one JSON event per line; text parts are
    /// joined, an error event becomes an error.
    public static func openCodeText(fromJSONLines output: String) throws -> String {
        var text = ""
        for line in output.split(whereSeparator: \.isNewline) {
            guard let data = line.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let type = event["type"] as? String
            let part = event["part"] as? [String: Any]
            if type == "text", let piece = part?["text"] as? String {
                text += piece
            } else if type == "error" {
                let error = event["error"] as? [String: Any]
                let message = (error?["data"] as? [String: Any])?["message"] as? String
                    ?? error?["message"] as? String ?? error?["name"] as? String ?? "unknown error"
                throw MeetingNotesError.processingFailed("the opencode CLI failed: \(message)")
            }
        }
        return text
    }

    // MARK: Models

    /// A model an engine offers.
    public struct ModelOption: Hashable, Sendable, Identifiable {
        public let id: String
        /// False when the agent says the model does not think, so effort does not apply.
        public let supportsEffort: Bool
        public init(id: String, supportsEffort: Bool = true) { self.id = id; self.supportsEffort = supportsEffort }
    }

    /// Claude Code has no model listing; these aliases always follow the latest models.
    public static let claudeAliases = ["sonnet", "opus", "haiku"]

    /// The models the agent offers with the owner's sign-ins.
    public static func listModels(agent: MinutesEngine, cliURL: URL) async throws -> [ModelOption] {
        switch agent {
        case .claudeCode:
            return claudeAliases.map { ModelOption(id: $0) }
        case .pi, .gentleShell:
            let args = (agent == .gentleShell ? ["--"] : []) + ["--list-models"]
            let output = try await ProcessRunner.run(executable: cliURL, arguments: args, stdin: "", timeout: 60,
                                                     label: "the \(agent.commandName ?? "") CLI")
            return parsePiModels(output)
        case .opencode:
            let output = try await ProcessRunner.run(executable: cliURL, arguments: ["models", "--standalone"], stdin: "",
                                                     timeout: 60, label: "the opencode CLI")
            return output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.contains("/") && !$0.contains(" ") }.map { ModelOption(id: $0) }
        case .customAPI:
            return []
        }
    }

    /// `pi --list-models` prints a table: provider, model, context, max-out, thinking, images.
    public static func parsePiModels(_ output: String) -> [ModelOption] {
        var options: [ModelOption] = []
        var columns: [String]?
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            if fields.first == "provider", fields.dropFirst().first == "model" { columns = fields; continue }
            guard let columns, fields.count >= 2 else { continue }
            let thinkingIndex = columns.firstIndex(of: "thinking")
            let thinks = thinkingIndex.map { $0 < fields.count ? fields[$0] != "no" : true } ?? true
            options.append(ModelOption(id: fields[0] + "/" + fields[1], supportsEffort: thinks))
        }
        return options
    }
}

/// The original name, kept for callers that only use Claude Code.
public typealias ClaudeCLIMinutesGenerator = AgentCLIMinutesGenerator
