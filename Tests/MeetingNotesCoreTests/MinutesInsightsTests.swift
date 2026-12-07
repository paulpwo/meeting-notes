// MinutesInsightsTests.swift
//
// Insights extraction: splitting the model output into minutes and JSON, the tolerant parser, the
// graph model, the Mermaid export, and a whole run against a fake `claude` script (the real CLI is
// never called).

import XCTest
@testable import MeetingNotesCore

final class MinutesInsightsTests: XCTestCase {
    private let json = """
    {"topics":[{"id":"t1","title":"Launch date","summary":"Move the launch.","start":75},
               {"id":"t2","title":"Budget","summary":"Keep it."}],
     "decisions":[{"id":"d1","text":"Launch on Jan 22","topicID":"t1","madeBy":"Santi","at":80.5},
                  {"id":"d2","text":"Keep budget","topicID":"t2"}],
     "tasks":[{"id":"a1","text":"Talk to the agency","owner":"Carolina","ownerInferred":false,"due":"tomorrow","decisionID":"d1","topicID":"t1","at":90},
              {"id":"a2","text":"Review texts","owner":"Santi","ownerInferred":true,"topicID":"t2"},
              {"id":"a3","text":"Send minutes","owner":null}]}
    """

    private let transcript = Transcript(
        speakers: ["Yo", "Persona 1"],
        turns: [TranscriptTurn(speaker: "Yo", start: 3, end: 9, text: "Hola, empecemos con la reunión de hoy.", channel: .mic),
                TranscriptTurn(speaker: "Persona 1", start: 75, end: 80, text: "Yo preparo el informe para el lanzamiento.", channel: .system)])
    private var session: MeetingSession {
        MeetingSession(id: "2026-12-07_1000", title: "Weekly sync", startedAt: Date(timeIntervalSince1970: 1_796_000_000))
    }

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("insights-\(UUID().uuidString)")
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

    // MARK: split

    func testSplitSeparatesTheJSONBlockFromTheMarkdown() {
        let output = "# Title\n\n## Summary\nText\n\n```json\n{\"topics\":[]}\n```\n"
        let split = MinutesOutputParser.split(output)
        XCTAssertEqual(split.markdown, "# Title\n\n## Summary\nText")
        XCTAssertEqual(split.json, "{\"topics\":[]}")
    }

    func testSplitWithoutABlockKeepsEverything() {
        let split = MinutesOutputParser.split("# Title\nBody\n")
        XCTAssertEqual(split.markdown, "# Title\nBody")
        XCTAssertNil(split.json)
    }

    func testSplitKeepsProseAroundTheBlockAndAcceptsABareFence() {
        let output = "# T\nBody\n```\n{\"topics\":[{\"id\":\"t1\",\"title\":\"x\"}]}\n```\nClosing remark"
        let split = MinutesOutputParser.split(output)
        XCTAssertEqual(split.markdown, "# T\nBody\nClosing remark")
        XCTAssertNotNil(split.json)
    }

    func testUnterminatedBlockYieldsNoJSONAndDropsTheDanglingFence() {
        let split = MinutesOutputParser.split("# T\nBody\n```json\n{\"topics\":[")
        XCTAssertEqual(split.markdown, "# T\nBody")
        XCTAssertNil(split.json)
    }

    func testOtherCodeBlocksStayInTheMarkdown() {
        let output = "# T\n```swift\nlet a = 1\n```\n```json\n{\"tasks\":[]}\n```"
        let split = MinutesOutputParser.split(output)
        XCTAssertTrue(split.markdown.contains("let a = 1"))
        XCTAssertEqual(split.json, "{\"tasks\":[]}")
    }

    // MARK: parse

    func testParseReadsEveryField() throws {
        let insights = try XCTUnwrap(MinutesOutputParser.parse(json: json))
        XCTAssertEqual(insights.topics.map(\.id), ["t1", "t2"])
        XCTAssertEqual(insights.topics[0].start, 75)
        XCTAssertNil(insights.topics[1].start)
        XCTAssertEqual(insights.decisions[0].madeBy, "Santi")
        XCTAssertEqual(insights.decisions[0].at, 80.5)
        XCTAssertEqual(insights.tasks[0].owner, "Carolina")
        XCTAssertEqual(insights.tasks[0].due, "tomorrow")
        XCTAssertTrue(insights.tasks[1].ownerInferred)
        XCTAssertNil(insights.tasks[2].owner)
    }

