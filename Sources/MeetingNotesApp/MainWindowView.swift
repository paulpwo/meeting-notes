// MainWindowView.swift
//
// The main window: a sidebar with the sessions (newest first) and a detail pane with the session's
// title, status, actions, and the transcript and minutes tabs. There is deliberately no delete
// action anywhere: recordings are the owner's information (S6).

import MeetingNotesCore
import SwiftUI

/// Colors for speaker labels; the color of a speaker is its index among the transcript's speakers.
private let speakerPalette: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .brown, .indigo]

struct MainWindowView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            List(model.sessions, selection: $model.selectedSessionID) { session in
                SessionRow(session: session, stage: model.stages[session.id])
                    .tag(session.id)
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
            .overlay {
                if model.sessions.isEmpty {
                    Text(verbatim: tr("No meetings yet. Use the menu bar item to record one."))
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                }
            }
        } detail: {
            if let session = model.session(id: model.selectedSessionID) {
                SessionDetailView(model: model, session: session)
                    .id(session.id)
            } else {
                Text(verbatim: tr("Select a meeting")).foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 820, minHeight: 520)
        .alert(tr("Something went wrong"), isPresented: Binding(
            get: { model.errorMessage != nil && !model.isRecording },
            set: { if !$0 { model.errorMessage = nil } })) {
            Button(tr("OK")) { model.errorMessage = nil }
        } message: {
            Text(verbatim: model.errorMessage ?? "")
        }
    }
}

struct StatusBadge: View {
    let status: SessionStatus

    var body: some View {
        Text(verbatim: status.displayName)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.2), in: Capsule())
            .foregroundStyle(color)
    }

    private var color: Color {
        switch status {
        case .recording: return .red
        case .recorded: return .gray
        case .processing: return .orange
        case .processed: return .green
        case .failed: return .red
        }
    }
}

struct SessionRow: View {
    let session: MeetingSession
    let stage: ProcessingStage?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: session.title.isEmpty ? session.id : session.title).font(.headline).lineLimit(1)
            HStack(spacing: 6) {
                Text(session.startedAt, format: .dateTime.day().month().year().hour().minute())
                Text(verbatim: clockString(session.duration))
            }
            .font(.caption).foregroundStyle(.secondary)
            StatusBadge(status: stage != nil ? .processing : session.status)
        }
        .padding(.vertical, 2)
    }
}

private enum DetailTab: Hashable { case transcript, minutes }

struct SessionDetailView: View {
    @ObservedObject var model: AppModel
    let session: MeetingSession

    @State private var title = ""
    @State private var tab: DetailTab = .transcript
    @State private var transcript: Transcript?
    @State private var minutes: String?
    @State private var confirmMinutes = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            actions
            Picker("", selection: $tab) {
                Text(verbatim: tr("Transcript")).tag(DetailTab.transcript)
                Text(verbatim: tr("Minutes")).tag(DetailTab.minutes)
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 280)
            switch tab {
            case .transcript: TranscriptView(model: model, session: session, transcript: transcript)
            case .minutes: MinutesView(text: minutes)
            }
        }
        .padding(16)
        .onAppear { title = session.title }
        .task(id: reloadKey) {
            transcript = model.store.transcript(for: session)
            let url = model.store.folder(for: session).appendingPathComponent(SessionFiles.minutes)
            minutes = try? String(contentsOf: url, encoding: .utf8)
        }
        .confirmationDialog(tr("Generate minutes?"), isPresented: $confirmMinutes) {
            Button(tr("Send transcript and generate")) { model.generateMinutes(for: session) }
            Button(tr("Cancel"), role: .cancel) {}
        } message: {
            Text(verbatim: tr("This sends the transcript of this meeting to Anthropic through the local claude command. Nothing is sent unless you confirm."))
        }
    }

    private var reloadKey: String {
        "\(session.id)-\(session.status.rawValue)-\(session.speakerNames)-\(model.contentRevision)"
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(tr("Title"), text: $title)
                .textFieldStyle(.plain).font(.title2.weight(.semibold))
                .focused($titleFocused)
                .onSubmit { model.saveTitle(title, for: session) }
                .onChange(of: titleFocused) { _, focused in
                    if !focused { model.saveTitle(title, for: session) }
                }
            HStack(spacing: 10) {
                StatusBadge(status: model.stages[session.id] != nil ? .processing : session.status)
                Text(session.startedAt, format: .dateTime.weekday().day().month().year().hour().minute())
                Text(verbatim: clockString(session.duration))
                if let mic = session.micDeviceName { Text(verbatim: mic) }
            }
            .font(.caption).foregroundStyle(.secondary)
            if let stage = model.stages[session.id] {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: stage.fraction)
                    Text(verbatim: stage.displayName).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: 360)
            }
            if let error = model.processingErrors[session.id] ?? (session.status == .failed ? session.errorMessage : nil) {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
            }
        }
    }

    private var actions: some View {
        let processed = session.status == .processed
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button(processed ? tr("Process again") : tr("Process")) { model.process(session) }
                    .disabled(!model.canProcess(session))
                Button(tr("Generate minutes")) { confirmMinutes = true }
                    .disabled(model.claudeCLI == nil || transcript == nil || model.generatingMinutes.contains(session.id))
                Button(tr("Reveal in Finder")) { model.reveal(session) }
                Button(tr("Open transcript.md")) { model.openTranscriptFile(session) }
                    .disabled(!model.transcriptFileExists(session))
                if model.generatingMinutes.contains(session.id) { ProgressView().controlSize(.small) }
            }
            if model.claudeCLI == nil {
                Text(verbatim: tr("Minutes need the claude command line tool, which was not found on this Mac. Install Claude Code to enable them."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct TranscriptView: View {
    @ObservedObject var model: AppModel
    let session: MeetingSession
    let transcript: Transcript?

    @State private var renaming: String?
    @State private var newName = ""

    var body: some View {
        Group {
            if let transcript, !transcript.turns.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(transcript.turns.enumerated()), id: \.offset) { _, turn in
                            turnRow(turn, speakers: transcript.speakers)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } else {
                Text(verbatim: tr("There is no transcript yet. Use Process to create one."))
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .alert(tr("Rename speaker"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(tr("Name"), text: $newName)
            Button(tr("Save")) {
                if let label = renaming { model.renameSpeaker(label, to: newName, in: session) }
                renaming = nil
            }
            Button(tr("Cancel"), role: .cancel) { renaming = nil }
        } message: {
            Text(verbatim: tr("Leave it empty to restore the original label."))
        }
    }

    private func turnRow(_ turn: TranscriptTurn, speakers: [String]) -> some View {
        let index = speakers.firstIndex(of: turn.speaker) ?? 0
        let color = speakerPalette[index % speakerPalette.count]
        let display = session.speakerNames[turn.speaker] ?? turn.speaker
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: clockString(turn.start))
                .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Button {
                    newName = session.speakerNames[turn.speaker] ?? ""
                    renaming = turn.speaker
                } label: {
                    Text(verbatim: display).font(.subheadline.weight(.semibold)).foregroundStyle(color)
                }
                .buttonStyle(.plain)
                .help(tr("Click to rename this speaker"))
                Text(verbatim: turn.text).textSelection(.enabled)
            }
        }
    }
}

struct MinutesView: View {
    let text: String?

    var body: some View {
        if let text, !text.isEmpty {
            ScrollView {
                Text(rendered(text)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Text(verbatim: tr("No minutes yet. Use Generate minutes when you want them."))
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    /// Inline-only Markdown keeps line breaks and shows list and heading markers as written.
    private func rendered(_ markdown: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
    }
}
