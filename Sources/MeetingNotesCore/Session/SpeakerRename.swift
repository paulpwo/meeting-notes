// SpeakerRename.swift
//
// When the owner names a speaker ("Persona 1" -> "Santi"), the files written from the transcript
// change with it: transcript.md, the minutes (minutes.md) and the decisions map (insights.json).
// Names are replaced whole ("Persona 1" never touches "Persona 10") and all at once, so swapping
// two names works.

import Foundation

public enum SpeakerRename {
    /// The text with every whole occurrence of an old name replaced by its new name, in one pass.
    /// Matching is exact (case and accents); empty names and unchanged names are ignored.
    public static func apply(_ renames: [String: String], to original: String) -> String {
        var pairs: [String: String] = [:]
        for (old, new) in renames where !old.isEmpty && !new.isEmpty && old != new {
            pairs[old.precomposedStringWithCanonicalMapping] = new.precomposedStringWithCanonicalMapping
        }
        guard !pairs.isEmpty else { return original }
        let text = original.precomposedStringWithCanonicalMapping
        // A new name already written in full stays as it is: "Ana" -> "Ana María" must not turn
        // "Ana María" into "Ana María María". Old names still win, so swaps keep working.
        for new in Array(pairs.values) where pairs[new] == nil { pairs[new] = new }
        // Longest first, so "Persona 1 bis" wins over "Persona 1".
        let names = pairs.keys.sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
        let alternatives = names.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        guard let regex = try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}_])(?:\(alternatives))(?![\\p{L}\\p{N}_])") else {
            return text
        }
        var result = ""
        var last = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text), let replacement = pairs[String(text[range])] else { continue }
            result += text[last..<range.lowerBound]
            result += replacement
            last = range.upperBound
        }
        result += text[last...]
        return result
    }

    /// The old shown name to the new shown name of every speaker whose name changes, given the
    /// session before the change and the new names by label (an empty name restores the label).
    public static func changes(from session: MeetingSession, to names: [String: String]) -> [String: String] {
        var changes: [String: String] = [:]
        for (label, name) in names {
            let old = shownName(label, in: session.speakerNames)
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let new = trimmed.isEmpty ? label : trimmed
            if old != new { changes[old] = new }
        }
        return changes
    }

    /// The speaker names after applying `names` (by label; empty or equal to the label clears it).
    public static func updatedNames(_ current: [String: String], with names: [String: String]) -> [String: String] {
        var result = current
        for (label, name) in names {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            result[label] = trimmed.isEmpty || trimmed == label ? nil : trimmed
        }
        return result
    }

    /// The shown name of each speaker after applying `names`, or the first name two speakers would
    /// share. Two speakers with one name could never be told apart again in the minutes.
    public static func duplicate(speakers: [String], current: [String: String], names: [String: String]) -> String? {
        let updated = updatedNames(current, with: names)
        var seen = Set<String>()
        for speaker in speakers {
            let shown = shownName(speaker, in: updated).precomposedStringWithCanonicalMapping.lowercased()
            if !seen.insert(shown).inserted { return shownName(speaker, in: updated) }
        }
        return nil
    }

    static func shownName(_ label: String, in names: [String: String]) -> String {
        names[label].flatMap { $0.isEmpty ? nil : $0 } ?? label
    }
}

extension MeetingInsights {
    /// The same map with the people's names changed in every text it holds.
    public func renamingPeople(_ renames: [String: String]) -> MeetingInsights {
        func swap(_ text: String) -> String { SpeakerRename.apply(renames, to: text) }
        var copy = self
        copy.topics = topics.map { var t = $0; t.title = swap(t.title); t.summary = swap(t.summary); return t }
        copy.decisions = decisions.map { var d = $0; d.text = swap(d.text); d.madeBy = d.madeBy.map(swap); return d }
        copy.tasks = tasks.map { var a = $0; a.text = swap(a.text); a.owner = a.owner.map(swap); return a }
        return copy
    }
}

extension SessionStore {
    /// Saves the new speaker names and rewrites the files made from them: transcript.md from the
    /// transcript, and the names inside minutes.md and insights.json (the Mermaid map at the end of
    /// the minutes is drawn again from the renamed map). Throws, changing nothing, when two speakers
    /// would end up with the same name. The files are written before the session, so a failed
    /// write leaves the old names in place and the same rename can be tried again.
    @discardableResult
    public func renameSpeakers(_ names: [String: String], in session: MeetingSession) throws -> MeetingSession {
        var updated = session
        updated.speakerNames = SpeakerRename.updatedNames(session.speakerNames, with: names)
        guard updated.speakerNames != session.speakerNames else { return session }
        let transcript = transcript(for: session)
        let speakers = transcript?.speakers ?? Array(Set(names.keys).union(session.speakerNames.keys)).sorted()
        if let name = SpeakerRename.duplicate(speakers: speakers, current: session.speakerNames, names: names) {
            throw MeetingNotesError.processingFailed("two speakers cannot share the name \(name)")
        }
        let changes = SpeakerRename.changes(from: session, to: names)
        let folder = folder(for: updated)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        var renamedInsights: MeetingInsights?
        if !changes.isEmpty, let current = insights(for: session) {
            renamedInsights = current.renamingPeople(changes)
            if renamedInsights != current {
                try encoder.encode(renamedInsights).write(to: folder.appendingPathComponent(SessionFiles.insights), options: .atomic)
            }
        }
        let minutesURL = folder.appendingPathComponent(SessionFiles.minutes)
        if !changes.isEmpty, let minutes = try? String(contentsOf: minutesURL, encoding: .utf8) {
            var renamed: String
            if minutes.contains("```mermaid"), let map = renamedInsights {
                // Names go into the map's labels escaped; draw the map again instead of patching it.
                let body = SpeakerRename.apply(changes, to: MinutesEmail.minutesBody(minutes))
                let spanish = transcript.map { MinutesLanguage.looksSpanish($0) } ?? MinutesLanguage.looksSpanish(minutes)
                renamed = InsightsMermaid.appending(to: body, insights: map, spanish: spanish) + "\n"
            } else {
                renamed = SpeakerRename.apply(changes, to: minutes)
            }
            if renamed != minutes { try Data(renamed.utf8).write(to: minutesURL, options: .atomic) }
        }
        if let transcript {
            let markdown = MarkdownExporter.transcriptMarkdown(transcript, session: updated)
            try markdown.write(to: folder.appendingPathComponent(SessionFiles.transcriptMarkdown), atomically: true, encoding: .utf8)
        }
        try save(updated)
        return updated
    }
}
