// MinutesView.swift
//
// The "Minuta" tab: the minutes.md of the meeting drawn as a readable document card (headings,
// lists and tables), or a friendly empty state that explains what creating the minutes does.
// SwiftUI's Text only renders inline Markdown, so the few block types the minutes use are split
// here and styled one by one.

import MeetingNotesCore
import SwiftUI

struct MinutesView: View {
    @Environment(\.readingStyle) private var style
    let text: String?
    let isCreating: Bool
    /// The "Crear minuta con IA" action, shown in the empty state.
    let createAction: AnyView

    var body: some View {
        if let text, !text.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(MarkdownBlock.parse(text).enumerated()), id: \.offset) { _, block in
                        blockView(block)
                    }
                }
                .font(style.font())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card(padding: 22)
                .padding(.vertical, 4).padding(.horizontal, 2)
            }
        } else if isCreating {
            VStack(spacing: 12) {
                ProgressView()
                Text(verbatim: tr("Creating the minutes..."))
                    .font(Typo.rounded(16))
                Text(verbatim: tr("This can take a minute. You can keep using the app."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            EmptyStateView(symbol: "sparkles", title: tr("No minutes yet"),
                           message: tr("The minutes gather the summary, the decisions and the tasks of the meeting.")) {
                createAction
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(inline(text))
                .font(style.font(level == 1 ? 1.45 : (level == 2 ? 1.2 : 1.05), level == 1 ? .bold : .semibold))
                .padding(.top, level == 1 ? 0 : 6)
        case .paragraph(let text):
            Text(inline(text)).fixedSize(horizontal: false, vertical: true)
        case .listItem(let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: marker).foregroundStyle(.secondary).monospacedDigit()
                Text(inline(text)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, 4)
        case .code(let text):
            Text(verbatim: text)
                .font(.system(.callout, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        case .table(let rows):
            Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, cells in
                    GridRow {
                        ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                            Text(inline(cell))
                                .fontWeight(index == 0 ? .semibold : .regular)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if index == 0 { Divider() }
                }
            }
            .padding(10)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    /// Bold, italics, code and links inside one block.
    private func inline(_ markdown: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
    }
}

/// The few Markdown blocks the minutes use: headings, paragraphs, list items and pipe tables.
/// SwiftUI's Text renders only inline Markdown, so blocks are split here and styled one by one.
enum MarkdownBlock {
    case heading(level: Int, text: String)
    case paragraph(String)
    case listItem(marker: String, text: String)
    case table([[String]])
    /// A fenced code block, shown as monospaced text.
    case code(String)

    static func parse(_ markdown: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var tableRows: [[String]] = []
        func flushTable() {
            if !tableRows.isEmpty { blocks.append(.table(tableRows)); tableRows = [] }
        }
        let lines = markdown.components(separatedBy: .newlines)
        var index = 0
        while index < lines.count {
            let raw = lines[index]
            index += 1
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                flushTable()
                let info = line.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
                var body: [String] = []
                while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces) != "```" {
                    body.append(lines[index])
                    index += 1
                }
                index += 1   // the closing fence (or the end of an unclosed block)
                if info == "mermaid" {
                    // The map is drawn by the Decisions map tab. Its heading goes too when the
                    // mermaid block is all that heading's section holds.
                    let next = lines[min(index, lines.count)...].first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                    if case .heading? = blocks.last, next == nil || next!.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
                        blocks.removeLast()
                    }
                } else {
                    blocks.append(.code(body.joined(separator: "\n")))
                }
                continue
            }
            if line.hasPrefix("|") {
                let cells = line.trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                    .components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                // The |---|---| separator row carries no content.
                if !cells.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-:".contains($0) } }) { tableRows.append(cells) }
                continue
            }
            flushTable()
            if line.isEmpty { continue }
            if let hashes = line.firstIndex(where: { $0 != "#" }), line.hasPrefix("#"), line[hashes] == " " {
                let level = line.distance(from: line.startIndex, to: hashes)
                blocks.append(.heading(level: level, text: String(line[hashes...]).trimmingCharacters(in: .whitespaces)))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                blocks.append(.listItem(marker: "•", text: String(line.dropFirst(2))))
            } else if let dot = line.firstIndex(of: "."), line[..<dot].allSatisfy(\.isNumber), !line[..<dot].isEmpty,
                      line[line.index(after: dot)...].hasPrefix(" ") {
                blocks.append(.listItem(marker: String(line[...dot]), text: String(line[line.index(dot, offsetBy: 2)...])))
            } else {
                blocks.append(.paragraph(line))
            }
        }
        flushTable()
        return blocks
    }
}
