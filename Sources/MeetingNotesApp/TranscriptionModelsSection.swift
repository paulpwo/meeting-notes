// TranscriptionModelsSection.swift
//
// Settings > Transcription model: the two speech recognition models (Nemotron multilingual for
// Spanish, Parakeet v3), each with its state (downloaded and its size on disk, or not), a
// download button with progress and cancel, a delete button behind a confirmation, and the choice
// of which downloaded model is active. The files and the active choice live in MeetingNotesCore
// (AsrModelCatalog), shared with the command line tool.

import MeetingNotesCore
import SwiftUI

/// The state behind the section: statuses from the catalog, running downloads and their progress.
@MainActor
final class TranscriptionModels: ObservableObject {
    @Published private(set) var statuses: [AsrModelStatus] = []
    @Published private(set) var progress: [AsrEngine: Double] = [:]
    @Published var errorMessage: String?

    private let catalog: AsrModelCatalog
    private var downloads: [AsrEngine: Task<Void, Never>] = [:]

    init(catalog: AsrModelCatalog = .shared) {
        self.catalog = catalog
        refresh()
    }

    func refresh() { statuses = catalog.status() }

    var noneDownloaded: Bool { !statuses.contains { $0.isDownloaded } }

    func download(_ engine: AsrEngine) {
        guard downloads[engine] == nil else { return }
        errorMessage = nil
        progress[engine] = 0
        let catalog = self.catalog
        downloads[engine] = Task { [weak self] in
            do {
                try await catalog.download(engine) { fraction in
                    Task { @MainActor [weak self] in
                        if self?.downloads[engine] != nil { self?.progress[engine] = fraction }
                    }
                }
                // The first model downloaded becomes the active one, so processing works right away.
                if catalog.activeEngine() == nil { try? catalog.setActive(engine) }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled {
                    self?.errorMessage = trf("Could not download the model: %@", error.localizedDescription)
                }
            }
            self?.downloads[engine] = nil
            self?.progress[engine] = nil
            self?.refresh()
        }
    }

    func cancelDownload(_ engine: AsrEngine) {
        downloads[engine]?.cancel()
    }

    func delete(_ engine: AsrEngine) {
        do { try catalog.delete(engine) } catch {
            errorMessage = trf("Could not delete the model: %@", error.localizedDescription)
        }
        refresh()
    }

    func activate(_ engine: AsrEngine) {
        do { try catalog.setActive(engine) } catch {
            errorMessage = error.localizedDescription
        }
        refresh()
    }
}

struct TranscriptionModelsSection: View {
    @StateObject private var models = TranscriptionModels()
    @State private var confirmDelete: AsrEngine?

    var body: some View {
        Section {
            ForEach(models.statuses, id: \.engine) { status in
                row(status)
            }
            if models.noneDownloaded {
                Label(tr("Download a model to be able to process meetings."), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let error = models.errorMessage {
                Text(verbatim: error).font(.caption).foregroundStyle(.red)
            }
        } header: {
            Label(tr("Transcription model"), systemImage: "waveform.badge.mic")
        } footer: {
            Text(verbatim: tr("Both models run on this Mac. Audio never leaves your computer."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { models.refresh() }
        .confirmationDialog(tr("Delete this model?"), isPresented: Binding(
            get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }), presenting: confirmDelete) { engine in
            Button(tr("Delete model"), role: .destructive) { models.delete(engine) }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { engine in
            Text(verbatim: trf("%@ will be removed from this Mac. Your meetings are not touched, and you can download it again later.", Self.name(engine)))
        }
    }

    private func row(_ status: AsrModelStatus) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: status.isActive ? "checkmark.circle.fill" : (status.isDownloaded ? "circle" : "arrow.down.circle"))
                .font(.title2)
                .foregroundStyle(status.isActive ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Color.secondary))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: Self.name(status.engine)).font(.body.weight(.semibold))
                    if status.engine == .nemotron {
                        Text(verbatim: tr("Recommended"))
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Theme.accent.opacity(0.16), in: Capsule())
                            .foregroundStyle(Theme.accent)
                    }
                    if status.isActive {
                        Text(verbatim: tr("Active"))
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.green.opacity(0.16), in: Capsule())
                            .foregroundStyle(.green)
                    }
                }
                Text(verbatim: Self.summary(status.engine)).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: status.isDownloaded
                     ? trf("Downloaded · %@ on disk", Self.bytes(status.sizeOnDisk))
                     : trf("Not downloaded · about %@", Self.bytes(status.approximateDownloadBytes)))
                    .font(.caption).foregroundStyle(status.isDownloaded ? Color.green : Color.secondary)
                if let fraction = models.progress[status.engine] {
                    ProgressView(value: fraction).tint(Theme.accent).frame(maxWidth: 260)
                }
            }
            Spacer()
            actions(status)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private func actions(_ status: AsrModelStatus) -> some View {
        if models.progress[status.engine] != nil {
            Button(tr("Cancel")) { models.cancelDownload(status.engine) }
        } else if status.isDownloaded {
            HStack(spacing: 8) {
                if !status.isActive {
                    Button(tr("Use this one")) { models.activate(status.engine) }
                }
                Button(role: .destructive) { confirmDelete = status.engine } label: {
                    Image(systemName: "trash")
                }
                .help(tr("Delete model"))
                .accessibilityLabel(tr("Delete model"))
            }
        } else {
            Button(tr("Download")) { models.download(status.engine) }
        }
    }

    static func name(_ engine: AsrEngine) -> String {
        switch engine {
        case .nemotron: return "Nemotron multilingüe"
        case .parakeet: return "Parakeet v3"
        }
    }

    static func summary(_ engine: AsrEngine) -> String {
        switch engine {
        case .nemotron: return tr("Spanish without English slipping in. A bit slower.")
        case .parakeet: return tr("Faster, but sometimes switches to English in Spanish meetings.")
        }
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}
