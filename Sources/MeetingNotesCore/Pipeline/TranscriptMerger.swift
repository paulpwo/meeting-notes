// TranscriptMerger.swift
//
// The merge rules of the quality spike (tools/merge.py) as pure functions, so they are testable
// without audio or models:
//  - words are grouped into sentences that end at . ? ! \u{2026} or at a pause longer than 1.5 s;
//  - one speaker is chosen per sentence by total overlap seconds with the diarizer's segments
//    (the nearest segment when none overlaps), so a turn's first word that falls in the gap before
//    the diarizer's segment starts stays with its sentence;
//  - both channels are shifted onto one timeline that starts at the earlier channel;
//  - words are ordered by sentence start, so two people talking at once keep whole sentences;
//  - consecutive turns of one speaker are merged when the gap is at most 1.5 s;
//  - every turn keeps its words with their timeline times (TranscriptTurn.words), for playback.
// Labels: remote speakers of the system channel are "<remotePrefix> N" in order of appearance; the
// microphone is the owner unless a voice matcher says otherwise (see `merge`).

import Foundation

/// A recognised word with its time inside its own channel's file.
public struct TimedWord: Equatable, Sendable {
    public var word: String
    public var start: Double
    public var end: Double

    public init(word: String, start: Double, end: Double) {
        self.word = word
        self.start = start
        self.end = end
    }
}

/// Seconds each channel's first sample lies after the start of the meeting (the earlier channel).
public struct ChannelOffsets: Equatable, Sendable {
    public var mic: Double
    public var system: Double

    public init(mic: Double, system: Double) {
        self.mic = mic
        self.system = system
    }

    /// From the session's micStartOffset (mic first sample minus system first sample).
    public init(micStartOffset: Double) {
        self.init(mic: max(0, micStartOffset), system: max(0, -micStartOffset))
    }
}

public enum TranscriptMerger {
    /// Pause and same-speaker gap limit, in seconds.
    public static let gap = 1.5
    public static let sentenceEnds: [Character] = [".", "?", "!", "\u{2026}"]

