// AppModel.swift
//
// The single source of truth the menu bar item, the main window and the settings window share:
// devices and the saved microphone choice, the recording state with live levels, the session list,
// per-session processing progress, the owner's name and the voice print. It owns the core objects
// (store, recorder, processor) and never deletes a session or its audio (S6).

import AppKit
import Foundation
import MeetingNotesCore
import UniformTypeIdentifiers

/// The audio or video file being turned into a session right now.
struct FileImport: Equatable {
    let name: String
    var fraction: Double = 0
}

/// Progress of the voice print enrolment flow in Settings.
enum VoicePrintTask: Equatable {
    case idle, recording, enrolling
    case failed(String)
}

@MainActor
final class AppModel: ObservableObject {
    // MARK: Core objects
    let store: SessionStore
    private let recorder: MeetingRecorder
    private let processor: MeetingProcessor
    private let catalog: AudioDeviceListing
    private let voicePrintStore: VoicePrintStore
    private let defaults = UserDefaults.standard

    // MARK: Devices and settings
    @Published private(set) var devices: [AudioInputDevice] = []
    /// UID of the saved microphone; nil means "System default".
    @Published var selectedMicID: String? {
        didSet {
            defaults.set(selectedMicID, forKey: Keys.micID)
            if let id = selectedMicID, let device = devices.first(where: { $0.id == id }) {
                savedMicName = device.name
                defaults.set(device.name, forKey: Keys.micName)
            }
            // The panel's live meter follows the newly chosen microphone.
            if previewActive { startMicPreview() }
        }
    }
    /// Name remembered for the saved microphone, to show it when it is not connected.
    @Published private(set) var savedMicName: String?
    @Published var captureSystemAudio: Bool { didSet { defaults.set(captureSystemAudio, forKey: Keys.captureSystem) } }
    @Published var ownerName: String { didSet { defaults.set(ownerName, forKey: Keys.ownerName) } }
    /// Interface language (Spanish by default). tr() reads the same key, so views follow at once;
    /// the system menus follow after a restart (see languageNeedsRestart).
    @Published var appLanguage: AppLanguage {
        didSet { defaults.set(appLanguage.rawValue, forKey: AppLanguage.defaultsKey) }
    }
    /// True when the chosen language differs from the one the process started with.
    var languageNeedsRestart: Bool { appLanguage != AppLanguage.launched }

    // MARK: Recording state
    @Published private(set) var isRecording = false
    @Published private(set) var isStopping = false
    @Published private(set) var levels = ChannelLevels(micDBFS: -160, systemDBFS: -160, micSilentSeconds: 0)
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var recorderWarning: String?
    @Published private(set) var fallbackNotice: String?
    @Published var errorMessage: String?
    private var elapsedTask: Task<Void, Never>?

    // MARK: Sessions
    @Published private(set) var sessions: [MeetingSession] = []
    @Published var selectedSessionID: String?
    @Published private(set) var stages: [String: ProcessingStage] = [:]
    @Published private(set) var processingErrors: [String: String] = [:]
    /// Bumped whenever a session's files change, so open views reload them.
    @Published private(set) var contentRevision = 0
    @Published private(set) var generatingMinutes: Set<String> = []
    /// The latest processing run; the next one waits for it (see process).
    private var lastProcessing: Task<Void, Never>?

    // MARK: File import
    @Published private(set) var currentImport: FileImport?
    private var pendingImports: [URL] = []

    // MARK: Voice print
    @Published private(set) var voicePrint: VoicePrint?
    @Published private(set) var voicePrintTask: VoicePrintTask = .idle
    @Published private(set) var voicePrintRemaining = 0
    private var voicePrintJob: Task<Void, Never>?
    static let voicePrintSeconds = 20
    /// Live microphone level shown in the menu panel while not recording.
    @Published private(set) var previewMicDBFS: Float = -160
    /// True while the owner's microphone test runs (the live meter in the panel).
    @Published private(set) var isTestingMic = false
    private let micMonitor = MicLevelMonitor()
    private var previewActive = false
    private var micTestTimeout: Task<Void, Never>?
    /// Bumped on every preview start and stop, so a start that finishes late (after a permission
    /// prompt) can tell it was cancelled meanwhile and switch the microphone back off.
    private var previewGeneration = 0
    /// How long a microphone test keeps the meter live before it stops on its own.
    static let micTestSeconds: UInt64 = 15
    /// Keeps the device list current when a microphone is plugged in or removed.
    private var deviceObserver: AudioDeviceChangeObserver?

