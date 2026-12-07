# Meeting Notes

A native macOS app that records a meeting, transcribes it on your Mac and labels who said what.

## What it does

- Records your microphone and everything the Mac plays (the other participants of a call) as two channels. Turn "Record system audio" off for an in-person meeting.
- Lets you pick the microphone: the system default is preselected, and every other input (built-in, USB, Bluetooth, virtual) is listed with its transport. Your choice is saved.
- Processes the recording after the meeting, fully on the Mac: echo removal, speech recognition (Nemotron Streaming Multilingual 0.6b with the Spanish hint es-ES by default, Parakeet TDT v3 as the alternative and automatic fallback; choose, download or delete the models in Settings, or with `meeting-notes-cli models`) and speaker identification. With a voice print enrolled in Settings, your voice is labelled with your name and other people in the room are labelled separately.
- Shows a transcript with timestamps and one color per speaker. Click a speaker label to rename it ("Persona 1" to "Santi"); `transcript.md` is rewritten with the new names.
- Writes meeting minutes (summary, participants, decisions, tasks) only when you ask, through the local `claude` command.
- The interface is in English and Spanish.

The app never deletes a session or its audio. Processing again overwrites only derived files (`mic.clean.wav`, `transcript.*`, `minutes.md`).

## Requirements

- macOS 14.2 or later, Apple silicon recommended.
- Xcode with Swift 6.2 to build.
- Optional: the `claude` command line tool (Claude Code) for minutes.
- Permissions asked on first use: Microphone, and System Audio Recording for the Mac's output.

## Build

```
scripts/build-app.sh
```

This builds the release binary, assembles `build/MeetingNotes.app` (with its resource bundle and Info.plist) and signs it ad hoc. The script prints the app path. Check the bundle without opening any window or asking for permissions:

```
build/MeetingNotes.app/Contents/MacOS/MeetingNotes --smoke-test
```

## Command line

`meeting-notes-cli` exercises the same core without the app:

```
swift run meeting-notes-cli help
swift run meeting-notes-cli devices
swift run meeting-notes-cli record --seconds 30
swift run meeting-notes-cli process <session-id>
swift run meeting-notes-cli enroll voice.wav
swift run meeting-notes-cli minutes <session-id>
```

Every command accepts `--store <dir>` to use another session folder, which is handy for tests.

## Where things live

- Sessions: `~/Library/Application Support/MeetingNotes/Sessions/<date_time>/` with `mic.wav`, `system.wav`, `mic.clean.wav`, `transcript.json`, `transcript.md`, `minutes.md` and `session.json`.
- Voice print: `~/Library/Application Support/MeetingNotes/voiceprint.json`.
- Settings (microphone, owner name) are stored in the app's preferences.

## Privacy

Recording, echo removal, transcription and speaker identification all run locally; no audio leaves the Mac. The only thing that can leave is the transcript text, and only when you press "Generate minutes" and confirm: it is sent to Anthropic through the local `claude` command. Nothing is sent automatically. The speech models are downloaded once on first processing.

## License

Apache License 2.0, see [LICENSE](LICENSE). The speech models are not part of this repository: the
app downloads them on first use, and each keeps its own license (Nemotron: OpenMDW 1.1, Parakeet v3
and the diarization models: CC-BY 4.0, LocalVQE and FluidAudio: Apache 2.0). See [NOTICE](NOTICE)
for the attributions.
