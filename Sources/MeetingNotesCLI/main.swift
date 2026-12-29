// meeting-notes-cli: the command-line face of MeetingNotesCore, used to test recording and
// processing without the app (devices, record, process, enroll, minutes). Every command accepts
// --store <dir> to use another session root.

import Foundation
import MeetingNotesCore

let usage = """
Usage: meeting-notes-cli <command> [options]

Commands:
  devices                         List input devices: default marker, transport, name, UID.
  record                          Record a meeting; prints events as JSON lines, then the session id.
      --title <text>              Session title.
      --mic <uid>                 Microphone UID (default: the system default input).
      --no-system                 Room mode: do not capture what the Mac plays.
      --seconds <n>               Stop after n seconds (also stops on Ctrl+C or end of stdin).
  import <file>                   Create a session from an audio or video file (MP3, WAV, M4A, MP4, MOV...)
                                  and print its id; run "process" on it next.
  process <session-id>            Transcribe a recorded session (writes transcript.json and .md).
      --owner-name <name>         Label for the owner (default "Yo").
      --voiceprint                Use the enrolled voice print to tell the owner from room voices.
      --voiceprint-file <path>    Read the voice print from here instead of the default location.
      --asr nemotron|parakeet     Speech model for this run only (default: the active one, see "models").
                                  Nemotron Streaming Multilingual 0.6b (es-ES) keeps Spanish in Spanish;
                                  Parakeet TDT v3 is the other choice and the fallback if the first cannot load.
  process --folder <dir>          Process a spike-style folder (mic.wav, system.wav, events.jsonl).
  models                          List both speech models: downloaded, active, size.
  models download|delete|use <engine>   Download, delete or activate "nemotron" or "parakeet".
  enroll <audio-file>             Create the owner's voice print from about 20 s of speech.
      --voiceprint-file <path>    Store the voice print here instead of the default location.
  minutes <session-id>            Write minutes.md with the engine chosen in the app's Settings > Minutes
                                  (sends the transcript text to that engine's model provider).
      --engine <name>             claude, pi, gentle-shell, opencode or api, for this run only.
      --model <id>                Model for this run (an agent's model id, or the API model).
      --effort <level>            Effort for this run (claude: low..max; pi: off..max; api: see Settings).
      --api-url <url>             Custom API base URL for this run (with --engine api).
      --api-format anthropic|openai   Custom API format for this run.
                                  The API key comes from the Keychain (Settings), or MEETING_NOTES_API_KEY.
  help                            Show this text.

Every command accepts:
  --store <dir>                   Session root (default: ~/Library/Application Support/MeetingNotes/Sessions).
"""

/// Parsed command line: positional arguments, valued options and flags.
struct Arguments {
    var positional: [String] = []
    var values: [String: String] = [:]
    var flags: Set<String> = []

    init(_ raw: [String], valued: Set<String>, flagNames: Set<String>) throws {
        var i = 0
        while i < raw.count {
            let a = raw[i]
            if valued.contains(a) {
                guard i + 1 < raw.count else { throw CLIError("\(a) needs a value") }
                values[a] = raw[i + 1]
                i += 2
            } else if flagNames.contains(a) {
                flags.insert(a)
                i += 1
            } else if a.hasPrefix("--") {
                throw CLIError("unknown option \(a)")
            } else {
                positional.append(a)
                i += 1
            }
        }
    }
}

struct CLIError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func jsonLine(_ object: [String: Any]) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
    return String(decoding: data, as: UTF8.self)
}

func describe(_ event: RecorderEvent) -> String {
    switch event {
    case .levels(let l):
        return jsonLine(["event": "levels", "micDBFS": Double(l.micDBFS), "systemDBFS": Double(l.systemDBFS),
                         "micSilentSeconds": l.micSilentSeconds])
    case .warning(let text): return jsonLine(["event": "warning", "message": text])
    case .failed(let text): return jsonLine(["event": "failed", "message": text])
    }
}

func storeFrom(_ args: Arguments) -> SessionStore {
    args.values["--store"].map { SessionStore(root: URL(fileURLWithPath: $0, isDirectory: true)) } ?? SessionStore()
}

// MARK: Commands

func runDevices(_ args: Arguments) {
    for d in CoreAudioDeviceCatalog().inputDevices() {
        print("\(d.isSystemDefault ? "*" : " ")\t\(d.transport.rawValue)\t\(d.name)\t\(d.id)")
    }
}

