// TranscriptPane.swift
//
// The transcript of a meeting as cards, one per turn, synced with the player: the turn being
// played has a soft highlighted card, its current word is emphasized by time (when the turn has
// word timings), the list follows the audio while "Follow the audio" is on and stops following as
// soon as the owner scrolls by hand. Clicking a turn seeks to its start, clicking a word seeks to
// that word. A search field highlights matches and steps through them. Clicking a speaker's name
// asks to rename that speaker.

import MeetingNotesCore
import SwiftUI

struct TranscriptPane: View {
    let session: MeetingSession
    let transcript: Transcript?
    @ObservedObject var player: PlayerModel
    @ObservedObject var cursor: PlaybackCursor
    @Binding var followAudio: Bool
    let onRename: (String) -> Void

    @State private var query = ""
    @State private var matchPosition = 0

    private var matches: [Int] {
        guard let transcript else { return [] }
        return TranscriptTimeline.matchingTurns(in: transcript.turns, query: query)
    }

    var body: some View {
        if let transcript, !transcript.turns.isEmpty {
            VStack(spacing: 10) {
                toolbar(matchCount: matches.count)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(transcript.turns.enumerated()), id: \.offset) { index, turn in
                                TurnCard(
                                    turn: turn,
                                    displayName: session.speakerNames[turn.speaker] ?? turn.speaker,
                                    color: SpeakerPalette.color(for: turn.speaker, in: transcript.speakers),
                                    isActive: cursor.turn == index,
                                    activeWord: cursor.turn == index ? cursor.word : nil,
                                    query: query,
                                    isCurrentMatch: !matches.isEmpty && matches[min(matchPosition, matches.count - 1)] == index,
                                    onSeek: { time in followAudio = true; player.seek(to: time) },
                                    onRename: { onRename(turn.speaker) })
                                .id(index)
                            }
                        }
                        .padding(.vertical, 4).padding(.horizontal, 2)
                    }
                    .background(WindowEventMonitor.userScroll { followAudio = false })
                    .onChange(of: cursor.turn) { _, turn in
                        guard followAudio, let turn else { return }
                        withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(turn, anchor: .center) }
                    }
                    .onChange(of: followAudio) { _, follow in
                        guard follow, let turn = cursor.turn else { return }
                        withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(turn, anchor: .center) }
                    }
                    .onChange(of: matchPosition) { _, _ in scrollToCurrentMatch(proxy) }
                    .onChange(of: query) { _, _ in
                        matchPosition = 0
                        scrollToCurrentMatch(proxy)
                    }
                }
            }
        } else if transcript != nil {
            // Processed, but the recognizer found no words (silence or non-speech audio).
            EmptyStateView(symbol: "waveform.slash", title: tr("No speech was found in this recording."),
                           message: tr("Try processing it again, or check that the right microphone was selected."))
        } else {
            EmptyStateView(symbol: "text.bubble", title: tr("There is no transcript yet"),
                           message: tr("Use Process to turn the recording into text. It runs on this Mac."))
        }
    }

    private func scrollToCurrentMatch(_ proxy: ScrollViewProxy) {
        let found = matches
        guard !found.isEmpty else { return }
        followAudio = false
        withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(found[min(matchPosition, found.count - 1)], anchor: .center) }
    }

    private func toolbar(matchCount: Int) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(tr("Search the transcript"), text: $query)
                    .textFieldStyle(.plain)
                    .onSubmit { step(1, count: matchCount) }
                if !query.isEmpty {
                    Text(verbatim: matchCount == 0 ? tr("No results") : trf("%d of %d", min(matchPosition, matchCount - 1) + 1, matchCount))
                        .font(.caption).foregroundStyle(.secondary)
                    Button { step(-1, count: matchCount) } label: { Image(systemName: "chevron.up") }
                        .disabled(matchCount == 0).help(tr("Previous result"))
                    Button { step(1, count: matchCount) } label: { Image(systemName: "chevron.down") }
                        .disabled(matchCount == 0).help(tr("Next result"))
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .help(tr("Clear search"))
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Theme.field, in: Capsule())
            .frame(maxWidth: 380)
            Spacer()
            Toggle(isOn: $followAudio) {
                Label(tr("Follow the audio"), systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .tint(Theme.accent)
            .help(tr("The transcript scrolls along with the audio. It stops when you scroll."))
        }
    }

    private func step(_ direction: Int, count: Int) {
        guard count > 0 else { return }
        matchPosition = (matchPosition + direction + count) % count
    }
}

