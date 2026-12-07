// InsightsMermaid.swift
//
// The decisions map as a Mermaid "flowchart LR" block for Obsidian, appended to minutes.md. Same
// columns and links as the in-app map (both come from InsightsGraph).

import Foundation

/// Cheap language guess so the exported heading matches the minutes. Only Spanish or not.
public enum MinutesLanguage {
    private static let spanish: Set<String> = ["el", "la", "los", "las", "de", "que", "y", "en", "para", "con", "una", "por", "se", "es", "un", "del", "al", "lo", "como", "pero", "más", "esto"]
    private static let english: Set<String> = ["the", "and", "of", "to", "is", "in", "that", "for", "with", "we", "it", "on", "are", "this", "have", "will", "be", "so"]

    public static func looksSpanish(_ text: String) -> Bool {
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        let es = words.filter(spanish.contains).count, en = words.filter(english.contains).count
        return es > en
    }

    public static func looksSpanish(_ transcript: Transcript) -> Bool {
        looksSpanish(transcript.turns.map(\.text).joined(separator: " "))
    }
}

public enum InsightsMermaid {
    /// "## Mapa de decisiones" (or "## Decision map") plus the fenced block; empty when there is nothing to draw.
    public static func render(_ insights: MeetingInsights, spanish: Bool) -> String {
        let graph = InsightsGraph(insights: insights)
        guard !graph.nodes.isEmpty else { return "" }
        let titles = spanish ? ["Temas", "Decisiones", "Tareas", "Personas"] : ["Topics", "Decisions", "Tasks", "People"]
        let classes = ["topic", "decision", "task", "person"]
        var aliases: [String: String] = [:]
        for (i, node) in graph.nodes.enumerated() { aliases[node.id] = "n\(i)" }

        var out = ["## " + (spanish ? "Mapa de decisiones" : "Decision map"), "", "```mermaid", "flowchart LR"]
        for kind in InsightsGraph.Kind.allCases {
            let members = graph.nodes(of: kind)
            guard !members.isEmpty else { continue }
            out.append("  subgraph col\(kind.rawValue)[\"\(titles[kind.rawValue])\"]")
            for node in members {
                out.append("    \(aliases[node.id]!)[\"\(label(node, spanish: spanish))\"]:::\(classes[kind.rawValue])")
            }
            out.append("  end")
        }
        for edge in graph.edges {
            out.append("  \(aliases[edge.from]!) \(edge.dashed ? "-.->" : "-->") \(aliases[edge.to]!)")
        }
        out += ["  classDef topic fill:#ece4fb,stroke:#9d61f2",
                "  classDef decision fill:#dcf3e6,stroke:#38b87a",
                "  classDef task fill:#fde4e0,stroke:#ed706b",
                "  classDef person fill:#e3eefc,stroke:#3388f5",
                "```"]
        return out.joined(separator: "\n") + "\n"
    }

    /// Minutes with the map appended after one blank line; unchanged when there is no map.
    public static func appending(to markdown: String, insights: MeetingInsights, spanish: Bool) -> String {
        let map = render(insights, spanish: spanish)
        guard !map.isEmpty else { return markdown }
        return markdown.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + map
    }

    private static func label(_ node: InsightsGraph.Node, spanish: Bool) -> String {
        var text = clean(node.title, limit: node.kind == .topic ? 60 : 90)
        if node.kind == .topic, let detail = node.detail { text = "<b>" + text + "</b><br/>" + clean(detail, limit: 90) }
        if node.kind == .task, let due = node.due { text += "<br/>" + (spanish ? "para " : "due ") + clean(due, limit: 30) }
        return text
    }

    /// One line, no HTML or quotes that would break the Mermaid label, shortened with an ellipsis.
    private static func clean(_ text: String, limit: Int) -> String {
        var s = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        if s.count > limit { s = String(s.prefix(limit - 1)) + "…" }
        return s.replacingOccurrences(of: "&", with: "#amp;").replacingOccurrences(of: "\"", with: "#quot;")
            .replacingOccurrences(of: "<", with: "#lt;").replacingOccurrences(of: ">", with: "#gt;")
    }
}
