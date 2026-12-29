// SessionDetailView.swift
//
// One meeting: a header card (editable title, date, duration, participants as avatar chips and the
// talk-time bar), the actions (process, create minutes with AI), three tabs (transcript, minutes,
// decisions map) and the player pinned at the bottom. The player, the transcript and the map are
// wired together: clicking text or a map node seeks the audio. There is deliberately no delete
// action anywhere: recordings are the owner's information (S6).

import AppKit
import MeetingNotesCore
import SwiftUI
import UniformTypeIdentifiers

private enum DetailTab: Hashable { case transcript, minutes, map }

struct SessionDetailView: View {
    @ObservedObject var model: AppModel
    let session: MeetingSession

    @StateObject private var player = PlayerModel()
    @Environment(\.readingStyle) private var style
    @State private var title = ""
    @State private var tab: DetailTab = .transcript
    @State private var transcript: Transcript?
    @State private var minutes: String?
    @State private var insights: MeetingInsights?
    @State private var confirmMinutes = false
    @ObservedObject private var engines = MinutesEngineModel.shared
    @State private var followAudio = true
    @State private var renaming: String?
    @State private var newName = ""
    @State private var editingNames = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        // The split view can propose an open-ended height to its detail column; without a fixed
        // frame the scroll views take their full content height and push the whole window
        // (sidebar included) past its edges. The reader pins the detail to the space it really has.
        GeometryReader { proxy in
            layout.frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    private var layout: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                header
                actions
                TabStrip(selection: $tab, items: [
                    (.transcript, tr("Transcript"), "text.bubble"),
                    (.minutes, tr("Minutes"), "doc.text"),
                    (.map, tr("Decisions map"), "point.3.connected.trianglepath.dotted"),
                ])
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 6)
            PlayerBar(player: player, transcript: transcript) { Task { await loadAudio() } }
        }
        // A comfortable reading column on wide screens, centered in the window.
        .frame(maxWidth: 1120)
        .frame(maxWidth: .infinity)
        .onAppear { title = session.displayTitle }
        .onDisappear { player.stop() }
        .task(id: reloadKey) {
            transcript = model.store.transcript(for: session)
            let url = model.store.folder(for: session).appendingPathComponent(SessionFiles.minutes)
            minutes = try? String(contentsOf: url, encoding: .utf8)
            insights = model.store.insights(for: session)
            player.setTranscript(transcript)
        }
        .task(id: session.status) { await loadAudio() }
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
        .sheet(isPresented: $editingNames) {
            if let transcript {
                SpeakerNamesSheet(speakers: transcript.speakers, names: session.speakerNames) { names in
                    model.renameSpeakers(names, in: session)
                }
            }
        }
        .confirmationDialog(tr("Create the minutes with AI?"), isPresented: $confirmMinutes) {
            Button(tr("Create minutes")) { model.generateMinutes(for: session) }
            Button(tr("Cancel"), role: .cancel) {}
        } message: {
            Text(verbatim: trf("The text of this meeting's transcript will be sent to %@ to write the summary, the decisions, the tasks and the decisions map. The audio is never sent. Nothing is sent if you cancel.", engines.summary))
        }
    }

    private func loadAudio() async {
        await player.load(session: session, store: model.store)
    }

    private var reloadKey: String {
        "\(session.id)-\(session.status.rawValue)-\(session.speakerNames)-\(model.contentRevision)"
    }

    private func displayName(_ label: String) -> String { session.speakerNames[label] ?? label }

    private func share(_ kind: MinutesEmail.Kind) {
        if let problem = EmailShare.compose(kind: kind, session: session, minutes: minutes, insights: insights,
                                            people: (transcript?.speakers ?? []).map(displayName), store: model.store) {
            model.errorMessage = problem
        }
    }

    /// Saves the minutes as a Word document where the owner chooses.
    private func exportWord() {
        guard let minutes else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "docx") ?? .data]
        panel.nameFieldStringValue = MinutesDocx.fileName(title: session.displayTitle)
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try MinutesDocx.document(markdown: minutes).write(to: url, options: .atomic)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            model.errorMessage = trf("Could not save the Word document: %@", error.localizedDescription)
        }
    }

    private func askRename(_ label: String) {
        newName = session.speakerNames[label] ?? ""
        renaming = label
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                TextField(tr("Title"), text: $title)
                    .textFieldStyle(.plain).font(style.font(1.75, .bold))
                    .focused($titleFocused)
                    .onSubmit { model.saveTitle(title, for: session) }
                    .onChange(of: titleFocused) { _, focused in
                        if !focused { model.saveTitle(title, for: session) }
                    }
                Spacer()
                StatusPill(status: session.status, processing: model.stages[session.id] != nil)
            }
            HStack(spacing: 14) {
                Label { Text(session.startedAt, format: .dateTime.weekday(.wide).day().month(.wide).year().hour().minute()) }
                    icon: { Image(systemName: "calendar") }
                Label(clockString(session.duration), systemImage: "clock")
                if let mic = session.micDeviceName { Label(mic, systemImage: "mic") }
                if let source = session.sourceFileName {
                    Label(source, systemImage: "doc").lineLimit(1).truncationMode(.middle)
                        .help(tr("Imported from this file"))
                }
            }
            .font(.callout).foregroundStyle(.secondary)

            if let transcript, !transcript.turns.isEmpty {
                participants(transcript)
            }
            if let stage = model.stages[session.id] {
                VStack(alignment: .leading, spacing: 4) {
                    GlowProgressBar(fraction: stage.fraction)
                    Text(verbatim: stage.displayName).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: 360)
            }
            if let error = model.processingErrors[session.id] ?? (session.status == .failed ? session.errorMessage : nil) {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
            }
        }
        .card(padding: 18)
        .overlay {
            if model.stages[session.id] != nil { ProcessingAura() }
        }
        .overlay(alignment: .topTrailing) {
            // A soft glow of the accent in the corner of the header: warmth without a loud banner.
            Circle().fill(Theme.accentGradient).frame(width: 220, height: 220)
                .blur(radius: 90).opacity(0.18).offset(x: 40, y: -90)
                .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius + 4, style: .continuous))
    }

    /// The talk-time bar and, under it, one chip per participant with their share of the talking.
    private func participants(_ transcript: Transcript) -> some View {
        let shares = TranscriptTimeline.talkTime(transcript.turns, speakers: transcript.speakers)
        return VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    ForEach(shares, id: \.speaker) { share in
                        Capsule()
                            .fill(SpeakerPalette.color(for: share.speaker, in: transcript.speakers))
                            .frame(width: max(4, (proxy.size.width - CGFloat(shares.count - 1) * 2) * share.share))
                            .help(trf("%@ spoke %@ (%d%%)", displayName(share.speaker), clockString(share.seconds), Int((share.share * 100).rounded())))
                    }
                }
            }
            .frame(height: 8)
            FlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(transcript.speakers, id: \.self) { speaker in
                    let color = SpeakerPalette.color(for: speaker, in: transcript.speakers)
                    let percent = shares.first(where: { $0.speaker == speaker }).map { Int(($0.share * 100).rounded()) }
                    Button { askRename(speaker) } label: {
                        HStack(spacing: 6) {
                            AvatarView(name: displayName(speaker), color: color, size: 22)
                            Text(verbatim: displayName(speaker)).font(.callout.weight(.medium))
                            if let percent {
                                Text(verbatim: "\(percent)%").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                        .padding(.leading, 4).padding(.trailing, 10).padding(.vertical, 3)
                        .background(color.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(tr("Click to rename this speaker"))
                }
                Button { editingNames = true } label: {
                    Label(tr("Edit names"), systemImage: "pencil")
                        .font(.callout)
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .help(tr("Give each speaker the name you want; the minutes and the map change too"))
            }
        }
    }

    // MARK: Actions

    private var actions: some View {
        let processed = session.status == .processed
        let creating = model.generatingMinutes.contains(session.id)
        return HStack(alignment: .top, spacing: 14) {
            Button { model.process(session) } label: {
                Label(processed ? tr("Process again") : tr("Process"), systemImage: "waveform.badge.magnifyingglass")
            }
            .buttonStyle(SoftButtonStyle())
            .disabled(!model.canProcess(session))
            .help(tr("Turns the recording into text on this Mac. Nothing leaves your computer."))

            createMinutesControl(creating: creating)

            Spacer()
            Menu {
                Button(tr("Email the minutes")) { share(.minutes) }.disabled(minutes == nil)
                Button(tr("Email the decisions map")) { share(.map) }.disabled(insights == nil)
                Button(tr("Email the minutes and the map")) { share(.both) }.disabled(minutes == nil || insights == nil)
                Divider()
                Button(tr("Export the minutes to Word...")) { exportWord() }.disabled(minutes == nil)
            } label: {
                Label(tr("Share"), systemImage: "envelope")
            }
            .menuStyle(.borderlessButton).fixedSize()
            .disabled(minutes == nil && insights == nil)
            .help(tr("Share the minutes or the decisions map by email, or export the minutes to Word"))
            Menu {
                Button(tr("Show in Finder")) { model.reveal(session) }
                Button(tr("Open transcript.md")) { model.openTranscriptFile(session) }
                    .disabled(!model.transcriptFileExists(session))
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help(tr("More"))
        }
    }

    /// The "Crear minuta con IA" button with its one-line helper; the same control appears in the
    /// empty states of the minutes and the decisions map.
    private func createMinutesControl(creating: Bool, centered: Bool = false) -> some View {
        VStack(alignment: centered ? .center : .leading, spacing: 4) {
            Button { confirmMinutes = true } label: {
                if creating {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text(verbatim: tr("Creating the minutes...")) }
                } else {
                    Label(tr("Create minutes with AI"), systemImage: "sparkles")
                }
            }
            .buttonStyle(AccentButtonStyle())
            .disabled(!engines.isReady || transcript == nil || creating)
            Text(verbatim: engines.problem
                 ?? trf("Writes a summary, decisions, tasks and a decisions map with %@. Sends the transcript text, never the audio.", engines.summary))
                .font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(centered ? .center : .leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 380, alignment: centered ? .center : .leading)
        }
    }

    // MARK: Tabs

    @ViewBuilder private var content: some View {
        switch tab {
        case .transcript:
            TranscriptPane(session: session, transcript: transcript, player: player, cursor: player.cursor,
                           followAudio: $followAudio, onRename: askRename)
        case .minutes:
            MinutesView(text: minutes, isCreating: model.generatingMinutes.contains(session.id),
                        createAction: AnyView(createMinutesControl(creating: false, centered: true)))
        case .map:
            if let insights {
                DecisionGraphView(insights: insights,
                                  people: (transcript?.speakers ?? []).map(displayName),
                                  onSeek: { time in
                                      followAudio = true
                                      tab = .transcript
                                      player.seek(to: time)
                                  })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius + 4, style: .continuous))
            } else if model.generatingMinutes.contains(session.id) {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(verbatim: tr("Creating the minutes...")).font(Typo.rounded(16))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyStateView(symbol: "point.3.connected.trianglepath.dotted", title: tr("No decisions map yet"),
                               message: tr("The map comes with the minutes: topics, decisions, tasks and people, connected.")) {
                    createMinutesControl(creating: false, centered: true)
                }
            }
        }
    }
}

