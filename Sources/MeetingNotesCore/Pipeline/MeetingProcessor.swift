// MeetingProcessor.swift
//
// Turns a recorded session into a transcript, fully on this Mac. It reproduces the quality spike
// (process.sh + tools/merge.py):
//  1. When the system channel carries sound (mean above -60 dBFS), the microphone is cleaned of the
//     call's echo with LocalVQE, using the system channel (shifted by micStartOffset so both start
//     together) as the reference, followed by a noise gate; the result is mic.clean.wav. If the
//     enhancement fails the raw microphone is used.
//  2. The active speech engine (AsrModelCatalog: Nemotron multilingual with es-ES by default, or Parakeet
//     TDT v3) transcribes both channels with word timings. When it cannot load and the other engine is
//     downloaded, that one runs instead; with no engine downloaded processing fails with a clear error.
//  3. Diarization (SpeakerDiarizer.shared) of the system channel, or of the microphone in room mode
//     (silent system channel) and, with an owner voice print, in call mode too.
//  4. TranscriptMerger labels and merges the words; transcript.json and transcript.md are written.
// After a stored session is processed, playback.m4a is prepared too (PlaybackAudio; best effort).
// Processing again overwrites only derived files (mic.clean.wav, transcript.*, playback.m4a); recordings are
// never touched. Loaded models are kept between calls.

import FluidAudio
import Foundation

public final class MeetingProcessor: @unchecked Sendable {
    private let store: SessionStore
    private let catalog: AsrModelCatalog
    private let models: ModelCache

    /// A channel below this mean level is treated as silent.
    public static let silentSystemDBFS: Float = -60

    public init(store: SessionStore, catalog: AsrModelCatalog = .shared) {
        self.store = store
        self.catalog = catalog
        self.models = ModelCache(catalog: catalog)
    }

    /// Processes a stored session and updates its status (processing, then processed or failed).
    public func process(_ session: MeetingSession, options: ProcessingOptions,
                        progress: @escaping @Sendable (ProcessingStage) -> Void) async throws -> Transcript {
        try saveStatus(.processing, error: nil, for: session)
        do {
            let transcript = try await process(folder: store.folder(for: session),
                                               offsets: ChannelOffsets(micStartOffset: session.micStartOffset),
                                               micStartOffset: session.micStartOffset,
                                               session: session, options: options, progress: progress)
            // Reload so a title or speaker rename made during the run survives; only the status changes.
            try saveStatus(.processed, error: nil, for: session)
            // Get the listening file ready. It is a convenience: a failure here never fails processing.
            _ = try? await PlaybackAudio.ensure(for: session, store: store)
            return transcript
        } catch {
            try? saveStatus(.failed, error: error.localizedDescription, for: session)
            throw error
        }
    }

    /// Saves a status change on the stored session, so edits made meanwhile (title, speaker names)
    /// are kept: only status and errorMessage change. Falls back to the given snapshot when not stored.
    func saveStatus(_ status: SessionStatus, error: String?, for snapshot: MeetingSession) throws {
        var latest = (try? store.load(id: snapshot.id)) ?? snapshot
        latest.status = status
        latest.errorMessage = error
        try store.save(latest)
    }

    /// Processes any folder holding mic.wav (and optionally system.wav); writes transcript.json,
    /// transcript.md and mic.clean.wav into it. Used by the CLI for spike-style folders.
    public func process(folder: URL, micStartOffset: Double, session: MeetingSession, options: ProcessingOptions,
                        progress: @escaping @Sendable (ProcessingStage) -> Void) async throws -> Transcript {
        try await process(folder: folder, offsets: ChannelOffsets(micStartOffset: micStartOffset),
                          micStartOffset: micStartOffset, session: session, options: options, progress: progress)
    }

