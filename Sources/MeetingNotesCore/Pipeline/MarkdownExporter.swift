// MarkdownExporter.swift
//
// transcript.md: a header with the title, the date and the duration, then one paragraph per turn,
// "**<display name>** [mm:ss]: text". The display name is the name the owner gave to the label
// (session.speakerNames) when there is one.

import Foundation

public enum MarkdownExporter {
    public static func transcriptMarkdown(_ transcript: Transcript, session: MeetingSession) -> String {
        var text = "# \(session.title)\n\n\(dateString(session.startedAt)) \u{00B7} \(stamp(session.duration))\n\n"
        for turn in transcript.turns {
            let name = session.speakerNames[turn.speaker].flatMap { $0.isEmpty ? nil : $0 } ?? turn.speaker
            text += "**\(name)** [\(stamp(turn.start))]: \(turn.text)\n\n"
        }
        return text
    }

    /// "mm:ss"; minutes keep counting past 59.
    static func stamp(_ seconds: Double) -> String {
        // Never trap on a damaged time: non-finite becomes 0, anything past 24 h is capped.
        guard seconds.isFinite else { return "00:00" }
        let total = Int(min(max(0, seconds), 86_400))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private static func dateString(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }
}
