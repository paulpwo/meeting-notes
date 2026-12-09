// MarkdownBlock.swift
//
// Splits the minutes Markdown into the few block types they use. The Minutes tab draws these
// blocks one by one, and the Word export writes them as Word paragraphs and tables.

import Foundation

/// The few Markdown blocks the minutes use: headings, paragraphs, list items and pipe tables.
/// SwiftUI's Text renders only inline Markdown, so blocks are split here and styled one by one.
public enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case listItem(marker: String, text: String)
    case table([[String]])
    /// A fenced code block, shown as monospaced text.
    case code(String)

    public static func parse(_ markdown: String) -> [MarkdownBlock] {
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