func runRecord(_ args: Arguments) async {
    let store = storeFrom(args)
    let recorder = MeetingRecorder(store: store)
    let options = RecordingOptions(micDeviceID: args.values["--mic"], captureSystemAudio: !args.flags.contains("--no-system"))
    let seconds = args.values["--seconds"].flatMap(Double.init)
    if args.values["--seconds"] != nil && seconds == nil { fail("--seconds needs a number") }

    let session: MeetingSession
    do {
        session = try recorder.start(title: args.values["--title"], options: options) { event in print(describe(event)); fflush(stdout) }
    } catch {
        fail(error.localizedDescription)
    }
    print(jsonLine(["event": "started", "session": session.id, "mic": session.micDeviceName ?? ""]))
    fflush(stdout)

    // Stop on the timer, Ctrl+C or end of stdin, whichever comes first.
    let stopSignal = AsyncStream<Void>.makeStream()
    signal(SIGINT, SIG_IGN)
    let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    sigint.setEventHandler { stopSignal.continuation.yield() }
    sigint.resume()
    if let seconds {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { stopSignal.continuation.yield() }
    }
    Thread.detachNewThread {
        while FileHandle.standardInput.availableData.count > 0 {}
        stopSignal.continuation.yield()
    }
    for await _ in stopSignal.stream { break }

    do {
        let finished = try await recorder.stop()
        print(jsonLine(["event": "stopped", "duration": finished.duration, "micStartOffset": finished.micStartOffset]))
        print(finished.id)
    } catch {
        fail(error.localizedDescription)
    }
}

func runImport(_ args: Arguments) async {
    guard let path = args.positional.first else { fail("import needs an audio or video file") }
    do {
        let session = try await MediaImporter.importFile(URL(fileURLWithPath: path), into: storeFrom(args))
        print(session.id)
    } catch {
        fail(error.localizedDescription)
    }
}

func runProcess(_ args: Arguments) async {
    var labels = SpeakerLabels()
    if let name = args.values["--owner-name"] { labels.owner = name }
    var options = ProcessingOptions(labels: labels)
    if let raw = args.values["--asr"] {
        guard let engine = AsrEngine(rawValue: raw) else { fail("--asr must be nemotron or parakeet") }
        options.asrEngine = engine
    }
    if args.flags.contains("--voiceprint") {
        let voiceStore = args.values["--voiceprint-file"].map { VoicePrintStore(url: URL(fileURLWithPath: $0)) } ?? VoicePrintStore()
        guard let print = voiceStore.load() else { fail("no voice print enrolled; run: meeting-notes-cli enroll <audio-file>") }
        options.ownerVoice = OwnerVoiceMatcher(print: print)
    }
    let store = storeFrom(args)
    let processor = MeetingProcessor(store: store)
    let progress: @Sendable (ProcessingStage) -> Void = { stage in FileHandle.standardError.write(Data("stage: \(stage.rawValue)\n".utf8)) }
    do {
        let transcript: Transcript
        let outputFolder: URL
        if let folder = args.values["--folder"] {
            let url = URL(fileURLWithPath: folder, isDirectory: true)
            let session = MeetingSession(id: url.lastPathComponent, title: url.lastPathComponent, startedAt: Date(), status: .recorded)
            transcript = try await processor.process(folder: url, micStartOffset: SpikeFolder.micStartOffset(in: url),
                                                     session: session, options: options, progress: progress)
            outputFolder = url
        } else {
            guard let id = args.positional.first else { fail("process needs a session id or --folder <dir>") }
            let session = try store.load(id: id)
            transcript = try await processor.process(session, options: options, progress: progress)
            outputFolder = store.folder(for: session)
        }
        print("engine: \(transcript.asrEngine ?? "unknown")")
        print("\(transcript.turns.count) turns, speakers: \(transcript.speakers.joined(separator: ", "))")
        print("transcript: \(outputFolder.appendingPathComponent(SessionFiles.transcriptMarkdown).path)")
    } catch {
        fail(error.localizedDescription)
    }
}

func megabytes(_ bytes: Int64) -> String { String(format: "%.0f MB", Double(bytes) / 1_000_000) }

func runModels(_ args: Arguments) async {
    let catalog = AsrModelCatalog.shared
    func engine(_ raw: String?) -> AsrEngine {
        guard let raw, let e = AsrEngine(rawValue: raw) else { fail("models needs an engine: nemotron or parakeet") }
        return e
    }
    do {
        switch args.positional.first {
        case nil, "list":
            for s in catalog.status() {
                let state = s.isDownloaded ? "downloaded, \(megabytes(s.sizeOnDisk)) on disk" : "not downloaded (about \(megabytes(s.approximateDownloadBytes)))"
                print("\(s.isActive ? "*" : " ") \(s.engine.rawValue)\t\(s.displayName)\t\(state)")
            }
        case "download":
            let e = engine(args.positional.dropFirst().first)
            let lastShown = LockedValue(-1)
            try await catalog.download(e) { fraction in
                let pct = Int(fraction * 100)
                if lastShown.swap(pct) != pct { FileHandle.standardError.write(Data("download \(pct)%\n".utf8)) }
            }
            print("\(e.rawValue) downloaded")
        case "delete":
            let e = engine(args.positional.dropFirst().first)
            try catalog.delete(e)
            print("\(e.rawValue) deleted; active: \(catalog.activeEngine()?.rawValue ?? "none")")
        case "use":
            let e = engine(args.positional.dropFirst().first)
            try catalog.setActive(e)
            print("active: \(e.rawValue)")
        default:
            fail("models: unknown action \(args.positional[0]); use download, delete or use")
        }
    } catch {
        fail(error.localizedDescription)
    }
}

