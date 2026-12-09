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
    private let probe = LaunchProbe()
    private var observation: AnyCancellable?

    @Published private(set) var canCheck = false
    @Published var automaticChecks: Bool {
        didSet { controller.updater.automaticallyChecksForUpdates = automaticChecks }
    }

    /// False when running outside a packaged .app (swift run): there is no bundle to replace.
    let isAvailable: Bool

    private init() {
        isAvailable = Bundle.main.bundleURL.pathExtension == "app"
        controller = SPUStandardUpdaterController(startingUpdater: isAvailable, updaterDelegate: probe, userDriverDelegate: nil)
        automaticChecks = controller.updater.automaticallyChecksForUpdates
        observation = controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in self?.canCheck = value }
        // Sparkle shows an update it finds on its own only in the first 3 seconds after launch or
        // when the app becomes active again, so a found update often stayed hidden while the
        // owner used the app. At every launch the app asks quietly (skipped versions stay
        // skipped) and, when there is a newer version, opens the same prompt as the menu item.
        if isAvailable {
            probe.onFound = { [weak self] in self?.showFoundUpdate() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.automaticChecks, self.controller.updater.canCheckForUpdates else { return }
                self.probe.isProbing = true
                self.controller.updater.checkForUpdateInformation()
            }
        }
    }

    /// Opens the update prompt once the quiet launch check has finished.
    private func showFoundUpdate(attempt: Int = 0) {
        if controller.updater.canCheckForUpdates {
            controller.checkForUpdates(nil)
        } else if attempt < 20 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.showFoundUpdate(attempt: attempt + 1) }
        }
    }

    func checkForUpdates() { controller.checkForUpdates(nil) }

    var lastCheck: Date? { controller.updater.lastUpdateCheckDate }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }
}

/// Learns whether the quiet launch check found a newer version.
private final class LaunchProbe: NSObject, SPUUpdaterDelegate {
    var isProbing = false
    var onFound: (@MainActor () -> Void)?

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        guard isProbing else { return }
        isProbing = false
        let found = onFound
        DispatchQueue.main.async { MainActor.assumeIsolated { found?() } }
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) { isProbing = false }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) { isProbing = false }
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