    private enum Keys {
        static let micID = "selectedMicID"
        static let micName = "selectedMicName"
        static let captureSystem = "captureSystemAudio"
        static let ownerName = "ownerName"
    }

    init() {
        let store = SessionStore()
        self.store = store
        recorder = MeetingRecorder(store: store)
        processor = MeetingProcessor(store: store)
        catalog = CoreAudioDeviceCatalog()
        voicePrintStore = VoicePrintStore()
        defaults.register(defaults: [Keys.captureSystem: true, Keys.ownerName: "Yo"])
        selectedMicID = defaults.string(forKey: Keys.micID)
        savedMicName = defaults.string(forKey: Keys.micName)
        captureSystemAudio = defaults.bool(forKey: Keys.captureSystem)
        ownerName = defaults.string(forKey: Keys.ownerName) ?? "Yo"
        appLanguage = AppLanguage.current
        refreshDevices()
        deviceObserver = AudioDeviceChangeObserver { [weak self] in
            Task { @MainActor in self?.refreshDevices() }
        }
        refreshSessions()
        voicePrint = voicePrintStore.load()
        selectedSessionID = sessions.first?.id
        AppDelegate.model = self
    }

    // MARK: Devices

    /// Reloads the input device list. Called by the device-change observer (a microphone plugged in
    /// or removed, a new system default), when a picker appears and from the Refresh button.
    func refreshDevices() {
        devices = catalog.inputDevices()
    }

    var systemDefaultDevice: AudioInputDevice? { devices.first(where: { $0.isSystemDefault }) }

    /// True when the saved microphone is no longer connected.
    var savedMicUnavailable: Bool {
        guard let id = selectedMicID else { return false }
        return !devices.contains(where: { $0.id == id })
    }

    /// The microphone UID a recording will use: the saved one if connected, else nil (system default).
    var effectiveMicID: String? { savedMicUnavailable ? nil : selectedMicID }

    // MARK: Recording

    /// Warning shown in the menu: a silent microphone, or anything the recorder reported.
    var visibleWarning: String? {
        if isRecording && levels.micSilentSeconds > 5 {
            return tr("The microphone is delivering silence. Check that the right microphone is selected and not muted.")
        }
        return recorderWarning
    }

    // MARK: Microphone preview

