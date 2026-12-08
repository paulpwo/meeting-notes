// MinutesEmail.swift
//
// The text of an email that shares the minutes or the decisions map. Pure, so it can be tested;
// the app adds the attachments (minutes.md, a picture of the map) and opens Mail.

import Foundation

public enum MinutesEmail {
    /// Subject line: "Minuta: <title> (2026-12-07)" or "Mapa de decisiones: ...".
    public static func subject(kind: Kind, title: String, date: Date, spanish: Bool) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let prefix: String
        switch kind {
        case .minutes: prefix = spanish ? "Minuta" : "Minutes"
        case .map: prefix = spanish ? "Mapa de decisiones" : "Decisions map"
        case .both: prefix = spanish ? "Minuta y mapa de decisiones" : "Minutes and decisions map"
        }
        return "\(prefix): \(title) (\(formatter.string(from: date)))"
    }

    public enum Kind: Sendable { case minutes, map, both }

    /// The minutes as plain text for the body: the Markdown without the Mermaid diagram block, which
    /// mail clients show as code (the map travels as a picture instead).
    public static func minutesBody(_ markdown: String) -> String {
        var lines: [Substring] = []
        var skipping = false
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !skipping && trimmed.hasPrefix("```mermaid") { skipping = true; continue }
            if skipping { if trimmed.hasPrefix("```") { skipping = false }; continue }
            lines.append(line)
        }
        // A heading left alone above the removed diagram ("## Decisions map") goes too.
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty || last.hasPrefix("#") && isMapHeading(last) {
            lines.removeLast()
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func isMapHeading(_ line: Substring) -> Bool {
        let lower = line.lowercased()
        return lower.contains("mapa") || lower.contains("map")
    }

    /// The decisions map as a text outline: topics, decisions and tasks with owner and due date.
    public static func mapOutline(_ insights: MeetingInsights, spanish: Bool) -> String {
        var out: [String] = []
        if !insights.topics.isEmpty {
            out.append(spanish ? "TEMAS" : "TOPICS")
            for topic in insights.topics {
                out.append("• \(topic.title)" + (topic.summary.isEmpty ? "" : ": \(topic.summary)"))
            }
            out.append("")
        }
        out.append(spanish ? "DECISIONES" : "DECISIONS")
        if insights.decisions.isEmpty { out.append(spanish ? "• No se tomaron decisiones." : "• No decisions were made.") }
        for decision in insights.decisions {
            out.append("• \(decision.text)" + (decision.madeBy.map { " (\($0))" } ?? ""))
        }
        out.append("")
        out.append(spanish ? "TAREAS" : "TASKS")
        if insights.tasks.isEmpty { out.append(spanish ? "• No hay tareas." : "• No tasks.") }
        for task in insights.tasks {
            var details: [String] = []
            if let owner = task.owner {
                details.append(task.ownerInferred ? (spanish ? "probable: \(owner)" : "probably \(owner)") : owner)
            } else {
                details.append(spanish ? "sin responsable" : "no owner")
            }
            if let due = task.due { details.append(spanish ? "para: \(due)" : "due: \(due)") }
            out.append("• \(task.text) (\(details.joined(separator: ", ")))")
        }
        return out.joined(separator: "\n") + "\n"
    }
}