    private func process(folder: URL, offsets: ChannelOffsets, micStartOffset: Double, session: MeetingSession,
                         options: ProcessingOptions, progress: @Sendable (ProcessingStage) -> Void) async throws -> Transcript {
        progress(.loading)
        // Fail early, before any heavy work, when no model is available; keep the engines in use so
        // deleting one is refused until this job ends.
        let plan = try catalog.plan(override: options.asrEngine)
        let endUse = catalog.beginUse([plan.primary] + (plan.fallback.map { [$0] } ?? []))
        defer { endUse() }
        let engine = try await models.prepare(plan)
        let micURL = folder.appendingPathComponent(SessionFiles.mic)
        let systemURL = folder.appendingPathComponent(SessionFiles.system)
        var micSamples = try AudioIO.load16kMono(micURL)
        let hasSystemFile = FileManager.default.fileExists(atPath: systemURL.path)
        let systemSamples = hasSystemFile ? try AudioIO.load16kMono(systemURL) : []
        let callMode = hasSystemFile && AudioIO.meanDBFS(systemSamples) > Self.silentSystemDBFS

        if callMode {
            progress(.removingEcho)
            do {
                let reference = Self.alignedReference(system: systemSamples, micStartOffset: micStartOffset, length: micSamples.count)
                let enhanced = try await models.enhance(mic: micSamples, reference: reference)
                let cleanURL = folder.appendingPathComponent(SessionFiles.micClean)
                try AudioIO.writeWav16kMono(NoiseGate.apply(enhanced), to: cleanURL)
                // Transcribe what was written, like the spike, so the 16-bit rounding is the same.
                micSamples = try AudioIO.load16kMono(cleanURL)
            } catch {
                // Echo removal is an improvement, not a requirement: continue with the raw microphone.
            }
        }

        progress(.transcribingMic)
        // After the gate the muted stretches are exact zeros; Parakeet can still hallucinate words over
        // them (seen on the eco-sintetico spike session), and a word over pure silence cannot be speech.
        let micWords = Self.removingWordsOverDigitalSilence(try await models.words(micSamples, engine: engine), samples: micSamples)
        var systemWords: [TimedWord] = []
        if callMode {
            progress(.transcribingSystem)
            systemWords = try await models.words(systemSamples, engine: engine)
        }

        var systemSegments: [SpeakerSegment]?
        var micSegments: [SpeakerSegment]?
        if callMode {
            progress(.diarizingSystem)
            systemSegments = try await Self.diarize(systemSamples)
            if options.ownerVoice != nil {
                progress(.diarizingMic)
                micSegments = try await Self.diarize(micSamples)
            }
        } else {
            progress(.diarizingMic)
            micSegments = try await Self.diarize(micSamples)
        }

        progress(.merging)
        var transcript = TranscriptMerger.merge(micWords: micWords, micSegments: micSegments,
                                                systemWords: systemWords, systemSegments: systemSegments,
                                                offsets: offsets, room: !callMode, options: options)
        transcript.asrEngine = engine.rawValue
        let json = JSONEncoder()
        json.outputFormatting = [.prettyPrinted, .sortedKeys]
        try json.encode(transcript).write(to: folder.appendingPathComponent(SessionFiles.transcriptJSON), options: .atomic)
        // Names may have been edited during the run: render with the stored session, not the snapshot.
        let latest = (try? store.load(id: session.id)) ?? session
        try MarkdownExporter.transcriptMarkdown(transcript, session: latest)
            .write(to: folder.appendingPathComponent(SessionFiles.transcriptMarkdown), atomically: true, encoding: .utf8)
        progress(.done)
        return transcript
    }

    /// Diarization through the shared diarizer; a recording without speech has no segments (the
    /// diarizer throws noSpeechDetected for it) instead of failing the whole session.
    private static func diarize(_ samples: [Float]) async throws -> [SpeakerSegment] {
        do {
            return try await SpeakerDiarizer.shared.segments(samples: samples)
        } catch OfflineDiarizationError.noSpeechDetected {
            return []
        }
    }

    /// Drops words whose whole time span lies over exact-zero samples (muted by the gate or never
    /// recorded). Words that touch any non-zero sample are kept.
    static func removingWordsOverDigitalSilence(_ words: [TimedWord], samples: [Float]) -> [TimedWord] {
        let rate = Double(AudioIO.sampleRate)
        return words.filter { w in
            let lo = max(0, Int(w.start * rate))
            let hi = min(samples.count, max(lo + 1, Int((w.end * rate).rounded(.up))))
            guard lo < hi else { return true }
            return samples[lo..<hi].contains { $0 != 0 }
        }
    }

    /// The system channel moved onto the microphone's clock: dropped from its start when the mic
    /// began later, padded with silence when the mic began first; trimmed or padded to `length`.
    static func alignedReference(system: [Float], micStartOffset: Double, length: Int) -> [Float] {
        let shift = Int((micStartOffset * Double(AudioIO.sampleRate)).rounded())
        var reference: [Float]
        if shift >= 0 {
            reference = shift < system.count ? Array(system[shift...]) : []
        } else {
            reference = [Float](repeating: 0, count: -shift) + system
        }
        if reference.count < length { reference += [Float](repeating: 0, count: length - reference.count) }
        else if reference.count > length { reference.removeLast(reference.count - length) }
        return reference
    }
}