    func testParseToleratesUnknownFieldsMissingFieldsAndSurroundingText() throws {
        let text = "Here you go: {\"topics\":[{\"title\":\"Only a title\",\"mood\":\"happy\"}],\"extra\":1} thanks"
        let insights = try XCTUnwrap(MinutesOutputParser.parse(json: text))
        XCTAssertEqual(insights.topics.count, 1)
        XCTAssertEqual(insights.topics[0].id, "t1")
        XCTAssertEqual(insights.topics[0].summary, "")
        XCTAssertTrue(insights.decisions.isEmpty)
        XCTAssertTrue(insights.tasks.isEmpty)
    }

    func testParseAcceptsClockStampsAndDropsDanglingReferences() throws {
        let text = """
        {"topics":[{"id":"t1","title":"A","start":"01:15"}],
         "decisions":[{"id":"d1","text":"X","topicID":"nope","at":"1:02:03"}],
         "tasks":[{"id":"a1","text":"Y","decisionID":"zzz","topicID":"t1","at":12}]}
        """
        let insights = try XCTUnwrap(MinutesOutputParser.parse(json: text))
        XCTAssertEqual(insights.topics[0].start, 75)
        XCTAssertEqual(insights.decisions[0].at, 3723)
        XCTAssertNil(insights.decisions[0].topicID)
        XCTAssertNil(insights.tasks[0].decisionID)
        XCTAssertEqual(insights.tasks[0].topicID, "t1")
    }

    func testParseRejectsGarbage() {
        XCTAssertNil(MinutesOutputParser.parse(json: "not json"))
        XCTAssertNil(MinutesOutputParser.parse(json: "[1,2]"))
        XCTAssertNil(MinutesOutputParser.parse(json: "{\"unrelated\":true}"))
    }

    // MARK: graph

    func testGraphLinksFollowTheRules() throws {
        let insights = try XCTUnwrap(MinutesOutputParser.parse(json: json))
        let graph = InsightsGraph(insights: insights)
        let edges = Set(graph.edges.map { "\($0.from)>\($0.to)\($0.dashed ? "!" : "")" })
        XCTAssertTrue(edges.contains("topic:t1>decision:d1"))
        XCTAssertTrue(edges.contains("decision:d1>task:a1"))
        XCTAssertFalse(edges.contains("topic:t1>task:a1"), "a task with a decision hangs from the decision")
        XCTAssertTrue(edges.contains("topic:t2>task:a2"), "a task without a decision hangs from its topic")
        XCTAssertTrue(edges.contains("task:a1>person:carolina"))
        XCTAssertTrue(edges.contains("task:a2>person:santi!"), "an inferred owner link is dashed")
        XCTAssertEqual(graph.nodes.filter { $0.kind == .person }.count, 2)
        XCTAssertFalse(graph.edges.contains { $0.from == "task:a3" })
    }

    func testGraphSortsColumnsByTimeWithUntimedLast() {
        let insights = MeetingInsights(topics: [
            .init(id: "t1", title: "late", summary: "", start: 300),
            .init(id: "t2", title: "none", summary: ""),
            .init(id: "t3", title: "early", summary: "", start: 10),
        ])
        let graph = InsightsGraph(insights: insights)
        XCTAssertEqual(graph.nodes.filter { $0.kind == .topic }.map(\.title), ["early", "late", "none"])
    }

    func testEveryNodeEdgeEndpointExists() throws {
        let graph = InsightsGraph(insights: try XCTUnwrap(MinutesOutputParser.parse(json: json)))
        let ids = Set(graph.nodes.map(\.id))
        for edge in graph.edges { XCTAssertTrue(ids.contains(edge.from) && ids.contains(edge.to)) }
    }

    // MARK: mermaid

