// Theme.swift
//
// The visual identity shared by every screen: one warm accent, and one color per speaker used the
// same way in the transcript, the player timeline, the talk-time bar and the decisions map, so a
// person is recognizable by color everywhere. Owned by the parent; writers use it, never fork it.

import SwiftUI

enum Theme {
    /// Main accent: a warm coral to violet sweep, used sparingly (record button, primary actions).
    static let accentGradient = LinearGradient(
        colors: [Color(red: 0.98, green: 0.45, blue: 0.36), Color(red: 0.62, green: 0.38, blue: 0.95)],
        startPoint: .topLeading, endPoint: .bottomTrailing)
    static let accent = Color(red: 0.93, green: 0.44, blue: 0.42)
    static let cornerRadius: CGFloat = 12
}

enum SpeakerPalette {
    /// Distinct, friendly colors that read well in light and dark mode.
    static let colors: [Color] = [
        Color(red: 0.20, green: 0.55, blue: 0.96),  // blue
        Color(red: 0.96, green: 0.55, blue: 0.20),  // orange
        Color(red: 0.22, green: 0.72, blue: 0.48),  // green
        Color(red: 0.78, green: 0.36, blue: 0.86),  // purple
        Color(red: 0.93, green: 0.33, blue: 0.47),  // pink
        Color(red: 0.16, green: 0.70, blue: 0.78),  // teal
        Color(red: 0.85, green: 0.70, blue: 0.16),  // gold
        Color(red: 0.50, green: 0.55, blue: 0.62),  // slate
    ]

    /// Color of a speaker label, stable for a meeting: its position in the transcript's speakers.
    static func color(for speaker: String, in speakers: [String]) -> Color {
        if let index = speakers.firstIndex(of: speaker) { return colors[index % colors.count] }
        let sum = speaker.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return colors[sum % colors.count]
    }

    /// One or two initials for an avatar ("Persona 2" -> "P2", "Carolina Ruiz" -> "CR").
    static func initials(_ name: String) -> String {
        let parts = name.split(separator: " ")
        guard let first = parts.first?.first else { return "?" }
        if parts.count > 1, let second = parts[1].first { return String(first).uppercased() + String(second).uppercased() }
        return String(first).uppercased()
    }
}
