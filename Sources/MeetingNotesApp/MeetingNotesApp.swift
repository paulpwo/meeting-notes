// MeetingNotesApp.swift
//
// Entry point. A custom @main so the app can answer "--smoke-test" (one JSON line, no UI, no
// permission prompt) before SwiftUI starts; every other launch starts the SwiftUI app: a menu
// bar item, the main window and the settings window, all sharing one AppModel.

import MeetingNotesCore
import SwiftUI

@main
enum MeetingNotesLauncher {
    static func main() {
        if CommandLine.arguments.contains("--smoke-test") {
            SmokeTest.run()
            exit(0)
        }
        MeetingNotesApp.main()
    }
}

struct MeetingNotesApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(model: model)
        } label: {
            Image(systemName: model.isRecording ? "record.circle.fill" : "waveform.circle")
        }
        .menuBarExtraStyle(.window)

        Window(tr("Meeting Notes"), id: "main") {
            MainWindowView(model: model)
        }

        Settings {
            SettingsView(model: model)
        }
    }
}