    func testMermaidHasColumnsLinksAndEscapesLabels() {
        let insights = MeetingInsights(
            topics: [.init(id: "t1", title: "Say \"hi\" <b>", summary: "line\nbreak", start: 1)],
            decisions: [.init(id: "d1", text: "Do it", topicID: "t1")],
            tasks: [.init(id: "a1", text: "Task", owner: "Ana", ownerInferred: true, due: "Friday", decisionID: "d1")])
        let block = InsightsMermaid.render(insights, spanish: true)
        XCTAssertTrue(block.hasPrefix("## Mapa de decisiones\n"))
        XCTAssertTrue(block.contains("```mermaid\nflowchart LR"))
        for title in ["Temas", "Decisiones", "Tareas", "Personas"] { XCTAssertTrue(block.contains("\"\(title)\""), title) }
        XCTAssertTrue(block.contains("-.->"), "inferred owner is a dashed link")
        XCTAssertTrue(block.contains("-->"))
        XCTAssertTrue(block.contains("#quot;"))
        XCTAssertTrue(block.contains("#lt;b#gt;"), "user text is escaped; only the label wrapper is real HTML")
        XCTAssertFalse(block.contains("line\nbreak"))
        XCTAssertTrue(InsightsMermaid.render(insights, spanish: false).hasPrefix("## Decision map\n"))
        XCTAssertEqual(InsightsMermaid.render(MeetingInsights(), spanish: true), "")
    }

    func testLanguageDetection() {
        XCTAssertTrue(MinutesLanguage.looksSpanish("Hola, vamos a revisar el estado de la reunión para el lanzamiento"))
        XCTAssertFalse(MinutesLanguage.looksSpanish("Let us review the status of the release and the plan for it"))
    }

    // MARK: prompt

    func testInsightsPromptKeepsTheRulesAndAsksForOneJSONBlock() {
        let base = MinutesPrompt.build(for: transcript, session: session)
        let prompt = MinutesPrompt.build(for: transcript, session: session, includeInsights: true)
        XCTAssertNotEqual(base, prompt)
        for needle in ["Never invent", "## Participants", "```json", "\"topics\"", "\"decisions\"", "\"tasks\"", "ownerInferred", "[mm:ss]"] {
            XCTAssertTrue(prompt.contains(needle), needle)
        }
        XCTAssertTrue(prompt.contains("**Persona 1** [01:15]"))
    }

    // MARK: whole run

    func testRunWritesMinutesWithoutTheJSONAndInsightsFile() async throws {
        let dir = try scratch()
        let store = SessionStore(root: dir.appendingPathComponent("store"))
        let created = try store.create(title: "Weekly sync")
        let cli = try fakeCLI("""
        cat > '\(dir.path)/stdin.txt'
        echo '# Reunión'
        echo ''
        echo '## Resumen'
        echo 'Texto'
        echo '```json'
        cat <<'EOF'
        \(json)
        EOF
        echo '```'
        """, in: dir)
        let generator = ClaudeCLIMinutesGenerator(cliURL: cli)
        let result = try await generator.minutesWithInsights(for: transcript, session: created, store: store)
        XCTAssertEqual(result.insights?.tasks.count, 3)
        XCTAssertFalse(result.markdown.contains("```json"))
        XCTAssertTrue(result.markdown.contains("## Mapa de decisiones"))
        let folder = store.folder(for: created)
        let minutes = try String(contentsOf: folder.appendingPathComponent(SessionFiles.minutes), encoding: .utf8)
        XCTAssertEqual(minutes, result.markdown)
        XCTAssertEqual(store.insights(for: created), result.insights)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(SessionFiles.insights).path))
        let sent = try String(contentsOf: dir.appendingPathComponent("stdin.txt"), encoding: .utf8)
        XCTAssertEqual(sent, MinutesPrompt.build(for: transcript, session: created, includeInsights: true))
    }

    func testMalformedJSONKeepsTheMinutesAndYieldsNoInsights() async throws {
        let dir = try scratch()
        let store = SessionStore(root: dir.appendingPathComponent("store"))
        let created = try store.create(title: "x")
        let cli = try fakeCLI("cat > /dev/null\necho '# Minutes'\necho '```json'\necho '{ broken'\necho '```'", in: dir)
        let result = try await ClaudeCLIMinutesGenerator(cliURL: cli).minutesWithInsights(for: transcript, session: created, store: store)
        XCTAssertNil(result.insights)
        XCTAssertEqual(result.markdown, "# Minutes\n")
        XCTAssertNil(store.insights(for: created))
        XCTAssertEqual(try String(contentsOf: store.folder(for: created).appendingPathComponent(SessionFiles.minutes), encoding: .utf8), "# Minutes\n")
    }

    func testMinutesOnlyRunStillWorks() async throws {
        let dir = try scratch()
        let cli = try fakeCLI("cat > /dev/null\necho '# Minutes'", in: dir)
        let text = try await ClaudeCLIMinutesGenerator(cliURL: cli).minutes(for: transcript, session: session)
        XCTAssertEqual(text, "# Minutes\n")
    }
}
