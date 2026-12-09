// Updater.swift
//
// In-app updates with Sparkle, like NatiDB: at every launch and then every hour (switchable in
// Settings) the app reads the appcast the release pipeline publishes next to every GitHub release
// (releases/latest/download/appcast.xml). When a newer version exists, Sparkle shows its prompt
// with the release notes and Install / Skip this version / Remind me later; it downloads the zip,
// checks its EdDSA signature against SUPublicEDKey in Info.plist, replaces the app and relaunches.
// "Buscar actualizaciones…" in the app menu and in Settings checks on demand.

import Combine
import Sparkle
import SwiftUI

@MainActor
final class AppUpdater: ObservableObject {
    static let shared = AppUpdater()

    private let controller: SPUStandardUpdaterController
    private var observation: AnyCancellable?

    @Published private(set) var canCheck = false
    @Published var automaticChecks: Bool {
        didSet { controller.updater.automaticallyChecksForUpdates = automaticChecks }
    }

    /// False when running outside a packaged .app (swift run): there is no bundle to replace.
    let isAvailable: Bool

    private init() {
        isAvailable = Bundle.main.bundleURL.pathExtension == "app"
        controller = SPUStandardUpdaterController(startingUpdater: isAvailable, updaterDelegate: nil, userDriverDelegate: nil)
        automaticChecks = controller.updater.automaticallyChecksForUpdates
        observation = controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in self?.canCheck = value }
        // Sparkle's own schedule skips a launch that comes soon after the last check, so a new
        // version would only show up hours later. Check once at every launch too; the prompt only
        // appears when there is something newer.
        if isAvailable {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, self.automaticChecks, self.controller.updater.canCheckForUpdates else { return }
                self.controller.updater.checkForUpdatesInBackground()
            }
        }
    }

    func checkForUpdates() { controller.checkForUpdates(nil) }

    var lastCheck: Date? { controller.updater.lastUpdateCheckDate }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }
}

/// "Buscar actualizaciones…" for the app menu.
struct CheckForUpdatesCommand: View {
    @ObservedObject var updater: AppUpdater

    var body: some View {
        Button(tr("Check for updates…")) { updater.checkForUpdates() }
            .disabled(!updater.canCheck)
    }
}

/// Settings > Updates: current version, the automatic check switch and a check-now button.
struct UpdatesSection: View {
    @ObservedObject var updater: AppUpdater = .shared

    var body: some View {
        Section {
            LabeledContent(tr("Installed version"), value: AppUpdater.currentVersion)
            Toggle(tr("Check for updates automatically"), isOn: $updater.automaticChecks)
                .disabled(!updater.isAvailable)
            HStack {
                Button(tr("Check now")) { updater.checkForUpdates() }
                    .disabled(!updater.canCheck)
                Spacer()
                if let last = updater.lastCheck {
                    Text(verbatim: trf("Last checked %@", last.formatted(.relative(presentation: .named))))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Label(tr("Updates"), systemImage: "arrow.down.app")
        } footer: {
            Text(verbatim: tr("New versions come from the GitHub releases and are verified with a signature before they are installed."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
