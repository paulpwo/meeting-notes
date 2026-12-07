// Localization.swift
//
// Small helpers so every piece of interface text comes from the app's resource bundle
// (Resources/{en,es}.lproj/Localizable.strings). The English text is the key. Speaker labels are
// meeting data, not interface text, and never go through these helpers.

import Foundation
import MeetingNotesCore

/// Interface text in the user's language, looked up in the SwiftPM resource bundle.
func tr(_ key: String) -> String {
    NSLocalizedString(key, bundle: .module, comment: "")
}

/// Interface text with printf-style arguments (%@, %d).
func trf(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: tr(key), locale: Locale.current, arguments: arguments)
}

extension AudioTransport {
    /// Short transport name shown next to a microphone.
    var displayName: String {
        switch self {
        case .builtIn: return tr("Built-in")
        case .usb: return tr("USB")
        case .bluetooth: return tr("Bluetooth")
        case .virtual: return tr("Virtual")
        case .aggregate: return tr("Aggregate")
        case .other: return tr("Other")
        }
    }
}

extension AudioInputDevice {
    /// "Name (USB)": what the pickers show.
    var pickerLabel: String { "\(name) (\(transport.displayName))" }
}

extension SessionStatus {
    var displayName: String {
        switch self {
        case .recording: return tr("Recording")
        case .recorded: return tr("Recorded")
        case .processing: return tr("Processing")
        case .processed: return tr("Processed")
        case .failed: return tr("Failed")
        }
    }
}

extension ProcessingStage {
    var displayName: String {
        switch self {
        case .loading: return tr("Loading models")
        case .removingEcho: return tr("Removing echo")
        case .transcribingMic: return tr("Transcribing microphone")
        case .transcribingSystem: return tr("Transcribing system audio")
        case .diarizingSystem: return tr("Identifying speakers (system)")
        case .diarizingMic: return tr("Identifying speakers (microphone)")
        case .merging: return tr("Building the transcript")
        case .done: return tr("Done")
        }
    }

    /// Rough progress in 0...1, by position in the pipeline.
    var fraction: Double {
        let all = ProcessingStage.allCases
        guard let index = all.firstIndex(of: self) else { return 0 }
        return Double(index) / Double(all.count - 1)
    }
}

/// "mm:ss" or "h:mm:ss".
func clockString(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds.rounded()))
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
}

/// Maps a dBFS level to 0...1 for a meter (-60 dB and below is empty).
func meterFraction(_ dBFS: Float) -> Double {
    // -80 dBFS to 0: a quiet room (about -70) still shows a sliver, so a live microphone is visible.
    Double(min(1, max(0, (dBFS + 80) / 80)))
}
