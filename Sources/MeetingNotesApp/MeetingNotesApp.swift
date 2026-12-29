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

/// "Importar audio o video…" (⌘O) in the File menu.
private struct ImportCommand: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(tr("Import audio or video…")) {
            openWindow(id: "main")
            model.chooseFilesToImport()
        }
        .keyboardShortcut("o")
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
                // The menu bar icon is the one view every launch draws (a fresh install opens no
                // window), so it is what opens the guide the first time (S28).
                .opensGuideOnFirstLaunch()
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
            // "Guía de inicio…" (S28), then "Ajustes…" (⌘,), which opens the resizable Settings
            // window below (S27).
            CommandGroup(replacing: .appSettings) {
                OnboardingCommand()
                SettingsCommand()
            }
            CommandGroup(replacing: .newItem) { ImportCommand(model: model) }
        }

        // The getting-started guide: opens by itself on the first launch and from the app menu.
        Window(tr("Getting started"), id: OnboardingWindow.id) {
            OnboardingView(model: model)
                .environment(\.locale, model.appLanguage.locale)
                .id(model.appLanguage)
        }
        .defaultSize(width: OnboardingWindow.size.width, height: OnboardingWindow.size.height)
        .commandsRemoved()

        // Settings: a regular window so it can be resized (S27); SettingsView sets its sizes.
        Window(tr("Meeting Notes Settings"), id: SettingsWindow.id) {
            SettingsView(model: model)
                .environment(\.locale, model.appLanguage.locale)
                .id(model.appLanguage)
        }
        .defaultSize(width: SettingsWindow.size.width, height: SettingsWindow.size.height)
        .windowResizability(.contentMinSize)
        .commandsRemoved()
    }
}