    /// Splits words into sentences at closing punctuation or a pause longer than `gap`.
    public static func sentences(_ words: [TimedWord]) -> [[TimedWord]] {
        var result: [[TimedWord]] = []
        var current: [TimedWord] = []
        for w in words {
            if let last = current.last, w.start - last.end > gap {
                result.append(current)
                current = []
            }
            current.append(w)
            if let c = w.word.last, sentenceEnds.contains(c) {
                result.append(current)
                current = []
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// The speaker whose segments overlap the sentence's words the longest; the nearest segment
    /// when none overlaps; nil without segments.
    public static func speaker(of sentence: [TimedWord], segments: [SpeakerSegment]) -> String? {
        var seconds: [String: Double] = [:]
        var order: [String] = []
        for w in sentence {
            for seg in segments {
                let overlap = min(w.end, seg.end) - max(w.start, seg.start)
                if overlap > 0 {
                    if seconds[seg.speakerID] == nil { order.append(seg.speakerID) }
                    seconds[seg.speakerID, default: 0] += overlap
                }
            }
        }
        if !seconds.isEmpty {
            // Ties go to the speaker seen first, like Python's max over an insertion-ordered dict.
            return order.reduce(order[0]) { best, id in seconds[id]! > seconds[best]! ? id : best }
        }
        guard let first = sentence.first, let last = sentence.last, !segments.isEmpty else { return nil }
        let mid = (first.start + last.end) / 2
        return segments.min { distance(mid, $0) < distance(mid, $1) }?.speakerID
    }

    private static func distance(_ t: Double, _ s: SpeakerSegment) -> Double { min(abs(t - s.start), abs(t - s.end)) }

    /// One sentence with its speaker label, ready for ordering.
    struct LabeledSentence {
        var speaker: String
        var channel: Channel
        var words: [TimedWord]   // already on the shared timeline
    }

    /// Builds the transcript from both channels.
    ///
    /// - room: the system channel is silent; the microphone holds everyone, so mic speakers are
    ///   remote participants ("Persona N") except those the voice matcher marks as the owner.
    /// - call: system speakers are "Persona N"; with a voice matcher and mic segments, owner IDs get
    ///   the owner label and the other mic speakers "En la sala N"; otherwise every mic word is the owner.
    public static func merge(micWords: [TimedWord], micSegments: [SpeakerSegment]?,
                             systemWords: [TimedWord], systemSegments: [SpeakerSegment]?,
                             offsets: ChannelOffsets, room: Bool, options: ProcessingOptions) -> Transcript {
        let labels = options.labels
        var counters: [String: [String: Int]] = [:]   // prefix -> speaker id -> number
        func numbered(_ prefix: String, _ id: String?) -> String {
            guard let id else { return "\(prefix) ?" }
            var map = counters[prefix, default: [:]]
            if let n = map[id] { return "\(prefix) \(n)" }
            let n = map.count + 1
            map[id] = n
            counters[prefix] = map
            return "\(prefix) \(n)"
        }

        var labeled: [LabeledSentence] = []
        func add(_ words: [TimedWord], offset: Double, channel: Channel, label: ([TimedWord]) -> String) {
            for sentence in sentences(words) {
                let shifted = sentence.map { TimedWord(word: $0.word, start: $0.start + offset, end: $0.end + offset) }
                labeled.append(LabeledSentence(speaker: label(sentence), channel: channel, words: shifted))
            }
        }

        if !room {
            let segs = systemSegments ?? []
            add(systemWords, offset: offsets.system, channel: .system) { sentence in
                numbered(labels.remotePrefix, speaker(of: sentence, segments: segs))
            }
        }

        let segs = micSegments ?? []
        let owners: Set<String> = {
            guard let matcher = options.ownerVoice, !segs.isEmpty else { return [] }
            return matcher.ownerSpeakerIDs(in: segs)
        }()
        add(micWords, offset: offsets.mic, channel: .mic) { sentence in
            if room {
                let id = speaker(of: sentence, segments: segs)
                if let id, owners.contains(id) { return labels.owner }
                return numbered(labels.remotePrefix, id)
            }
            guard options.ownerVoice != nil, !segs.isEmpty else { return labels.owner }
            let id = speaker(of: sentence, segments: segs)
            if let id, owners.contains(id) { return labels.owner }
            return numbered(labels.roomPrefix, id)
        }

        let turns = makeTurns(labeled)
        var speakers: [String] = []
        for t in turns where !speakers.contains(t.speaker) { speakers.append(t.speaker) }
        return Transcript(speakers: speakers, turns: turns)
    }

    /// Orders sentences by start (stable) and merges same-speaker neighbours closer than `gap`.
    static func makeTurns(_ sentences: [LabeledSentence]) -> [TranscriptTurn] {
        let ordered = sentences.enumerated().filter { !$0.element.words.isEmpty }.sorted {
            let a = $0.element.words[0].start, b = $1.element.words[0].start
            return a != b ? a < b : $0.offset < $1.offset
        }.map(\.element)
        var turns: [TranscriptTurn] = []
        for sentence in ordered {
            for w in sentence.words {
                if let last = turns.last, last.speaker == sentence.speaker, abs(w.start - last.end) <= gap {
                    turns[turns.count - 1].text += " " + w.word
                    turns[turns.count - 1].end = w.end
                    turns[turns.count - 1].words?.append(TranscriptWord(text: w.word, start: w.start, end: w.end))
                } else {
                    turns.append(TranscriptTurn(speaker: sentence.speaker, start: w.start, end: w.end,
                                                text: w.word, channel: sentence.channel,
                                                words: [TranscriptWord(text: w.word, start: w.start, end: w.end)]))
                }
            }
        }
        return turns
    }
}
