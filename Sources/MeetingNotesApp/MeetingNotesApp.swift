// MeetingNotesApp.swift
//
// Entry point. A custom @main so the app can answer "--smoke-test" (one JSON line, no UI, no
// permission prompt) before SwiftUI starts; every other launch starts the SwiftUI app: a menu
// bar item, the main window, the getting-started guide and the settings window, all sharing one
// AppModel.

import MeetingNotesCore
import SwiftUI

@main
enum MeetingNotesLauncher {
    static func main() {
        if CommandLine.arguments.contains("--smoke-test") {
            SmokeTest.run()
            exit(0)
        }
        // Before SwiftUI starts: make the system menus follow the chosen interface language.
        AppLanguage.applyAtLaunch()
        MeetingNotesApp.main()
    }
}

/// Gives Quit (and logout) a chance to stop an active recording cleanly before the process ends.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set by the app once the model exists.
    @MainActor static var model: AppModel?

    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = Self.model, model.isRecording else { return .terminateNow }
        Task { @MainActor in
            await model.stopRecordingForQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

struct MeetingNotesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()
    @StateObject private var updater = AppUpdater.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(model: model)
                .environment(\.locale, model.appLanguage.locale)
                .id(model.appLanguage)
        } label: {
            Image(systemName: model.isRecording ? "record.circle.fill" : "waveform.circle")
        }
        .menuBarExtraStyle(.window)

        Window(tr("Meeting Notes"), id: "main") {
            MainWindowView(model: model)
                .environment(\.locale, model.appLanguage.locale)
                .id(model.appLanguage)
        }
        .defaultSize(width: 1100, height: 780)
        .commands {
            CommandGroup(after: .appInfo) { CheckForUpdatesCommand(updater: updater) }
            // "Guía de inicio…" right above Settings (S28).
            CommandGroup(before: .appSettings) { OnboardingCommand() }
        }

        // The getting-started guide: opens by itself on the first launch and from the app menu.
        Window(tr("Getting started"), id: OnboardingWindow.id) {
            OnboardingView(model: model)
                .environment(\.locale, model.appLanguage.locale)
                .id(model.appLanguage)
        }
        .defaultSize(width: 1200, height: 820)
        .commandsRemoved()

        Settings {
            SettingsView(model: model)
                .environment(\.locale, model.appLanguage.locale)
                .id(model.appLanguage)
        }
        // Settings can be resized (S27); SettingsView sets its sizes.
        .windowResizability(.contentMinSize)
    }
}