/// One turn: avatar, name, time and text. With word timings the text is a flow of clickable words.
private struct TurnCard: View {
    @Environment(\.readingStyle) private var style
    let turn: TranscriptTurn
    let displayName: String
    let color: Color
    let isActive: Bool
    let activeWord: Int?
    let query: String
    let isCurrentMatch: Bool
    let onSeek: (Double) -> Void
    let onRename: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AvatarView(name: displayName, color: color, size: 32)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Button(action: onRename) {
                        Text(verbatim: displayName).font(style.font(0.93, .semibold)).foregroundStyle(color)
                    }
                    .buttonStyle(.plain)
                    .help(tr("Click to rename this speaker"))
                    Button { onSeek(turn.start) } label: {
                        Text(verbatim: clockString(turn.start))
                            .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(tr("Play from here"))
                }
                content
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                .fill(isActive ? color.opacity(0.13) : Color.clear))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                .strokeBorder(isCurrentMatch ? Theme.accent : (isActive ? color.opacity(0.35) : Color.clear), lineWidth: isCurrentMatch ? 2 : 1))
        .contentShape(Rectangle())
        .onTapGesture { onSeek(turn.start) }
        .animation(.easeOut(duration: 0.2), value: isActive)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(displayName), \(clockString(turn.start)), \(turn.text)")
        .accessibilityAction { onSeek(turn.start) }
        // The combined element hides the inner rename button from VoiceOver; offer it as a named action.
        .accessibilityAction(named: Text(verbatim: tr("Rename speaker"))) { onRename() }
    }

    @ViewBuilder private var content: some View {
        if let words = turn.words, !words.isEmpty {
            FlowLayout(spacing: 0, lineSpacing: 3) {
                ForEach(Array(words.enumerated()), id: \.offset) { index, word in
                    WordView(text: word.text, state: wordState(index), highlighted: isHit(word.text))
                        .onTapGesture { onSeek(word.start) }
                }
            }
        } else {
            Text(highlighted(turn.text))
                .font(style.font()).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func wordState(_ index: Int) -> WordView.State {
        guard isActive, let activeWord else { return .normal }
        if index == activeWord { return .current }
        return index < activeWord ? .spoken : .upcoming
    }

    private func isHit(_ word: String) -> Bool {
        let needle = TranscriptTimeline.folded(query.trimmingCharacters(in: .whitespaces))
        return !needle.isEmpty && TranscriptTimeline.folded(word).contains(needle)
    }

    /// The turn text with every match of the search marked.
    private func highlighted(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return result }
        var searchStart = text.startIndex
        while let found = text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<text.endIndex) {
            if let range = Range(found, in: result) { result[range].backgroundColor = Theme.accent.opacity(0.35) }
            searchStart = found.upperBound
        }
        return result
    }
}

/// One word of a turn with word timings. The word being spoken is accented, the ones already
/// spoken stay full strength and the ones to come are slightly softer, so the eye can follow.
private struct WordView: View {
    @Environment(\.readingStyle) private var style
    enum State { case normal, spoken, current, upcoming }
    let text: String
    let state: State
    let highlighted: Bool

    var body: some View {
        Text(verbatim: text)
            .font(style.font())
            .foregroundStyle(color)
            .padding(.horizontal, 2)
            .background(background, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .contentShape(Rectangle())
    }

    private var color: Color {
        switch state {
        case .current: return Theme.accent
        case .upcoming: return Color.primary.opacity(0.55)
        case .normal, .spoken: return Color.primary
        }
    }

    private var background: Color {
        if state == .current { return Theme.accent.opacity(0.18) }
        return highlighted ? Theme.accent.opacity(0.30) : Color.clear
    }
}
