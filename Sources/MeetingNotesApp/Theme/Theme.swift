// Theme.swift
//
// The visual identity shared by every screen: one warm accent, and one color per speaker used the
// same way in the transcript, the player timeline, the talk-time bar and the decisions map, so a
// person is recognizable by color everywhere. Owned by the parent; writers use it, never fork it.

import AppKit
import SwiftUI

enum Theme {
    /// A color with one value for light mode and one for dark mode.
    static func adaptive(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    private static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    // Surfaces, from the back of the window to the front. Dark mode is a deep ink, never system grey.
    static let canvasNS = adaptive(light: rgb(0xF5F4F8), dark: rgb(0x0B0B10))
    static let canvas = Color(nsColor: canvasNS)
    static let sidebar = Color(nsColor: adaptive(light: rgb(0xECEAF1), dark: rgb(0x0F0F15)))
    static let surface = Color(nsColor: adaptive(light: rgb(0xFFFFFF), dark: rgb(0x16161E)))
    static let surfaceRaised = Color(nsColor: adaptive(light: rgb(0xFFFFFF), dark: rgb(0x1D1D27)))
    static let hairline = Color(nsColor: adaptive(light: rgb(0x000000, 0.08), dark: rgb(0xFFFFFF, 0.07)))
    static let field = Color(nsColor: adaptive(light: rgb(0x000000, 0.05), dark: rgb(0xFFFFFF, 0.06)))
    static let textMuted = Color(nsColor: adaptive(light: rgb(0x6B6878), dark: rgb(0x9A98AA)))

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

/// The owner's reading font and size (Settings > Appearance), used by the transcript, the minutes
/// and the meeting title. Headings scale with the chosen size so the page keeps its proportions.
struct ReadingStyle: Equatable {
    static let fontKey = "readingFont"
    static let sizeKey = "readingSize"
    static let defaultFont = "system"
    static let defaultSize: Double = 15
    static let sizeRange: ClosedRange<Double> = 12...24

    /// "system", "rounded", "serif", "mono" or "family:<installed family name>".
    var font: String = ReadingStyle.defaultFont
    var size: Double = ReadingStyle.defaultSize

    func font(_ scale: Double = 1, _ weight: Font.Weight = .regular) -> Font {
        let points = CGFloat(min(max(size, Self.sizeRange.lowerBound), Self.sizeRange.upperBound) * scale)
        switch font {
        case "rounded": return .system(size: points, weight: weight, design: .rounded)
        case "serif": return .system(size: points, weight: weight, design: .serif)
        case "mono": return .system(size: points, weight: weight, design: .monospaced)
        default:
            if font.hasPrefix("family:") {
                return Font.custom(String(font.dropFirst("family:".count)), size: points).weight(weight)
            }
            return .system(size: points, weight: weight)
        }
    }

    /// Installed font families a person would pick (hidden system families left out).
    static var installedFamilies: [String] {
        NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }.sorted()
    }
}

private struct ReadingStyleKey: EnvironmentKey {
    static let defaultValue = ReadingStyle()
}

extension EnvironmentValues {
    var readingStyle: ReadingStyle {
        get { self[ReadingStyleKey.self] }
        set { self[ReadingStyleKey.self] = newValue }
    }
}
