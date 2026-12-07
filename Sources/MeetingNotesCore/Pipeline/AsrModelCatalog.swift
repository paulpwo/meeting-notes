// AsrModelCatalog.swift
//
// The speech recognition models the app can use, which of them are on disk, which one is active and
// how to download or delete them. Two engines exist:
//  - nemotron: Nemotron Streaming Multilingual 0.6b with the Spanish hint es-ES (latin ship, 2240 ms
//    chunks). It keeps a Spanish meeting in Spanish; this is the default.
//  - parakeet: Parakeet TDT v3, kept as an alternative and as the automatic fallback.
// Models live in FluidAudio's own cache (Application Support/FluidAudio/Models/<folder>), shared with
// any other FluidAudio user. Deleting an engine removes only that engine's folder.
// The active engine is stored in settings.json (Application Support/MeetingNotes), read by the app and
// the CLI. Only a downloaded engine can be active.

import FluidAudio
import Foundation

public enum AsrEngine: String, Codable, CaseIterable, Sendable {
    case nemotron
    case parakeet

    public var displayName: String {
        switch self {
        case .nemotron: return "Nemotron Streaming Multilingual 0.6b (es-ES)"
        case .parakeet: return "Parakeet TDT v3"
        }
    }

    /// Approximate download size in bytes (what the user is about to fetch).
    public var approximateDownloadBytes: Int64 {
        switch self {
        case .nemotron: return 589_000_000
        case .parakeet: return 470_000_000
        }
    }

    /// Folder name inside the FluidAudio models directory. Matches FluidAudio's cache layout.
    public var folderName: String {
        switch self {
        case .nemotron: return "nemotron-multilingual"
        case .parakeet: return "parakeet-tdt-0.6b-v3"
        }
    }

    var other: AsrEngine { self == .nemotron ? .parakeet : .nemotron }
}

/// One engine as the Settings screen shows it.
public struct AsrModelStatus: Sendable, Equatable {
    public var engine: AsrEngine
    public var displayName: String
    public var approximateDownloadBytes: Int64
    public var isDownloaded: Bool
    /// Bytes the engine's folder takes on disk (0 when not downloaded).
    public var sizeOnDisk: Int64
    public var isActive: Bool
}

/// Which engine runs a job and which one stands in when the first cannot load.
public struct AsrEnginePlan: Sendable, Equatable {
    public var primary: AsrEngine
    /// The other engine, only when it is downloaded.
    public var fallback: AsrEngine?
}

public final class AsrModelCatalog: @unchecked Sendable {
    public static let shared = AsrModelCatalog()

