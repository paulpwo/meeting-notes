// DecisionGraphView.swift
//
// The decisions map of a meeting: four columns left to right (topics, decisions, tasks, people),
// rounded cards joined by smooth curved links. Hovering a card lights up its whole chain (everything
// it comes from and leads to) and dims the rest; clicking a card that has a time seeks the player.
// The scroll view pans, a pinch or the -/+ control zooms. The data comes from InsightsGraph, the
// same model the Mermaid export uses.

import MeetingNotesCore
import SwiftUI

struct DecisionGraphView: View {
    let insights: MeetingInsights
    /// Speaker display names in order, for coloring people nodes like the transcript.
    let people: [String]
    /// Called with a meeting time (seconds) when the owner clicks a node that has one.
    let onSeek: (Double) -> Void

    @State private var hovered: String?
    /// nil follows the fit-to-width zoom until the owner zooms by hand.
    @State private var manualZoom: CGFloat?
    @State private var pinchStart: CGFloat?

    init(insights: MeetingInsights, people: [String], onSeek: @escaping (Double) -> Void, initialHover: String? = nil) {
        self.insights = insights
        self.people = people
        self.onSeek = onSeek
        _hovered = State(initialValue: initialHover)
    }

    /// The map without the scroll view and controls: what a snapshot renderer can draw (AppKit-backed
    /// scroll views are blank in ImageRenderer).
    var snapshotContent: some View {
        let graph = self.graph
        let layout = GraphLayout(graph: graph)
        return canvas(graph: graph, layout: layout, chain: hovered.map { GraphLayout.chain(of: $0, in: graph) } ?? [])
            .frame(width: layout.size.width, height: layout.size.height)
    }

    private var graph: InsightsGraph { InsightsGraph(insights: insights) }

    var body: some View {
        let graph = self.graph
        if graph.nodes.isEmpty {
            Text(tr("No decisions or tasks were found in this meeting."))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let layout = GraphLayout(graph: graph)
            let chain = hovered.map { GraphLayout.chain(of: $0, in: graph) } ?? []
            GeometryReader { proxy in
                // Fit the whole map, keeping room at the bottom for the legend and the zoom control.
                let fitWidth = (proxy.size.width - 8) / layout.size.width
                let fitHeight = (proxy.size.height - 60) / layout.size.height
                let fit = min(1, max(0.3, min(fitWidth, fitHeight)))
                let zoom = manualZoom ?? fit
                ScrollView([.horizontal, .vertical]) {
                    canvas(graph: graph, layout: layout, chain: chain)
                        .frame(width: layout.size.width, height: layout.size.height)
                        .scaleEffect(zoom, anchor: .topLeading)
                        .frame(width: layout.size.width * zoom, height: layout.size.height * zoom, alignment: .topLeading)
                        // Room under the map so the legend and the zoom control never cover a card.
                        .padding(.bottom, 56)
                }
                .gesture(MagnifyGesture()
                    .onChanged { value in
                        if pinchStart == nil { pinchStart = zoom }
                        manualZoom = Self.clamp((pinchStart ?? zoom) * value.magnification)
                    }
                    .onEnded { _ in pinchStart = nil })
                .overlay(alignment: .bottomLeading) { legend.padding(10) }
                .overlay(alignment: .bottomTrailing) { zoomControls(zoom: zoom, fit: fit).padding(10) }
            }
        }
    }

    private static func clamp(_ zoom: CGFloat) -> CGFloat { min(2, max(0.25, zoom)) }

    // MARK: drawing

