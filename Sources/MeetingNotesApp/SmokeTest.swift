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
    private static let sampleKeys = ["Record", "Open Meeting Notes", "Record system audio"]

    static func run() {
        var report: [String: Any] = [:]
        let found = locateBundle()
        report["resourceBundleFound"] = found != nil
        report["resourceBundlePath"] = found?.path ?? ""
        if found != nil {
            // Same bundle the app uses for its interface text.
            let bundle = Bundle.module
            func value(_ key: String, language: String) -> String {
                guard let path = bundle.path(forResource: language, ofType: "lproj"), let sub = Bundle(path: path) else { return "" }
                return sub.localizedString(forKey: key, value: "<missing>", table: nil)
            }
            report["strings"] = sampleKeys.map { ["key": $0, "en": value($0, language: "en"), "es": value($0, language: "es"), "current": tr($0)] }
        } else {
            report["strings"] = [Any]()
        }
        report["inputDevices"] = CoreAudioDeviceCatalog().inputDevices().count
        report["sessionStoreRoot"] = SessionStore.defaultRoot.path
        report["preferredLanguages"] = Locale.preferredLanguages
        let data = (try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        print(String(decoding: data, as: UTF8.self))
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