    public static var defaultModelsDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FluidAudio/Models", isDirectory: true)
    }

    public static var defaultSettingsURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MeetingNotes/settings.json")
    }

    /// Language hint and chunk tier of the Nemotron build the app uses.
    static let nemotronLanguage = "es-ES"
    static let nemotronChunkMs = 2240
    private static let settingsKey = "activeAsrEngine"

    public let modelsDirectory: URL
    public let settingsURL: URL
    private let lock = NSLock()
    private var inUse: [AsrEngine: Int] = [:]

    public init(modelsDirectory: URL = AsrModelCatalog.defaultModelsDirectory,
                settingsURL: URL = AsrModelCatalog.defaultSettingsURL) {
        self.modelsDirectory = modelsDirectory
        self.settingsURL = settingsURL
    }

    // MARK: Folders and state on disk

    public func folder(for engine: AsrEngine) -> URL {
        modelsDirectory.appendingPathComponent(engine.folderName, isDirectory: true)
    }

    /// The directory the Nemotron models load from.
    func nemotronVariantDirectory() -> URL {
        folder(for: .nemotron).appendingPathComponent("latin/\(Self.nemotronChunkMs)ms", isDirectory: true)
    }

    /// True when every file needed to load the engine is present and no interrupted download remains.
    public func isDownloaded(_ engine: AsrEngine) -> Bool {
        let fm = FileManager.default
        func has(_ dir: URL, _ names: [String]) -> Bool {
            names.allSatisfy { name in
                var isDir: ObjCBool = false
                let url = dir.appendingPathComponent(name)
                guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return false }
                // A compiled model is a folder that holds coremldata.bin; a file must not be empty.
                if name.hasSuffix(".mlmodelc") {
                    return isDir.boolValue && fm.fileExists(atPath: url.appendingPathComponent("coremldata.bin").path)
                }
                return ((try? fm.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0) > 0
            }
        }
        switch engine {
        case .nemotron:
            let dir = nemotronVariantDirectory()
            let hasEncoder = has(dir, ["encoder_v2.mlmodelc"]) || has(dir, ["encoder.mlmodelc"])
            let hasDecode = has(dir, ["decoder_joint.mlmodelc"]) || has(dir, ["decoder.mlmodelc", "joint.mlmodelc"])
            return hasEncoder && hasDecode && has(dir, ["preprocessor.mlmodelc", "metadata.json", "tokenizer.json"])
                && !containsPartial(folder(for: engine))
        case .parakeet:
            let dir = folder(for: engine)
            return has(dir, ["Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc",
                             "JointDecisionv3.mlmodelc", "parakeet_v3_vocab.json"])
                && !containsPartial(dir)
        }
    }

    private func containsPartial(_ dir: URL) -> Bool {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { return false }
        for case let url as URL in e where url.pathExtension == "partial" { return true }
        return false
    }

    /// Bytes the engine's folder takes on disk; 0 when the folder does not exist.
    public func sizeOnDisk(_ engine: AsrEngine) -> Int64 {
        guard let e = FileManager.default.enumerator(at: folder(for: engine),
                                                     includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
        }
        return total
    }

    // MARK: Active engine

    /// The engine jobs use: the stored choice when it is downloaded, else a downloaded engine
    /// (Nemotron first), else nil.
    public func activeEngine() -> AsrEngine? {
        if let stored = storedEngine(), isDownloaded(stored) { return stored }
        return AsrEngine.allCases.first(where: isDownloaded)
    }

    /// Makes a downloaded engine the active one. Throws when it is not downloaded.
    public func setActive(_ engine: AsrEngine) throws {
        guard isDownloaded(engine) else {
            throw MeetingNotesError.noModelDownloaded("\(engine.displayName) is not downloaded. Download it in Settings first.")
        }
        try writeStored(engine)
    }

    public func status() -> [AsrModelStatus] {
        let active = activeEngine()
        return AsrEngine.allCases.map { e in
            let downloaded = isDownloaded(e)
            return AsrModelStatus(engine: e, displayName: e.displayName, approximateDownloadBytes: e.approximateDownloadBytes,
                                  isDownloaded: downloaded, sizeOnDisk: downloaded ? sizeOnDisk(e) : 0, isActive: e == active)
        }
    }

    private func storedEngine() -> AsrEngine? {
        guard let data = try? Data(contentsOf: settingsURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = object[Self.settingsKey] as? String else { return nil }
        return AsrEngine(rawValue: raw)
    }

    /// Writes the choice, keeping any other key the settings file holds.
    private func writeStored(_ engine: AsrEngine?) throws {
        lock.lock(); defer { lock.unlock() }
        var object = (try? Data(contentsOf: settingsURL))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        object[Self.settingsKey] = engine?.rawValue
        if engine == nil { object.removeValue(forKey: Self.settingsKey) }
        try FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            .write(to: settingsURL, options: .atomic)
    }

    // MARK: Download and delete

    /// Downloads an engine with FluidAudio's downloader. Progress is a fraction in 0...1 (called on an
    /// unspecified queue). Cancelling the calling task stops it; an interrupted download leaves partial
    /// files that make isDownloaded false, and a later download resumes from them.
    public func download(_ engine: AsrEngine, progress: @escaping @Sendable (Double) -> Void) async throws {
        let handler: ProgressHandler = { progress(min(1, max(0, $0.fractionCompleted))) }
        progress(0)
        do {
            switch engine {
            case .nemotron:
                _ = try await StreamingNemotronMultilingualAsrManager.downloadVariant(
                    languageCode: Self.nemotronLanguage, chunkMs: Self.nemotronChunkMs,
                    to: modelsDirectory, progressHandler: handler)
            case .parakeet:
                _ = try await AsrModels.download(to: folder(for: .parakeet), version: .v3, progressHandler: handler)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MeetingNotesError.processingFailed("Could not download \(engine.displayName): \(error.localizedDescription)")
        }
        try Task.checkCancellation()
        guard isDownloaded(engine) else {
            throw MeetingNotesError.processingFailed("The download of \(engine.displayName) did not complete. Try again.")
        }
        progress(1)
    }

    /// Deletes only this engine's model folder. Refused while a processing job uses the engine. When it
    /// was the active one, the other downloaded engine becomes active (or none).
    public func delete(_ engine: AsrEngine) throws {
        lock.lock()
        let busy = (inUse[engine] ?? 0) > 0
        lock.unlock()
        if busy {
            throw MeetingNotesError.modelInUse("\(engine.displayName) is being used by a transcription in progress. Try again when it finishes.")
        }
        let target = folder(for: engine)
        // Never remove anything but the engine's own folder directly under the models directory.
        guard target.lastPathComponent == engine.folderName,
              target.deletingLastPathComponent().standardizedFileURL == modelsDirectory.standardizedFileURL else {
            throw MeetingNotesError.processingFailed("Refusing to delete \(target.path)")
        }
        let wasActive = activeEngine() == engine
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        if wasActive { try writeStored(isDownloaded(engine.other) ? engine.other : nil) }
    }

    // MARK: Choosing the engine for a job

    /// The engine a job uses: the override (one run), else the active engine. The fallback is the other
    /// engine when it is downloaded. Throws a clear error when the needed engine is not downloaded.
    public func plan(override: AsrEngine? = nil) throws -> AsrEnginePlan {
        let primary: AsrEngine
        if let override {
            guard isDownloaded(override) else {
                throw MeetingNotesError.noModelDownloaded("\(override.displayName) is not downloaded. Download it in Settings (CLI: meeting-notes-cli models download \(override.rawValue)).")
            }
            primary = override
        } else if let active = activeEngine() {
            primary = active
        } else {
            throw MeetingNotesError.noModelDownloaded("No transcription model is downloaded. Download one in Settings (CLI: meeting-notes-cli models download nemotron).")
        }
        return AsrEnginePlan(primary: primary, fallback: isDownloaded(primary.other) ? primary.other : nil)
    }

    // MARK: Use tracking

    /// Marks engines as used by a running job (so delete refuses); call the returned closure when done.
    func beginUse(_ engines: [AsrEngine]) -> @Sendable () -> Void {
        lock.lock()
        for e in engines { inUse[e, default: 0] += 1 }
        lock.unlock()
        return { [self] in
            lock.lock()
            for e in engines { inUse[e, default: 1] -= 1 }
            lock.unlock()
        }
    }
}
