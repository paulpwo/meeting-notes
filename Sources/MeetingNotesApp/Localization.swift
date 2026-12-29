// Localization.swift
//
// Small helpers so every piece of interface text comes from the app's resource bundle
// (Resources/{en,es}.lproj/Localizable.strings). The English text is the key. Speaker labels are
// meeting data, not interface text, and never go through these helpers.
//
// Spanish is the default. The language is the owner's own setting ("appLanguage" in UserDefaults),
// not the system language: tr() reads the matching .lproj directly, and applyAtLaunch() mirrors the
// choice into the "AppleLanguages" default before SwiftUI starts so the AppKit menus (File, Edit,
// View, Window, Help) follow it on the next launch.

import Foundation
import MeetingNotesCore

/// The two interface languages the app ships.
enum AppLanguage: String, CaseIterable, Identifiable {
    case es, en

    var id: String { rawValue }

    /// Native name, deliberately not translated: a person must find their language in any language.
    var displayName: String {
        switch self {
        case .es: return "Español"
        case .en: return "English"
        }
    }

    var locale: Locale { Locale(identifier: rawValue) }

    static let defaultsKey = "appLanguage"

    /// The saved choice, Spanish when nothing was chosen yet or the value is unknown.
    static var current: AppLanguage {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(AppLanguage.init(rawValue:)) ?? .es
    }

    /// The language the running process started with. Menus follow it until the next launch, so
    /// Settings compares it with "current" to ask for a restart. First access happens in
    /// applyAtLaunch(), before any change is possible.
    static let launched: AppLanguage = current

    /// Called first thing in main(), before SwiftUI/AppKit read the language: stores the choice as
    /// the app domain's "AppleLanguages" so the system menus use it whatever the system language is.
    static func applyAtLaunch(defaults: UserDefaults = .standard) {
        defaults.set([launched.rawValue], forKey: "AppleLanguages")
    }
}

/// The app's resource bundle. Inside the .app it is Contents/Resources/MeetingNotes_MeetingNotesApp.bundle;
/// the generated Bundle.module accessor only looks next to the executable's bundle root and in the
/// build folder of the machine that compiled it, so a downloaded app crashed on launch. Bundle.module
/// stays the last resort for "swift run".
enum AppResources {
    static let bundleName = "MeetingNotes_MeetingNotesApp.bundle"

    static let bundle: Bundle = {
        let candidates = [Bundle.main.resourceURL, Bundle.main.bundleURL].compactMap { $0?.appendingPathComponent(bundleName) }
        for url in candidates {
            if let found = Bundle(url: url) { return found }
        }
        return Bundle.module
    }()

    /// True when the bundle in use lives inside the running app (what a downloaded release needs).
    static var isInsideApp: Bool {
        bundle.bundleURL.resolvingSymlinksInPath().path.hasPrefix(Bundle.main.bundleURL.resolvingSymlinksInPath().path)
    }
}

/// Sub-bundles of the resource bundle, one per language (Resources/<code>.lproj).
private enum LanguageBundles {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [AppLanguage: Bundle] = [:]

    static func bundle(for language: AppLanguage) -> Bundle {
        lock.lock(); defer { lock.unlock() }
        if let cached = cache[language] { return cached }
        let resolved = AppResources.bundle.path(forResource: language.rawValue, ofType: "lproj").flatMap(Bundle.init(path:)) ?? AppResources.bundle
        cache[language] = resolved
        return resolved
    }
}

/// Interface text in the chosen language (Spanish by default).
func tr(_ key: String) -> String {
    LanguageBundles.bundle(for: .current).localizedString(forKey: key, value: key, table: nil)
}

/// Interface text with printf-style arguments (%@, %d).
func trf(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: tr(key), locale: AppLanguage.current.locale, arguments: arguments)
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
        case .queued: return tr("Waiting for the previous meeting")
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
    // Never trap: a non-finite or absurd time (from a damaged file or model output) shows as 00:00
    // or is capped at 24 h before the integer conversion.
    guard seconds.isFinite else { return "00:00" }
    let total = Int(min(max(0, seconds), 86_400).rounded())
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
}

/// Maps a dBFS level to 0...1 for a meter (-60 dB and below is empty).
func meterFraction(_ dBFS: Float) -> Double {
    // -80 dBFS to 0: a quiet room (about -70) still shows a sliver, so a live microphone is visible.
    Double(min(1, max(0, (dBFS + 80) / 80)))
}
