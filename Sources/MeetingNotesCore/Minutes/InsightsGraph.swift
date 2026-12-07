// InsightsGraph.swift
//
// The decisions map as plain data: nodes in four columns (topics, decisions, tasks, people) and the
// links between them. The SwiftUI map and the Mermaid export both draw this one model, so they can
// never disagree about what is connected to what.

import Foundation

public struct InsightsGraph: Equatable, Sendable {
    /// Columns, left to right.
    public enum Kind: Int, CaseIterable, Sendable { case topic, decision, task, person }

    public struct Node: Identifiable, Equatable, Sendable {
        /// "topic:t1", "decision:d1", "task:a1", "person:<lowercased name>".
        public var id: String
        public var kind: Kind
        /// Topic title, decision or task text, person display name.
        public var title: String
        /// A topic's one-line summary.
        public var detail: String?
        /// Seconds on the meeting timeline, when known; the map seeks the player to it.
        public var time: Double?
        /// A task's deadline as said.
        public var due: String?
    }

    public struct Edge: Hashable, Sendable {
        public var from: String
        public var to: String
        /// True for a task-to-person link whose owner was inferred.
        public var dashed: Bool
    }

    public var nodes: [Node] = []
    public var edges: [Edge] = []

    public func nodes(of kind: Kind) -> [Node] { nodes.filter { $0.kind == kind } }

    /// Links: topic to decision (decision.topicID); decision to task (task.decisionID); topic to task
    /// when the task has no decision; task to person (owner). Each column is sorted by time, items
    /// without a time last, keeping the model's order among equals.
    public init(insights: MeetingInsights) {
        func byTime<T>(_ items: [T], _ time: (T) -> Double?) -> [T] {
            items.enumerated().sorted { a, b in
                let (ta, tb) = (time(a.element) ?? .infinity, time(b.element) ?? .infinity)
                return ta == tb ? a.offset < b.offset : ta < tb
            }.map(\.element)
        }
        let topics = byTime(insights.topics, \.start)
        let decisions = byTime(insights.decisions, \.at)
        let tasks = byTime(insights.tasks, \.at)

        for t in topics { nodes.append(Node(id: "topic:\(t.id)", kind: .topic, title: t.title, detail: t.summary.isEmpty ? nil : t.summary, time: t.start, due: nil)) }
        for d in decisions { nodes.append(Node(id: "decision:\(d.id)", kind: .decision, title: d.text, detail: nil, time: d.at, due: nil)) }
        for a in tasks { nodes.append(Node(id: "task:\(a.id)", kind: .task, title: a.text, detail: nil, time: a.at, due: a.due)) }

        let topicIDs = Set(topics.map(\.id)), decisionIDs = Set(decisions.map(\.id))
        for d in decisions {
            if let topic = d.topicID, topicIDs.contains(topic) { edges.append(Edge(from: "topic:\(topic)", to: "decision:\(d.id)", dashed: false)) }
        }
        var personIDs = Set<String>()
        for a in tasks {
            if let decision = a.decisionID, decisionIDs.contains(decision) {
                edges.append(Edge(from: "decision:\(decision)", to: "task:\(a.id)", dashed: false))
            } else if let topic = a.topicID, topicIDs.contains(topic) {
                edges.append(Edge(from: "topic:\(topic)", to: "task:\(a.id)", dashed: false))
            }
            guard let owner = a.owner?.trimmingCharacters(in: .whitespacesAndNewlines), !owner.isEmpty else { continue }
            let personID = "person:" + owner.lowercased()
            if personIDs.insert(personID).inserted {
                nodes.append(Node(id: personID, kind: .person, title: owner, detail: nil, time: nil, due: nil))
            }
            edges.append(Edge(from: "task:\(a.id)", to: personID, dashed: a.ownerInferred))
        }
    }
}
