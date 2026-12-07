// AsrWordMerge.swift
//
// Joins sub-word tokens (with their times in seconds) into the words TranscriptMerger consumes. Shared by
// both engines: a token that starts with a space or the SentencePiece marker begins a new word; the
// others continue the current one, punctuation included.

import Foundation

struct AsrToken: Equatable {
    var text: String
    var start: Double
    var end: Double
}

enum AsrWordMerge {
    /// Words from tokens. `shift` is subtracted from every time (audio was padded at the start by that many
    /// seconds); words that end before time zero are dropped, a word that straddles zero starts at zero.
    static func words(from tokens: [AsrToken], shift: Double = 0) -> [TimedWord] {
        var words: [TimedWord] = []
        var text = ""
        var start: Double?
        var end = 0.0
        func flush() {
            guard let s = start, !text.isEmpty else { return }
            let e = end - shift
            if e > 0 { words.append(TimedWord(word: text, start: max(0, s - shift), end: e)) }
        }
        for raw in tokens {
            // Special tokens the model emits for symbols it has no piece for are not words.
            var t = raw
            t.text = raw.text.replacingOccurrences(of: "<unk>", with: "").replacingOccurrences(of: "<blank>", with: "")
            if t.text.isEmpty != raw.text.isEmpty && t.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            let startsWord = t.text.hasPrefix(" ") || t.text.hasPrefix("\n") || t.text.hasPrefix("\t") || t.text.hasPrefix("\u{2581}")
            if startsWord {
                flush()
                text = t.text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\u{2581}", with: "")
                start = t.start
            } else {
                if start == nil { start = t.start }
                text += t.text
            }
            end = t.end
        }
        flush()
        return words
    }
}
