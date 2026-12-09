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