    /// Starts or stops the owner's microphone test: the panel's microphone meter goes live for
    /// micTestSeconds and then stops on its own, so the microphone is never left on unasked.
    func toggleMicTest() {
        if isTestingMic { stopMicPreview(); return }
        guard !isRecording else { return }
        startMicPreview()
        micTestTimeout?.cancel()
        micTestTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.micTestSeconds * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.stopMicPreview()
        }
    }

    /// Starts the live microphone meter. Runs the capture start off the main thread because the
    /// first start may wait for the microphone permission prompt.
    func startMicPreview() {
        guard !isRecording else { return }
        previewActive = true
        isTestingMic = true
        previewGeneration += 1
        let generation = previewGeneration
        let micID = effectiveMicID
        let monitor = micMonitor
        Task.detached { [weak self] in
            do {
                try monitor.start(micDeviceID: micID) { level in
                    Task { @MainActor in
                        guard let self, self.previewActive else { return }
                        self.previewMicDBFS = Self.smoothed(self.previewMicDBFS, level)
                    }
                }
                // The test may have been cancelled while the start waited (permission prompt).
                await MainActor.run {
                    guard let self, self.previewActive, self.previewGeneration == generation else {
                        monitor.stop()
                        return
                    }
                }
            } catch {
                await MainActor.run {
                    self?.stopMicPreview()
                    self?.errorMessage = trf("Could not start the microphone: %@", error.localizedDescription)
                }
            }
        }
    }

    /// Stops the live microphone meter (menu panel closed, or a recording starts).
    func stopMicPreview() {
        micTestTimeout?.cancel()
        micTestTimeout = nil
        isTestingMic = false
        previewActive = false
        previewGeneration += 1
        micMonitor.stop()
        previewMicDBFS = -160
    }

    /// Meter ballistics: rises at once, falls at most 4 dB per update (about 40 dB a second), so a
    /// 100 ms window that happened to receive no buffer does not flash the bar to zero.
    nonisolated static func smoothed(_ previous: Float, _ new: Float) -> Float {
        new >= previous ? new : max(new, previous - 4)
    }

    /// Level the menu meter shows for the microphone: the recording's while recording, else the preview.
    var displayedMicDBFS: Float { isRecording ? levels.micDBFS : previewMicDBFS }

    func startRecording() {
        guard !isRecording, !isStopping, voicePrintTask == .idle || isFailedVoicePrint else { return }
        stopMicPreview()
        refreshDevices()
        errorMessage = nil
        recorderWarning = nil
        fallbackNotice = savedMicUnavailable
            ? trf("The saved microphone (%@) is not connected. Recording with the system default instead.", savedMicName ?? "?")
            : nil
        let options = RecordingOptions(micDeviceID: effectiveMicID, captureSystemAudio: captureSystemAudio)
        do {
            let session = try recorder.start(title: nil, options: options) { [weak self] event in
                Task { @MainActor in self?.handle(event) }
            }
            isRecording = true
            levels = ChannelLevels(micDBFS: -160, systemDBFS: -160, micSilentSeconds: 0)
            startElapsedTimer(from: Date())
            refreshSessions()
            selectedSessionID = session.id
        } catch {
            errorMessage = trf("Could not start recording: %@", error.localizedDescription)
        }
    }

    func stopRecording() {
        guard isRecording, !isStopping else { return }
        isStopping = true
        Task {
            do {
                let session = try await recorder.stop()
                finishRecording()
                refreshSessions()
                selectedSessionID = session.id
                process(session)
            } catch {
                finishRecording()
                refreshSessions()
                errorMessage = trf("Could not stop recording cleanly: %@", error.localizedDescription)
            }
        }
    }

    /// Stops an active recording for app quit and waits for the files to be finalized. The session is
    /// left recorded (processing starts again from the window later); processing in flight is not awaited.
    func stopRecordingForQuit() async {
        guard isRecording else { return }
        _ = try? await recorder.stop()
        finishRecording()
    }

    private func finishRecording() {
        isRecording = false
        isStopping = false
        elapsedTask?.cancel()
        levels = ChannelLevels(micDBFS: -160, systemDBFS: -160, micSilentSeconds: 0)
    }

    private func handle(_ event: RecorderEvent) {
        switch event {
        case .levels(let value):
            levels = ChannelLevels(micDBFS: Self.smoothed(levels.micDBFS, value.micDBFS),
                                   systemDBFS: Self.smoothed(levels.systemDBFS, value.systemDBFS),
                                   micSilentSeconds: value.micSilentSeconds)
        case .warning(let text):
            recorderWarning = text
        case .failed(let text):
            // The recorder has already stopped itself and kept what was captured; only the UI resets.
            finishRecording()
            errorMessage = trf("The recording stopped: %@", text)
            refreshSessions()
        }
    }

    private func startElapsedTimer(from start: Date) {
        elapsedTask?.cancel()
        elapsed = 0
        elapsedTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.elapsed = Date().timeIntervalSince(start)
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    // MARK: Sessions and processing

    func refreshSessions() {
        sessions = store.list().sorted { $0.startedAt > $1.startedAt }
    }

    func session(id: String?) -> MeetingSession? {
        guard let id else { return nil }
        return sessions.first(where: { $0.id == id })
    }

    func canProcess(_ session: MeetingSession) -> Bool {
        stages[session.id] == nil && session.status != .recording
    }

    /// Options for a processing run: the owner's name as label, and the voice print matcher when
    /// a print exists (otherwise every microphone word is the owner's).
    private func processingOptions() -> ProcessingOptions {
        ProcessingOptions(
            labels: SpeakerLabels(owner: ownerName.trimmingCharacters(in: .whitespaces).isEmpty ? "Yo" : ownerName),
            ownerVoice: voicePrint.map { OwnerVoiceMatcher(print: $0) }
        )
    }

    /// Processes (or re-processes) a session. Only derived files are rewritten by the core. Runs go
    /// one at a time: they share the loaded speech model, whose streaming state two runs would mix.
    func process(_ session: MeetingSession) {
        guard canProcess(session) else { return }
        let id = session.id
        let previous = lastProcessing
        stages[id] = stages.isEmpty ? .loading : .queued
        processingErrors[id] = nil
        let options = processingOptions()
        let processor = processor
        lastProcessing = Task {
            await previous?.value
            stages[id] = .loading
            do {
                _ = try await processor.process(session, options: options) { stage in
                    Task { @MainActor [weak self] in
                        if self?.stages[id] != nil { self?.stages[id] = stage }
                    }
                }
            } catch {
                processingErrors[id] = Self.processingMessage(error)
            }
            stages[id] = nil
            refreshSessions()
            contentRevision += 1
        }
    }

    // MARK: File import

    /// Asks for one or more audio or video files and imports them.
    func chooseFilesToImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .audiovisualContent]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = tr("Choose an audio or video file to transcribe it as a new meeting.")
        panel.prompt = tr("Transcribe")
        guard panel.runModal() == .OK else { return }
        importFiles(panel.urls)
    }

    /// Creates one session per file, in order, and processes each. A file that cannot be imported is
    /// reported and does not stop the others.
    func importFiles(_ urls: [URL]) {
        pendingImports += urls
        guard currentImport == nil, let first = pendingImports.first else { return }
        currentImport = FileImport(name: first.lastPathComponent)
        Task {
            var problems: [String] = []
            while !pendingImports.isEmpty {
                let url = pendingImports.removeFirst()
                currentImport = FileImport(name: url.lastPathComponent)
                do {
                    let session = try await MediaImporter.importFile(url, into: store) { fraction in
                        Task { @MainActor [weak self] in self?.currentImport?.fraction = fraction }
                    }
                    refreshSessions()
                    selectedSessionID = session.id
                    process(session)
                } catch {
                    problems.append(Self.importMessage(error))
                }
            }
            currentImport = nil
            if !problems.isEmpty { errorMessage = problems.joined(separator: "\n") }
        }
    }

    func saveTitle(_ title: String, for session: MeetingSession) {
        guard var current = self.session(id: session.id) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Leaving the field with the shown title untouched must not rewrite the session.
        guard !trimmed.isEmpty, trimmed != current.title, trimmed != current.displayTitle else { return }
        current.title = trimmed
        persist(current)
    }

    /// Renames a speaker label ("Persona 1" -> "Santi"). An empty name restores the original label.
    func renameSpeaker(_ label: String, to name: String, in session: MeetingSession) {
        renameSpeakers([label: name], in: session)
    }

    /// Names several speakers at once (by label) and changes the names in transcript.md, the
    /// minutes and the decisions map too. An empty name restores the original label.
    func renameSpeakers(_ names: [String: String], in session: MeetingSession) {
        guard let current = self.session(id: session.id) else { return }
        // A minutes or processing run that ends later would write the old names back.
        if generatingMinutes.contains(session.id) || stages[session.id] != nil {
            errorMessage = tr("Wait until the minutes or the processing finish, then change the names.")
            return
        }
        do {
            try store.renameSpeakers(names, in: current)
        } catch {
            errorMessage = trf("Could not save the new names: %@", error.localizedDescription)
        }
        refreshSessions()
        contentRevision += 1
    }

    private func persist(_ session: MeetingSession) {
        do {
            try store.save(session)
            refreshSessions()
        } catch {
            errorMessage = trf("Could not save the session: %@", error.localizedDescription)
        }
    }

    // MARK: Minutes


    /// Opens a fresh copy of the app and quits this one (after a language change). Quitting goes
    /// through the normal terminate path, which stops an active recording cleanly first.
    func restartApp() {
        let path = Bundle.main.bundlePath
        guard path.hasSuffix(".app") else { return }
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "sleep 1; /usr/bin/open -n \"$0\"", path]
        try? relaunch.run()
        NSApp.terminate(nil)
    }

    /// Writes minutes.md and insights.json (the decisions map) for a session. Only called after the
    /// owner confirmed: it sends the transcript text to the engine chosen in Settings > Minutes.
    func generateMinutes(for session: MeetingSession) {
        guard !generatingMinutes.contains(session.id), let transcript = store.transcript(for: session) else { return }
        let generator: any MinutesTextGenerating
        do {
            generator = try MinutesEngineFactory.generator(for: MinutesEngineModel.shared.settings, ownerLabel: ownerName)
        } catch {
            errorMessage = trf("Could not generate the minutes: %@", error.localizedDescription)
            return
        }
        generatingMinutes.insert(session.id)
        let url = store.folder(for: session).appendingPathComponent(SessionFiles.minutes)
        Task {
            do {
                let result = try await generator.minutesWithInsights(for: transcript, session: session)
                // The generator writes minutes.md itself; this only covers a generator that did not.
                if !FileManager.default.fileExists(atPath: url.path) {
                    try result.markdown.write(to: url, atomically: true, encoding: .utf8)
                }
            } catch {
                errorMessage = trf("Could not generate the minutes: %@", error.localizedDescription)
            }
            generatingMinutes.remove(session.id)
            contentRevision += 1
        }
    }

    func reveal(_ session: MeetingSession) {
        NSWorkspace.shared.activateFileViewerSelecting([store.folder(for: session)])
    }

    func openTranscriptFile(_ session: MeetingSession) {
        let url = store.folder(for: session).appendingPathComponent(SessionFiles.transcriptMarkdown)
        if FileManager.default.fileExists(atPath: url.path) { NSWorkspace.shared.open(url) }
    }

    func transcriptFileExists(_ session: MeetingSession) -> Bool {
        FileManager.default.fileExists(atPath: store.folder(for: session).appendingPathComponent(SessionFiles.transcriptMarkdown).path)
    }

    // MARK: Voice print

    private var isFailedVoicePrint: Bool {
        if case .failed = voicePrintTask { return true }
        return false
    }

    /// Records about 20 s from the selected microphone only, into a scratch store under the
    /// caches folder (never the meetings store), enrolls and saves the print, then removes the scratch.
    func recordVoicePrint() {
        guard !isRecording, !isStopping, voicePrintTask == .idle || isFailedVoicePrint else { return }
        refreshDevices()
        let scratchRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MeetingNotes/VoicePrint-\(UUID().uuidString)", isDirectory: true)
        let scratchStore = SessionStore(root: scratchRoot)
        let scratchRecorder = MeetingRecorder(store: scratchStore)
        let micID = effectiveMicID
        voicePrintTask = .recording
        voicePrintRemaining = Self.voicePrintSeconds
        voicePrintJob = Task {
            do {
                _ = try scratchRecorder.start(title: "voice print",
                                              options: RecordingOptions(micDeviceID: micID, captureSystemAudio: false),
                                              onEvent: { _ in })
                for remaining in stride(from: Self.voicePrintSeconds, through: 1, by: -1) {
                    voicePrintRemaining = remaining
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                }
                let recorded = try await scratchRecorder.stop()
                voicePrintTask = .enrolling
                let audio = scratchStore.folder(for: recorded).appendingPathComponent(SessionFiles.mic)
                let print = try await VoicePrintEnroller().enroll(audioURL: audio)
                try voicePrintStore.save(print)
                voicePrint = print
                voicePrintTask = .idle
            } catch is CancellationError {
                if scratchRecorder.isRecording { _ = try? await scratchRecorder.stop() }
                voicePrintTask = .idle
            } catch {
                if scratchRecorder.isRecording { _ = try? await scratchRecorder.stop() }
                voicePrintTask = .failed(trf("The voice print could not be created: %@", error.localizedDescription))
            }
            // Only the scratch folder this method created is removed.
            try? FileManager.default.removeItem(at: scratchRoot)
        }
    }

    func cancelVoicePrint() {
        voicePrintJob?.cancel()
    }

    /// Removes only the voice print file. Meetings are untouched.
    func removeVoicePrint() {
        do {
            try voicePrintStore.clear()
            voicePrint = nil
        } catch {
            errorMessage = trf("Could not remove the voice print: %@", error.localizedDescription)
        }
    }
}

extension AppModel {
    /// The import error the owner reads.
    static func importMessage(_ error: Error) -> String {
        switch error as? MediaImportError {
        case .unreadable(let name)?: return trf("%@ could not be read. Use MP3, WAV, M4A, MP4 or MOV.", name)
        case .noAudio(let name)?: return trf("%@ has no audio to transcribe.", name)
        case nil: return trf("Could not import the file: %@", error.localizedDescription)
        }
    }

    /// The processing error the owner reads: a missing or busy model points to Settings.
    static func processingMessage(_ error: Error) -> String {
        switch error as? MeetingNotesError {
        case .noModelDownloaded?: return tr("No transcription model is downloaded. Download one in Settings > Transcription model.")
        case .modelInUse?: return tr("The transcription model is busy. Try again when the current processing finishes.")
        default: return error.localizedDescription
        }
    }
}