    private func canvas(graph: InsightsGraph, layout: GraphLayout, chain: Set<String>) -> some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for edge in graph.edges {
                    guard let from = layout.frames[edge.from], let to = layout.frames[edge.to] else { continue }
                    let lit = chain.contains(edge.from) && chain.contains(edge.to)
                    let faded = hovered != nil && !lit
                    var path = Path()
                    let start = CGPoint(x: from.maxX, y: from.midY), end = CGPoint(x: to.minX, y: to.midY)
                    let pull = max(40, (end.x - start.x) * 0.5)
                    path.move(to: start)
                    path.addCurve(to: end, control1: CGPoint(x: start.x + pull, y: start.y), control2: CGPoint(x: end.x - pull, y: end.y))
                    let color = linkColor(edge: edge, graph: graph)
                    context.stroke(path, with: .color(color.opacity(lit ? 0.95 : (faded ? 0.10 : 0.45))),
                                   style: StrokeStyle(lineWidth: lit ? 2.6 : 1.6, lineCap: .round, dash: edge.dashed ? [5, 4] : []))
                }
            }
            .allowsHitTesting(false)

            ForEach(graph.nodes) { node in
                if let frame = layout.frames[node.id] {
                    // Dimmed cards stay opaque (only their content fades) so links never show through them.
                    NodeCard(node: node, tint: tint(of: node), people: people, highlighted: hovered == node.id,
                             dimmed: hovered != nil && !chain.contains(node.id))
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                        .onHover { inside in
                            if inside { hovered = node.id } else if hovered == node.id { hovered = nil }
                        }
                        .onTapGesture { if let time = node.time { onSeek(time) } }
                        .help(node.time.map { trf("Go to %@ in the recording", GraphLayout.stamp($0)) } ?? "")
                        .accessibilityElement(children: .ignore)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel(node.time.map { "\(node.title), \(GraphLayout.stamp($0))" } ?? node.title)
                        .accessibilityAction { if let time = node.time { onSeek(time) } }
                        .animation(.easeOut(duration: 0.12), value: hovered)
                }
            }

            ForEach(InsightsGraph.Kind.allCases, id: \.rawValue) { kind in
                if let x = layout.columnX[kind] {
                    Text(columnTitle(kind).uppercased())
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)
                        .position(x: x + GraphLayout.cardWidth(kind) / 2, y: GraphLayout.margin + 6)
                }
            }
        }
    }

    private func linkColor(edge: InsightsGraph.Edge, graph: InsightsGraph) -> Color {
        guard let source = graph.nodes.first(where: { $0.id == edge.from }) else { return .secondary }
        if let target = graph.nodes.first(where: { $0.id == edge.to }), target.kind == .person { return tint(of: target) }
        return tint(of: source)
    }

    private func tint(of node: InsightsGraph.Node) -> Color {
        switch node.kind {
        case .topic: return Color(red: 0.62, green: 0.38, blue: 0.95)
        case .decision: return Color(red: 0.22, green: 0.72, blue: 0.48)
        case .task: return Theme.accent
        case .person: return SpeakerPalette.color(for: node.title, in: people)
        }
    }

    private func columnTitle(_ kind: InsightsGraph.Kind) -> String {
        switch kind {
        case .topic: return tr("Topics")
        case .decision: return tr("Decisions")
        case .task: return tr("Tasks")
        case .person: return tr("People")
        }
    }

    // MARK: legend and zoom

    private var legend: some View {
        HStack(spacing: 12) {
            ForEach(InsightsGraph.Kind.allCases, id: \.rawValue) { kind in
                HStack(spacing: 5) {
                    Circle().fill(legendTint(kind)).frame(width: 8, height: 8)
                    Text(columnTitle(kind)).font(.caption)
                }
            }
            HStack(spacing: 5) {
                Path { $0.move(to: CGPoint(x: 0, y: 4)); $0.addLine(to: CGPoint(x: 18, y: 4)) }
                    .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1.6, dash: [4, 3]))
                    .frame(width: 18, height: 8)
                Text(tr("Inferred owner")).font(.caption)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Theme.surfaceRaised, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.hairline))
    }

    private func legendTint(_ kind: InsightsGraph.Kind) -> Color {
        switch kind {
        case .topic: return Color(red: 0.62, green: 0.38, blue: 0.95)
        case .decision: return Color(red: 0.22, green: 0.72, blue: 0.48)
        case .task: return Theme.accent
        case .person: return SpeakerPalette.colors[0]
        }
    }

    private func zoomControls(zoom: CGFloat, fit: CGFloat) -> some View {
        HStack(spacing: 2) {
            Button { manualZoom = Self.clamp(zoom - 0.15) } label: { Image(systemName: "minus") }
                .help(tr("Zoom out"))
            Button { manualZoom = nil } label: { Text("\(Int((zoom * 100).rounded()))%").font(.caption.monospacedDigit()).frame(minWidth: 40) }
                .help(tr("Fit to window"))
            Button { manualZoom = Self.clamp(zoom + 0.15) } label: { Image(systemName: "plus") }
                .help(tr("Zoom in"))
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Theme.surfaceRaised, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.hairline))
    }
}

// MARK: - cards

private struct NodeCard: View {
    let node: InsightsGraph.Node
    let tint: Color
    let people: [String]
    let highlighted: Bool
    var dimmed = false

