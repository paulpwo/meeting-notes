// MinutesEmailTests.swift
//
// The text of the share-by-email drafts: subject, minutes body without the Mermaid block, map outline.

import XCTest
@testable import MeetingNotesCore

final class MinutesEmailTests: XCTestCase {
    func testSubjectNamesKindTitleAndDate() {
        let date = Date(timeIntervalSince1970: 1_796_000_000)
        let day = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: date) }()
        XCTAssertEqual(MinutesEmail.subject(kind: .minutes, title: "Sync", date: date, spanish: true), "Minuta: Sync (\(day))")
        XCTAssertEqual(MinutesEmail.subject(kind: .map, title: "Sync", date: date, spanish: false), "Decisions map: Sync (\(day))")
    }

    func testMinutesBodyDropsTheMermaidMapButKeepsTheRest() {
        let insights = MeetingInsights(topics: [.init(id: "t1", title: "Plan", summary: "s")],
                                       decisions: [.init(id: "d1", text: "Ship it", topicID: "t1")])
        let markdown = InsightsMermaid.appending(to: "# Sync\n\n## Summary\nWe talked.\n", insights: insights, spanish: true)
        XCTAssertTrue(markdown.contains("```mermaid"))
        let body = MinutesEmail.minutesBody(markdown)
        XCTAssertEqual(body, "# Sync\n\n## Summary\nWe talked.\n")
    }

    func testMinutesBodyWithoutMapIsUnchanged() {
        XCTAssertEqual(MinutesEmail.minutesBody("# A\n\n- x\n"), "# A\n\n- x\n")
    }

    func testMapOutlineListsTopicsDecisionsAndTasks() {
        let insights = MeetingInsights(
            topics: [.init(id: "t1", title: "Presupuesto", summary: "Cifras de Q1")],
            decisions: [.init(id: "d1", text: "Aprobar el plan", madeBy: "Ana")],
            tasks: [.init(id: "a1", text: "Enviar informe", owner: "Santi", due: "viernes"),
                    .init(id: "a2", text: "Revisar", owner: "Luz", ownerInferred: true),
                    .init(id: "a3", text: "Llamar")])
        XCTAssertEqual(MinutesEmail.mapOutline(insights, spanish: true), """
        TEMAS
        • Presupuesto: Cifras de Q1

        DECISIONES
        • Aprobar el plan (Ana)

        TAREAS
        • Enviar informe (Santi, para: viernes)
        • Revisar (probable: Luz)
        • Llamar (sin responsable)

        """)
    }
}
