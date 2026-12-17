// SmokeTest.swift
//
// "MeetingNotes --smoke-test": prints one JSON line proving the packaged app found its resource
// bundle, can read the English and Spanish strings, can list input devices and knows where the
// session store lives. It never starts SwiftUI, a recording or any permission prompt (listing
// devices does not need one). The bundle is searched by hand first because the generated
// Bundle.module accessor stops the process when it cannot find the bundle.

import Foundation
import MeetingNotesCore

enum SmokeTest {
    private static let bundleName = "MeetingNotes_MeetingNotesApp.bundle"
    private static let sampleKeys = ["Record", "Open Meeting Notes", "Create minutes with AI"]

    static func run() {
        var report: [String: Any] = [:]
        let found = locateBundle()
        report["resourceBundleFound"] = found != nil
        report["resourceBundlePath"] = found?.path ?? ""
        // A packaged app must use the bundle inside itself, never the build folder of this machine.
        report["resourceBundleInUse"] = AppResources.bundle.bundleURL.path
        report["resourceBundleInsideApp"] = Bundle.main.bundleURL.pathExtension != "app" || AppResources.isInsideApp
        if found != nil {
            // Same bundle the app uses for its interface text.
            let bundle = AppResources.bundle
            func value(_ key: String, language: String) -> String {
                guard let path = bundle.path(forResource: language, ofType: "lproj"), let sub = Bundle(path: path) else { return "" }
                return sub.localizedString(forKey: key, value: "<missing>", table: nil)
            }
            report["strings"] = sampleKeys.map { ["key": $0, "en": value($0, language: "en"), "es": value($0, language: "es"), "current": tr($0)] }
        } else {
            report["strings"] = [Any]()
        }
        report["appLanguage"] = AppLanguage.current.rawValue
        report["selfChecks"] = selfChecks().map { ["name": $0.name, "ok": $0.ok] }
        report["inputDevices"] = CoreAudioDeviceCatalog().inputDevices().count
        // Sharing by email attaches a picture of the decisions map; it must draw off screen.
        let sample = MeetingInsights(topics: [.init(id: "t1", title: "Plan", summary: "Q1")],
                                     decisions: [.init(id: "d1", text: "Ship it", topicID: "t1", madeBy: "Ana")],
                                     tasks: [.init(id: "a1", text: "Send the report", owner: "Ana", decisionID: "d1")])
        let png = MainActor.assumeIsolated { EmailShare.mapPNG(insights: sample, people: ["Ana"]) }
        report["mapImageBytes"] = png?.count ?? 0
        report["mapImageRendered"] = (png?.count ?? 0) > 5_000 && png?.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47])
        if let png, let path = ProcessInfo.processInfo.environment["MEETING_NOTES_SMOKE_MAP"] {
            try? png.write(to: URL(fileURLWithPath: path))
        }
        report["sessionStoreRoot"] = SessionStore.defaultRoot.path
        report["preferredLanguages"] = Locale.preferredLanguages
        let data = (try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        print(String(decoding: data, as: UTF8.self))
    }

    /// Quick checks of the pure rules behind the player and the header (the package has no test target
    /// for the app): active turn and word by time, speaker segments, talk time, search, day names.
    private static func selfChecks() -> [(name: String, ok: Bool)] {
        func turn(_ speaker: String, _ start: Double, _ end: Double, _ text: String, words: [TranscriptWord]? = nil) -> TranscriptTurn {
            TranscriptTurn(speaker: speaker, start: start, end: end, text: text, channel: .system, words: words)
        }
        let words = [TranscriptWord(text: "hola", start: 10, end: 10.4), TranscriptWord(text: "mundo", start: 10.5, end: 11)]
        let turns = [turn("Yo", 0, 5, "Buenos días"), turn("Persona 1", 10, 12, "hola mundo", words: words),
                     turn("Persona 1", 12.2, 14, "Qué acción tenemos"), turn("Yo", 20, 24, "Listo")]
        var checks: [(String, Bool)] = []
        checks.append(("turn at 11s is the second", TranscriptTimeline.activeTurn(in: turns, at: 11) == 1))
        checks.append(("no turn before the first", TranscriptTimeline.activeTurn(in: turns, at: -1) == nil))
        checks.append(("a long gap has no active turn", TranscriptTimeline.activeTurn(in: turns, at: 17) == nil))
        checks.append(("word at 10.6s is the second", TranscriptTimeline.activeWord(in: turns[1], at: 10.6) == 1))
        checks.append(("turn without words has no word", TranscriptTimeline.activeWord(in: turns[0], at: 1) == nil))
        let segments = TranscriptTimeline.speakerSegments(turns)
        checks.append(("touching turns of one speaker join", segments.count == 3 && segments[1].start == 10 && segments[1].end == 14))
        let shares = TranscriptTimeline.talkTime(turns, speakers: ["Yo", "Persona 1"])
        checks.append(("talk time shares add up to 1", abs(shares.map(\.share).reduce(0, +) - 1) < 0.0001 && shares.first?.speaker == "Yo"))
        checks.append(("search ignores case and accents", TranscriptTimeline.matchingTurns(in: turns, query: "ACCION") == [2]))
        checks.append(("empty search matches nothing", TranscriptTimeline.matchingTurns(in: turns, query: "  ").isEmpty))
        let mermaidMinutes = "## Summary\n\nWe agreed.\n\n## Decisions map\n\n```mermaid\nflowchart LR\n  A --> B\n```"
        let mermaidBlocks = MarkdownBlock.parse(mermaidMinutes)
        let mermaidText: [String] = mermaidBlocks.map {
            switch $0 {
            case .heading(_, let t), .paragraph(let t), .code(let t): return t
            case .listItem(_, let t): return t
            case .table(let rows): return rows.flatMap { $0 }.joined(separator: " ")
            }
        }
        checks.append(("a mermaid fence and its lone heading are not shown",
                       mermaidBlocks.count == 2 && !mermaidText.contains { $0.contains("flowchart") || $0.contains("mermaid") || $0.contains("Decisions map") }))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        checks.append(("today is named Hoy in Spanish", AppLanguage.current != .es || DayGrouping.title(for: now, now: now, calendar: calendar) == "Hoy"))
        let generated = MeetingSession(id: "x", title: "Meeting 2026-12-07 14:57", startedAt: now)
        let typed = MeetingSession(id: "y", title: "Meeting with Ana", startedAt: now)
        checks.append(("a generated title is shown in the app language",
                       AppLanguage.current != .es || generated.displayTitle.hasPrefix("Reunión del ")))
        checks.append(("a typed title is kept", typed.displayTitle == "Meeting with Ana"))
        checks.append(("clock never traps on odd times", clockString(.nan) == "00:00" && clockString(.infinity) == "00:00" && clockString(1e30) == "24:00:00"))
        checks.append(contentsOf: windowAndGuideChecks())
        return checks.map { (name: $0.0, ok: $0.1) }
    }

    /// Window frames (S27, S29) and the getting-started guide (S28).
    private static func windowAndGuideChecks() -> [(String, Bool)] {
        var checks: [(String, Bool)] = []
        let screen = CGRect(x: 0, y: 25, width: 1512, height: 919)
        let saved = CGRect(x: 120, y: 140, width: 900, height: 700)
        checks.append(("no saved window frame fills the screen", WindowFrameRules.frame(saved: nil, screens: [screen], fallback: screen) == screen))
        checks.append(("a saved window frame on a screen is used", WindowFrameRules.frame(saved: saved, screens: [screen], fallback: screen) == saved))
        let gone = CGRect(x: 1600, y: 140, width: 900, height: 700)
        checks.append(("a window left on a disconnected screen fills the screen again", WindowFrameRules.frame(saved: gone, screens: [screen], fallback: screen) == screen))
        checks.append(("a saved window frame survives storage", WindowFrameRules.decode(WindowFrameRules.encode(saved)) == saved))
        checks.append(("an unreadable saved frame is ignored", WindowFrameRules.decode("hola") == nil && WindowFrameRules.decode(nil) == nil))
        let settings = WindowFrameRules.centered(SettingsWindowSize.size, in: screen)
        checks.append(("Settings opens wider and taller than before, centered", settings.width == 780 && settings.height == 900 && abs(settings.midX - screen.midX) <= 1))
        let small = CGRect(x: 0, y: 0, width: 1280, height: 700)
        let capped = WindowFrameRules.centered(SettingsWindowSize.size, in: small)
        checks.append(("Settings never opens taller than the screen", capped.height == 700 && capped.minY >= small.minY))
        let suite = "MeetingNotes.smoke." + UUID().uuidString
        if let defaults = UserDefaults(suiteName: suite) {
            let first = OnboardingState.shouldShowAtLaunch(defaults)
            OnboardingState.markCompleted(defaults)
            checks.append(("the guide opens on the first launch and not after it was seen", first && !OnboardingState.shouldShowAtLaunch(defaults)))
            defaults.removePersistentDomain(forName: suite)
        }
        let steps = OnboardingStep.allCases
        checks.append(("the guide starts with the welcome and ends with the checklist", steps.first == .welcome && steps.last == .done && steps.count == 8))
        let spanish = AppResources.bundle.path(forResource: "es", ofType: "lproj").flatMap(Bundle.init(path:))
        let missing = steps.flatMap(\.textKeys).filter { spanish?.localizedString(forKey: $0, value: "<missing>", table: nil) == "<missing>" }
        checks.append(("every guide step has Spanish text", spanish != nil && missing.isEmpty))
        return checks
    }

    /// Looks where the generated accessor looks inside an .app: Contents/Resources, then next to the binary.
    private static func locateBundle() -> URL? {
        var candidates: [URL] = []
        if let resources = Bundle.main.resourceURL { candidates.append(resources) }
        candidates.append(Bundle.main.bundleURL)
        if let exe = Bundle.main.executableURL { candidates.append(exe.deletingLastPathComponent()) }
        return candidates.map { $0.appendingPathComponent(bundleName) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
