# Feature: meeting-notes-mvp

Objective: first native macOS app (SwiftUI) that records a meeting with a selectable microphone, removes echo, transcribes on device, labels who said what (owner by voice print), and writes minutes. Branch `feat/mvp`. Delivery: ask-on-risk. Test runner: `swift test` (XCTest) plus CLI end-to-end runs on spike sessions.

## Specs

- S1. Microphone selection. User: "cuando hagamos el front se debe permitir seleccionar las fuentes de audio. Por ejemplo, seleccionar qué micrófono voy a usar, por defecto el del sistema, pero que me deje seleccionar otro. caso de que yo use un micrófono externo, un micrófono USB, un micrófono Bluetooth, yo lo te pueda tener allí listado y seleccionarlo". Acceptance: every input device listed with name and transport (built-in, USB, Bluetooth, virtual); system default preselected; the choice is saved and used for the recording; the recorder's own private aggregate is never listed.
- S2. Two-channel recording (mic + everything the Mac plays) with the spike's fixes: no macOS voice processing on the mic (it records pure silence on macOS 27), system tap converted at the aggregate device's real sample rate (48 kHz reported vs 44.1 kHz delivered made audio 8.8 % short and high-pitched). Both channels' durations must match wall time; channel start offset recorded. Live levels and a warning when the mic delivers pure digital silence for more than 5 s.
- S3. Processing after the meeting, fully local, reproducing `meeting-notes-spike/process.sh` + `tools/merge.py`: echo removal on the mic with LocalVQE using the system channel (shifted by the start offset) as reference, then a gate (threshold 0.008 linear, attack 5 ms, release 150 ms); Parakeet v3 ASR on both channels; offline diarization of the system channel ("Persona 1", "Persona 2" in order of appearance); room mode when the system channel is silent (mean below -60 dB): diarize the mic instead; speaker chosen per sentence by overlap vote; sentences split at . ? ! … or a pause over 1.5 s; turns ordered by sentence start; same-speaker turns merged when the gap is at most 1.5 s.
- S4. Who said what, including the owner. User: "Persona 1, persona 2, owner". User concern: "si inhabilito esa funcionalidad de mi micrófono, entonces se va a escuchar las personas que yo tenga alrededor". Acceptance: the owner enrolls a voice print (about 20 s of speech); with a print, mic-channel speakers that match it are labelled owner and the others "En la sala N"; without a print every mic word is the owner (current spike behaviour).
- S5. Minutes. User: "resumen y los participantes y lo que se dijo, la minuta y todo, y las tareas que salieron de la reunión". Acceptance: an owner-triggered action writes minutes.md (summary, participants, decisions, tasks with owner when said, other data) from the transcript, using the local `claude` CLI; never automatic (it sends the transcript to Anthropic).
- S6. Data safety. User: "no vayas a borrar eso, porque ya sería información útil para mí". Acceptance: the app never deletes a session or its audio; processing again overwrites only derived files (mic.clean.wav, transcript.*, minutes.md).
- S7. App shell: menu bar item (record/stop, mic picker, levels), a window with the session list and a transcript view where the owner can rename labels ("Persona 1" -> "Santi"), settings (owner name, mic, voice print enrollment, minutes). English base UI with Spanish localization; ad-hoc signed .app bundle built by a script with microphone and system-audio usage descriptions.
- S8. Requested method. User: "con todo, multiagentes sonet y jueces". Sonnet writers in parallel, then a blind dual-judge review (judgment-day).

## Tasks

- T0 scaffold: Package.swift, Contracts.swift, stubs (parent, inline) — commit pending.
- T1 Core recording + pipeline + session store + markdown + CLI (S1 list/S2/S3/S6) — W1 delegated (Sonnet), parallelism reason.
- T2 Voice print + minutes generator (S4/S5) — W2 delegated (Sonnet), parallelism reason. DONE 1345eae: 18/18 tests; threshold 0.60 (owner >= 0.85, others <= 0.35 on 2 real voices + TTS); limit: diarizer may merge two similar voices into one ID.
- T3 SwiftUI app + bundle script + localization (S1 UI/S7) — W3 delegated (Sonnet), parallelism reason. DONE 3ba59e6: .app builds, codesign ok, --smoke-test en/es ok; GUI never launched; device observer hook pending.
- T4 Integration build, CLI end-to-end on spike sessions, app bundle smoke test (parent). DONE: full build green; swift test 48 run, 1 skipped (calibration needs a dir), 0 failures; device observer wired into AppModel; CLI process gains --voiceprint-file. E2E voice print on eco-sintetico + 3 TV sentences (Eddy) in the mic: without print all 3 under "Yo", with print all 3 under "En la sala 1", 4 owner sentences stay "Yo", remote stays "Persona 1". Open: the first word of each TV sentence is lost (gate onset or ASR).
- T5 Judgment day: jd-judge-a + jd-judge-b blind review, fixes for confirmed severe findings (S8). Round 1 on 7d13c45 done, ledger below; waiting for the owner's go before corrections.

### Judgment ledger, round 1 (target 7d13c45)
- C1 CONFIRMED CRITICAL (A+B): AppModel.handle(.failed) never calls recorder.stop(); mic engine, tap, aggregate, timer and WAV handles stay alive, Stop unreachable, next Record throws "already running" (AppModel.swift:178-188, MeetingRecorder.swift:154-157).
- W1 both WARNING: MeetingProcessor saves the stale session snapshot after processing, losing title/speaker renames made meanwhile; transcript.md rendered with stale names.
- W2 both WARNING: levels timer handler can save status .recording after stop() saved .recorded (cancel does not join); rec.session unsynchronized.
- W3 both WARNING: Quit terminates without stopping an active recording.
- W4 A WARNING / B SUGGESTION: start() leaks the mic WavWriter when the system sink fails to open.
- Suspect (one judge): B cross-process crash detection rewrites a session the CLI is still recording; B CLI record stops at once when stdin is closed; A WavWriter counts samples after a write error (duration overstated); A room mode + voice print labels non-owner as "Persona N" (S3/S4 ambiguity); A enrolment surfaces the raw noSpeechDetected error and enrols ungated audio; A permission wait and engine start block the main actor.
- Contradictions: none.

## Log

- L1 (2026-12-07) Original request: "Necesito desarrollar una aplicación ... o como mínimo viable una app para mi macOS que haga lo mismo, donde yo pueda abrir la app y capture mi micrófono, capture mi interfaz de audio, capture lo que dicen los interlocutores, capture lo que dice todo el mundo y me segmente las reuniones que he tenido en notas, resúmenes, tareas que surgen, quién dijo cada cosa, el guión de lo que se dijo. Puede ser con modelos locales o con modelos en línea, que tengan ambas opciones." Decision the same day: "vamos por una solucion Swift nativa y ya."
- L2 Spike evidence (meeting-notes-spike, Vault note "Meeting notes app"): Parakeet v3 Spanish usable; real meeting showed silent mic (voice processing) and wrong system rate, both fixed in the spike; real speaker echo removed to 0 leaked words with LocalVQE + gate.
- L3 (2026-12-07) "con todo, multiagentes sonet y jueces": build both the voice print and the first app version.
- L4 Scaffold commits 511e88b, 9abbef7 (build green). W1, W2, W3 launched in parallel on Sonnet. Engram mirror pending: the session is bound to project "documents" (session_project_mismatch); retry from the repo.