/// Loaded models, kept for the life of the processor: loading takes seconds.
private actor ModelCache {
    private let catalog: AsrModelCatalog
    private var parakeet: AsrModels?
    private var nemotron: StreamingNemotronMultilingualAsrManager?
    private var echo: LocalVqeManager?

    /// Seconds of silence put before each channel for Nemotron; word times are shifted back by it.
    /// Streaming recognizers can lose the first word when speech starts at sample zero.
    static let nemotronLeadingPad = 1.0
    /// Audio is fed to the streaming recognizer in blocks of this many seconds.
    private static let blockSeconds = 60

    init(catalog: AsrModelCatalog) { self.catalog = catalog }

    func enhance(mic: [Float], reference: [Float]) async throws -> [Float] {
        if echo == nil {
            echo = try await LocalVqeManager(config: LocalVqeConfig(variant: .v13, chunk: .batch256ms, computeUnits: .cpuOnly))
        }
        return try await echo!.process(mic: mic, reference: reference)
    }

    /// Loads the plan's engine; when it cannot load and a fallback is downloaded, loads that one.
    /// Returns the engine that will transcribe.
    func prepare(_ plan: AsrEnginePlan) async throws -> AsrEngine {
        do {
            try await load(plan.primary)
            return plan.primary
        } catch {
            guard let fallback = plan.fallback else {
                throw MeetingNotesError.processingFailed("Could not load \(plan.primary.displayName): \(error.localizedDescription)")
            }
            do {
                try await load(fallback)
                return fallback
            } catch {
                throw MeetingNotesError.processingFailed("Could not load \(fallback.displayName): \(error.localizedDescription)")
            }
        }
    }

    private func load(_ engine: AsrEngine) async throws {
        switch engine {
        case .parakeet:
            if parakeet == nil { parakeet = try await AsrModels.downloadAndLoad(to: catalog.folder(for: .parakeet), version: .v3) }
        case .nemotron:
            if nemotron == nil {
                let manager = StreamingNemotronMultilingualAsrManager()
                try await manager.loadModels(from: catalog.nemotronVariantDirectory())
                await manager.setLanguage(AsrModelCatalog.nemotronLanguage)
                nemotron = manager
            }
        }
    }

    /// Word timings of 16 kHz mono samples; none for audio too short to decode.
    func words(_ samples: [Float], engine: AsrEngine) async throws -> [TimedWord] {
        guard samples.count >= AudioIO.sampleRate / 2 else { return [] }
        switch engine {
        case .parakeet: return try await parakeetWords(samples)
        case .nemotron: return try await nemotronWords(samples)
        }
    }

    private func parakeetWords(_ samples: [Float]) async throws -> [TimedWord] {
        // A manager drops its model references after a transcription, so each call loads them again
        // (a handful of references, not a reload from disk).
        let manager = AsrManager(config: .default)
        try await manager.loadModels(parakeet!)
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(samples, decoderState: &state)
        return AsrWordMerge.words(from: (result.tokenTimings ?? []).map(Self.token))
    }

    /// Streams the whole channel through Nemotron (state reset before and after, so channels and
    /// sessions never share context) and converts token times, in seconds on the channel timeline.
    private func nemotronWords(_ samples: [Float]) async throws -> [TimedWord] {
        let manager = nemotron!
        let pad = Self.nemotronLeadingPad
        let padded = [Float](repeating: 0, count: Int(pad * Double(AudioIO.sampleRate))) + samples
        await manager.reset()
        do {
            let block = Self.blockSeconds * AudioIO.sampleRate
            var offset = 0
            while offset < padded.count {
                try Task.checkCancellation()
                let end = min(padded.count, offset + block)
                _ = try await manager.process(samples: Array(padded[offset..<end]))
                offset = end
            }
            let result = try await manager.finishWithTokenTimings()
            await manager.reset()
            return AsrWordMerge.words(from: result.timings.map(Self.token), shift: pad)
        } catch {
            await manager.reset()
            throw error
        }
    }

    private static func token(_ t: TokenTiming) -> AsrToken { AsrToken(text: t.token, start: t.startTime, end: t.endTime) }
}