/// A tiny thread-safe cell for the progress callback.
final class LockedValue: @unchecked Sendable {
    private var value: Int
    private let lock = NSLock()
    init(_ v: Int) { value = v }
    func swap(_ v: Int) -> Int { lock.lock(); defer { lock.unlock() }; let old = value; value = v; return old }
}

func runEnroll(_ args: Arguments) async {
    guard let path = args.positional.first else { fail("enroll needs an audio file") }
    let voiceStore = args.values["--voiceprint-file"].map { VoicePrintStore(url: URL(fileURLWithPath: $0)) } ?? VoicePrintStore()
    do {
        let print = try await VoicePrintEnroller().enroll(audioURL: URL(fileURLWithPath: path))
        try voiceStore.save(print)
        Swift.print("voice print saved (\(String(format: "%.1f", print.seconds)) s of speech)")
    } catch {
        fail(error.localizedDescription)
    }
}

func runMinutes(_ args: Arguments) async {
    guard let id = args.positional.first else { fail("minutes needs a session id") }
    var settings = MinutesSettingsStore.shared.load()
    if let raw = args.values["--engine"] {
        guard let engine = MinutesEngine(rawValue: raw) else { fail("unknown engine \(raw); use claude, pi, gentle-shell, opencode or api") }
        settings.engine = engine
    }
    if args.values["--model"] != nil || args.values["--effort"] != nil {
        let saved = settings.choice(for: settings.engine)
        settings.setChoice(MinutesModelChoice(model: args.values["--model"] ?? saved.model,
                                              effort: args.values["--effort"] ?? saved.effort), for: settings.engine)
    }
    if let raw = args.values["--api-format"] {
        guard let style = APIStyle(rawValue: raw) else { fail("unknown API format \(raw); use anthropic or openai") }
        settings.apiStyle = style
    }
    if let url = args.values["--api-url"] { settings.apiBaseURL = url }
    let store = storeFrom(args)
    do {
        let session = try store.load(id: id)
        guard let transcript = store.transcript(for: session) else { fail("session \(id) has no transcript; run process first") }
        let envKey = ProcessInfo.processInfo.environment["MEETING_NOTES_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
        let generator = try MinutesEngineFactory.generator(for: settings, apiKey: envKey)
        let text = try await generator.minutes(for: transcript, session: session)
        let url = store.folder(for: session).appendingPathComponent(SessionFiles.minutes)
        try text.write(to: url, atomically: true, encoding: .utf8)
        print("minutes: \(url.path)")
    } catch {
        fail(error.localizedDescription)
    }
}

// MARK: Entry point

let raw = Array(CommandLine.arguments.dropFirst())
guard let command = raw.first, command != "help", command != "--help", command != "-h" else {
    print(usage)
    exit(raw.isEmpty ? 1 : 0)
}
do {
    let rest = Array(raw.dropFirst())
    switch command {
    case "devices":
        runDevices(try Arguments(rest, valued: ["--store"], flagNames: []))
    case "record":
        await runRecord(try Arguments(rest, valued: ["--store", "--title", "--mic", "--seconds"], flagNames: ["--no-system"]))
    case "import":
        await runImport(try Arguments(rest, valued: ["--store"], flagNames: []))
    case "process":
        await runProcess(try Arguments(rest, valued: ["--store", "--owner-name", "--folder", "--voiceprint-file", "--asr"], flagNames: ["--voiceprint"]))
    case "models":
        await runModels(try Arguments(rest, valued: ["--store"], flagNames: []))
    case "enroll":
        await runEnroll(try Arguments(rest, valued: ["--store", "--voiceprint-file"], flagNames: []))
    case "minutes":
        await runMinutes(try Arguments(rest, valued: ["--store", "--engine", "--model", "--effort", "--api-url", "--api-format"], flagNames: []))
    default:
        fail("unknown command \(command)\n\n\(usage)")
    }
} catch {
    fail("\(error)\n\n\(usage)")
}
