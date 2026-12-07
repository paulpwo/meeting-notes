// TranscriptTimeline.swift
//
// Pure rules that connect the playback clock to the transcript, kept free of SwiftUI so they can be
// checked in isolation (the smoke test runs them): which turn and which word are being played at a
// given time, who spoke when (the player's scrubber), how much each person spoke (the talk-time
// bar), and which turns match a search.

import Foundation
import MeetingNotesCore

enum TranscriptTimeline {
    /// How long after a turn ends it still counts as "being played" (natural pauses between turns).
    static let turnGrace = 2.0
    /// Same for a word inside a turn.
    static let wordGrace = 1.0

    /// Index of the turn being played at "time": the last turn that started at or before it, unless
    /// that turn ended more than turnGrace seconds ago. Turns are ordered by start.
    static func activeTurn(in turns: [TranscriptTurn], at time: Double) -> Int? {
        var low = 0, high = turns.count - 1, found: Int?
        while low <= high {
            let mid = (low + high) / 2
            if turns[mid].start <= time { found = mid; low = mid + 1 } else { high = mid - 1 }
        }
        guard let index = found, time <= turns[index].end + turnGrace else { return nil }
        return index
    }

    /// Index of the word being spoken at "time" inside a turn that has word timings.
    static func activeWord(in turn: TranscriptTurn, at time: Double) -> Int? {
        guard let words = turn.words, !words.isEmpty else { return nil }
        var low = 0, high = words.count - 1, found: Int?
        while low <= high {
            let mid = (low + high) / 2
            if words[mid].start <= time { found = mid; low = mid + 1 } else { high = mid - 1 }
        }
        guard let index = found, time <= words[index].end + wordGrace else { return nil }
        return index
    }

    /// One colored stretch of the scrubber: who spoke between start and end.
    struct SpeakerSegment: Equatable {
        var speaker: String
        var start: Double
        var end: Double
    }

    /// Segments for the scrubber, one per turn, with touching turns of the same speaker joined.
    static func speakerSegments(_ turns: [TranscriptTurn]) -> [SpeakerSegment] {
        var result: [SpeakerSegment] = []
        for turn in turns where turn.end > turn.start {
            if var last = result.last, last.speaker == turn.speaker, turn.start - last.end < 0.5 {
                last.end = max(last.end, turn.end)
                result[result.count - 1] = last
            } else {
                result.append(SpeakerSegment(speaker: turn.speaker, start: turn.start, end: turn.end))
            }
        }
        return result
    }

    /// Speaking time of one person and their share of everybody's speaking time (0...1).
    struct TalkShare: Equatable {
        var speaker: String
        var seconds: Double
        var share: Double
    }

    /// Talk time per speaker from the turn durations, most talkative first. Empty without turns.
    static func talkTime(_ turns: [TranscriptTurn], speakers: [String]) -> [TalkShare] {
        var seconds: [String: Double] = [:]
        for turn in turns { seconds[turn.speaker, default: 0] += max(0, turn.end - turn.start) }
        let total = seconds.values.reduce(0, +)
        guard total > 0 else { return [] }
        let order = speakers + seconds.keys.filter { !speakers.contains($0) }.sorted()
        return order.compactMap { speaker -> TalkShare? in
            guard let value = seconds[speaker], value > 0 else { return nil }
            return TalkShare(speaker: speaker, seconds: value, share: value / total)
        }
        .sorted { $0.seconds > $1.seconds }
    }

    /// Lowercased, accent-free text used to compare search queries with transcript text.
    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Indexes of the turns whose text contains the query (ignoring case and accents).
    static func matchingTurns(in turns: [TranscriptTurn], query: String) -> [Int] {
        let needle = folded(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty else { return [] }
        return turns.indices.filter { folded(turns[$0].text).contains(needle) }
    }
}