/// The tabs of a meeting: a soft track with the selected tab raised on it, icon and label.
private struct TabStrip: View {
    @Binding var selection: DetailTab
    let items: [(DetailTab, String, String)]
    @Namespace private var glide

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { tab, title, symbol in
                let selected = selection == tab
                Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { selection = tab } } label: {
                    Label(title, systemImage: symbol)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium, design: .rounded))
                        .foregroundStyle(selected ? Color.primary : Theme.textMuted)
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background {
                            if selected {
                                Capsule().fill(Theme.surfaceRaised)
                                    .overlay(Capsule().strokeBorder(Theme.hairline))
                                    .shadow(color: .black.opacity(0.15), radius: 4, y: 1)
                                    .matchedGeometryEffect(id: "tab", in: glide)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(3)
        .background(Theme.field, in: Capsule())
    }
}

/// While a meeting is being processed: a ribbon of the accent gradient runs around the header
/// card's border, and a soft light sweeps across the card, so the whole box feels alive.
private struct ProcessingAura: View {
    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let angle = Angle.degrees((t * 90).truncatingRemainder(dividingBy: 360))
            let sweep = CGFloat((t * 0.35).truncatingRemainder(dividingBy: 1))
            let shape = RoundedRectangle(cornerRadius: Theme.cornerRadius + 4, style: .continuous)
            ZStack {
                // Light sweeping left to right.
                GeometryReader { proxy in
                    LinearGradient(colors: [.clear, Theme.accent.opacity(0.10), Color(red: 0.62, green: 0.38, blue: 0.95).opacity(0.12), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: proxy.size.width * 0.45)
                        .offset(x: (proxy.size.width * 1.45) * sweep - proxy.size.width * 0.45)
                }
                .clipShape(shape)
                // Rotating gradient border with a soft glow.
                shape.strokeBorder(AngularGradient(colors: [
                    Theme.accent, Color(red: 0.62, green: 0.38, blue: 0.95), .clear, .clear, Theme.accent,
                ], center: .center, angle: angle), lineWidth: 2)
                shape.strokeBorder(AngularGradient(colors: [
                    Theme.accent.opacity(0.7), Color(red: 0.62, green: 0.38, blue: 0.95).opacity(0.7), .clear, .clear, Theme.accent.opacity(0.7),
                ], center: .center, angle: angle), lineWidth: 6)
                    .blur(radius: 8)
            }
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

/// The processing progress: a rounded track filled with the accent gradient and a light that
/// glides along the filled part.
private struct GlowProgressBar: View {
    let fraction: Double

    var body: some View {
        TimelineView(.animation) { context in
            let phase = CGFloat((context.date.timeIntervalSinceReferenceDate * 0.8).truncatingRemainder(dividingBy: 1))
            GeometryReader { proxy in
                let filled = max(8, proxy.size.width * CGFloat(min(max(fraction, 0), 1)))
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.field)
                    Capsule().fill(Theme.accentGradient)
                        .frame(width: filled)
                        .overlay {
                            LinearGradient(colors: [.clear, .white.opacity(0.55), .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 60)
                                .offset(x: (filled + 60) * phase - 60)
                        }
                        .clipShape(Capsule())
                        .shadow(color: Theme.accent.opacity(0.6), radius: 6)
                        .animation(.easeInOut(duration: 0.4), value: fraction)
                }
            }
        }
        .frame(height: 8)
    }
}
