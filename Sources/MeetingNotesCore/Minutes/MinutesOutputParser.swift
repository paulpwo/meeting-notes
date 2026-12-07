// MinutesOutputParser.swift
//
// Pure functions that turn the model's single answer (Markdown minutes followed by one fenced JSON
// block) into the two outputs: the Markdown, and the decisions-map data. The parser is tolerant on
// purpose: a model that adds prose, drops an optional field or invents an extra one must never
// cost the owner the minutes.

import Foundation

public enum MinutesOutputParser {
    public struct Split: Equatable, Sendable {
        /// The answer without the JSON block, trimmed.
        public var markdown: String
        /// Body of the JSON block, nil when there is none or it was never closed.
        public var json: String?
    }

    /// Separates the last JSON block (a ```json fence, or a bare fence whose body looks like the
    /// insights object) from the Markdown. Other code blocks stay in the Markdown.
    public static func split(_ output: String) -> Split {
        let lines = output.components(separatedBy: "\n")
        var fences: [(open: Int, close: Int?, info: String)] = []
        var index = 0
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                let info = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
                var close: Int?
                var next = index + 1
                while next < lines.count {
                    if lines[next].trimmingCharacters(in: .whitespaces) == "```" { close = next; break }
                    next += 1
                }
                fences.append((index, close, info))
                index = (close ?? lines.count) + 1
            } else {
                index += 1
            }
        }
        func isInsights(_ fence: (open: Int, close: Int?, info: String)) -> Bool {
            if fence.info == "json" { return true }
            guard fence.info.isEmpty, let close = fence.close else { return false }
            let body = lines[(fence.open + 1)..<close].joined(separator: "\n")
            return body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") && body.contains("\"topics\"")
        }
        guard let fence = fences.last(where: isInsights) else {
            return Split(markdown: output.trimmingCharacters(in: .whitespacesAndNewlines), json: nil)
        }
        var kept = Array(lines[..<fence.open])
        var json: String?
        if let close = fence.close {
            json = lines[(fence.open + 1)..<close].joined(separator: "\n")
            kept += lines[(close + 1)...]
        }
        return Split(markdown: kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), json: json)
    }

    /// Builds the insights from the JSON text. Unknown fields are ignored, optional fields may be
    /// missing, times may be numbers or "mm:ss" strings, and references to ids that do not exist are
    /// dropped. Nil when the text holds no JSON object with topics, decisions or tasks.
    public static func parse(json text: String) -> MeetingInsights? {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close,
              let data = String(text[open...close]).data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              ["topics", "decisions", "tasks"].contains(where: { root[$0] != nil }) else { return nil }

        func items(_ key: String) -> [[String: Any]] { (root[key] as? [Any] ?? []).compactMap { $0 as? [String: Any] } }
        func string(_ item: [String: Any], _ key: String) -> String? {
            let value: String?
            if let s = item[key] as? String { value = s } else if let n = item[key] as? NSNumber { value = n.stringValue } else { value = nil }
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty ?? true) ? nil : trimmed
        }
        func seconds(_ item: [String: Any], _ key: String) -> Double? {
            // A time must be finite, not negative and at most 24 h; anything else is dropped, never trusted.
            func valid(_ value: Double) -> Double? { value.isFinite && value >= 0 && value <= 86_400 ? value : nil }
            // `as? NSNumber` also matches JSON booleans, and `is Bool` also matches the numbers 0 and 1 on
            // Darwin, so a real boolean is told apart by its CoreFoundation type.
            if let n = item[key] as? NSNumber {
                return CFGetTypeID(n) == CFBooleanGetTypeID() ? nil : valid(n.doubleValue)
            }
            guard let s = item[key] as? String else { return nil }
            let parts = s.split(separator: ":").map { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard !parts.isEmpty, !parts.contains(where: { $0 == nil }), parts.count <= 3 else { return nil }
            return valid(parts.reduce(0) { $0 * 60 + ($1 ?? 0) })
        }
        func uniqueID(_ wanted: String?, prefix: String, position: Int, taken: inout Set<String>) -> String {
            var id = wanted ?? "\(prefix)\(position + 1)"
            if taken.contains(id) { id = "\(prefix)\(position + 1)" }
            var n = position + 1
            while taken.contains(id) { n += 1; id = "\(prefix)\(n)" }
            taken.insert(id)
            return id
        }

        var topicIDs = Set<String>(), decisionIDs = Set<String>(), taskIDs = Set<String>()
        var topics: [MeetingInsights.Topic] = []
        for (position, item) in items("topics").enumerated() {
            guard let title = string(item, "title") ?? string(item, "summary") else { continue }
            topics.append(.init(id: uniqueID(string(item, "id"), prefix: "t", position: position, taken: &topicIDs),
                                title: title, summary: string(item, "summary") ?? "", start: seconds(item, "start")))
        }
        var decisions: [MeetingInsights.Decision] = []
        for (position, item) in items("decisions").enumerated() {
            guard let text = string(item, "text") else { continue }
            let topic = string(item, "topicID")
            decisions.append(.init(id: uniqueID(string(item, "id"), prefix: "d", position: position, taken: &decisionIDs),
                                   text: text, topicID: topic.flatMap { topicIDs.contains($0) ? $0 : nil },
                                   madeBy: string(item, "madeBy"), at: seconds(item, "at")))
        }
        var tasks: [MeetingInsights.ActionItem] = []
        for (position, item) in items("tasks").enumerated() {
            guard let text = string(item, "text") else { continue }
            let topic = string(item, "topicID"), decision = string(item, "decisionID")
            let inferred = (item["ownerInferred"] as? Bool) ?? ((item["ownerInferred"] as? String)?.lowercased() == "true")
            tasks.append(.init(id: uniqueID(string(item, "id"), prefix: "a", position: position, taken: &taskIDs),
                               text: text, owner: string(item, "owner"), ownerInferred: inferred, due: string(item, "due"),
                               decisionID: decision.flatMap { decisionIDs.contains($0) ? $0 : nil },
                               topicID: topic.flatMap { topicIDs.contains($0) ? $0 : nil }, at: seconds(item, "at")))
        }
        return MeetingInsights(topics: topics, decisions: decisions, tasks: tasks)
    }
}