    var body: some View {
        content
            .opacity(dimmed ? 0.35 : 1)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: node.kind == .person ? 28 : Theme.cornerRadius)
                    .fill(Theme.surface)
                    .overlay(RoundedRectangle(cornerRadius: node.kind == .person ? 28 : Theme.cornerRadius).fill(tint.opacity(highlighted ? 0.16 : 0.08)))
            )
            .overlay(RoundedRectangle(cornerRadius: node.kind == .person ? 28 : Theme.cornerRadius)
                .strokeBorder(tint.opacity(highlighted ? 0.9 : (dimmed ? 0.15 : 0.4)), lineWidth: highlighted ? 2 : 1))
            .shadow(color: .black.opacity(highlighted ? 0.18 : 0.06), radius: highlighted ? 6 : 2, y: 1)
            .contentShape(Rectangle())
    }

    @ViewBuilder private var content: some View {
        switch node.kind {
        case .topic:
            VStack(alignment: .leading, spacing: 3) {
                Text(node.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                if let detail = node.detail {
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                }
                timeLabel
            }
        case .decision:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(tint).font(.system(size: 17)).padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(node.title).font(.system(size: 12.5, weight: .medium)).lineLimit(3)
                    timeLabel
                }
            }
        case .task:
            VStack(alignment: .leading, spacing: 4) {
                Text(node.title).font(.system(size: 12.5)).lineLimit(3)
                HStack(spacing: 6) {
                    if let due = node.due {
                        Label(due, systemImage: "calendar")
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(tint.opacity(0.16), in: Capsule())
                            .foregroundStyle(tint)
                    }
                    timeLabel
                }
            }
        case .person:
            HStack(spacing: 9) {
                ZStack {
                    Circle().fill(tint)
                    Text(SpeakerPalette.initials(node.title)).font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                }
                .frame(width: 34, height: 34)
                Text(node.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            }
        }
    }

    @ViewBuilder private var timeLabel: some View {
        if let time = node.time {
            Label(GraphLayout.stamp(time), systemImage: "play.fill")
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
        }
    }
}

// MARK: - layout

/// Fixed-size cards stacked per column. Each column after the first is placed near the average
/// height of the cards it links from, never breaking the time order inside the column.
struct GraphLayout {
    static let margin: CGFloat = 24
    static let headerHeight: CGFloat = 30
    static let columnGap: CGFloat = 76
    static let rowGap: CGFloat = 12

    static func cardWidth(_ kind: InsightsGraph.Kind) -> CGFloat { kind == .person ? 190 : 236 }
    static func cardHeight(_ kind: InsightsGraph.Kind) -> CGFloat {
        switch kind { case .topic: return 86; case .decision: return 84; case .task: return 84; case .person: return 56 }
    }

    var frames: [String: CGRect] = [:]
    var columnX: [InsightsGraph.Kind: CGFloat] = [:]
    var size: CGSize = .zero

    init(graph: InsightsGraph) {
        var x = Self.margin
        var bottom: CGFloat = Self.margin + Self.headerHeight
        let incoming = Dictionary(grouping: graph.edges, by: \.to)
        for kind in InsightsGraph.Kind.allCases {
            let members = graph.nodes(of: kind)
            guard !members.isEmpty else { continue }
            columnX[kind] = x
            let width = Self.cardWidth(kind), height = Self.cardHeight(kind)
            var cursor = Self.margin + Self.headerHeight
            for node in members {
                let parents = (incoming[node.id] ?? []).compactMap { frames[$0.from]?.midY }
                var top = cursor
                if !parents.isEmpty { top = max(cursor, parents.reduce(0, +) / CGFloat(parents.count) - height / 2) }
                frames[node.id] = CGRect(x: x, y: top, width: width, height: height)
                cursor = top + height + Self.rowGap
            }
            bottom = max(bottom, cursor - Self.rowGap)
            x += width + Self.columnGap
        }
        size = CGSize(width: x - Self.columnGap + Self.margin, height: bottom + Self.margin + 36)
    }

    /// The node plus everything upstream and downstream of it.
    static func chain(of id: String, in graph: InsightsGraph) -> Set<String> {
        func walk(_ start: String, forward: Bool) -> Set<String> {
            var seen: Set<String> = [start]
            var queue = [start]
            while let current = queue.popLast() {
                for edge in graph.edges {
                    let (from, to) = forward ? (edge.from, edge.to) : (edge.to, edge.from)
                    if from == current, seen.insert(to).inserted { queue.append(to) }
                }
            }
            return seen
        }
        return walk(id, forward: true).union(walk(id, forward: false))
    }

    static func stamp(_ seconds: Double) -> String {
        // Non-finite or absurd input must not trap Int(): clamp to 0...24 h.
        let total = seconds.isFinite ? Int(min(max(seconds, 0), 86_400)) : 0
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
                             : String(format: "%02d:%02d", total / 60, total % 60)
    }
}
