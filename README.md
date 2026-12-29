<p align="center">
  <img src="docs/images/icon.png" width="128" alt="Meeting Notes icon">
</p>

<h1 align="center">Meeting Notes</h1>

<p align="center">
  <b>Record, transcribe and understand your meetings, entirely on your Mac.</b><br>
  Native SwiftUI app for macOS · Spanish-first · on-device speech recognition · who said what · synced playback · AI minutes and a decisions map
</p>

<p align="center">
  <a href="https://github.com/paulpwo/meeting-notes/releases/latest"><img alt="Download the latest release" src="https://img.shields.io/badge/download-latest%20release-E8705F"></a>
  <img alt="macOS 14.2 or later" src="https://img.shields.io/badge/macOS-14.2%20or%20later-111111">
  <img alt="Apple silicon" src="https://img.shields.io/badge/Apple%20silicon-arm64-9E61F2">
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/license-Apache%202.0-blue"></a>
</p>

![Meeting Notes in dark mode, playing a meeting with the spoken word highlighted](docs/images/hero-dark.png)

## Why

Meeting tools either upload your audio to someone else's server or give you a wall of text with no
idea who said what. Meeting Notes records the call (your microphone **and** everything the Mac plays,
so Meet, Teams or Zoom participants are captured too), transcribes it **on your Mac**, separates the
speakers, and lets you listen back with the transcript following the audio word by word.

## Features

- **Two-channel capture**: your microphone plus the Mac's output (other call participants). Turn system
  audio off for in-person meetings. Pick any input: built-in, USB, Bluetooth or virtual.
- **Import a file**: turn an MP3, WAV, M4A or a video (MP4, MOV) into a new meeting, transcribed like a
  recording. Use **Import audio or video** in the sidebar or the menu bar, ⌘O, or drop the files on the
  window. Also reads FLAC, AIFF and OGG/Opus voice notes; MKV and WebM are not supported.
- **On-device transcription**: Nemotron Streaming Multilingual 0.6b with a Spanish hint (no English
  words slipping into Spanish meetings) or Parakeet TDT v3. Download, delete and switch models in
  Settings.
- **Who said what**: speaker diarization on both channels, echo removal, and an optional **voice print**
  so only your voice is labelled with your name and other people in the room are labelled apart.
  Name the speakers ("Persona 1" → "Ana") with a click or all at once with **Edit names**; the
  transcript, the minutes and the decisions map take the new names.
- **Synced player**: play, seek, 15 s skips and speed; the transcript scrolls with the audio and
  highlights the current turn and the word being spoken. Click any word to jump there.
- **Minutes and decisions map** (optional): summary, decisions, tasks with owners and due dates, and an
  interactive map linking topics → decisions → tasks → people. Written only when you confirm, by the AI
  you choose: an agent you already have ([Claude Code](https://claude.com/claude-code), Pi, Gentle Shell
  or OpenCode, run with no tools) or your own API key for Claude or GPT (any OpenAI-compatible server
  too). Pick the model and the effort. Only the transcript text is sent, never the audio.
- **Share by email**: send the minutes (text plus `minutes.md`) or the decisions map (a picture plus an
  outline) through Mail.
- **Export to Word**: save the minutes as a `.docx` that keeps the headings, lists, tables, bold
  and links, as the Minutes tab shows them.
- **Made to be read**: deep dark mode, light mode, your choice of font and text size, Spanish and
  English interface.

| Decisions map | Minutes |
|---|---|
| ![Decisions map](docs/images/decisions-map.png) | ![Minutes](docs/images/minutes.png) |

| Processing | Menu bar | Settings |
|---|---|---|
| ![Processing animation](docs/images/processing.png) | ![Menu bar recorder](docs/images/menubar.png) | ![Settings](docs/images/settings.png) |

<details>
<summary>Light mode</summary>

![Meeting Notes in light mode](docs/images/hero-light.png)
</details>

## Install

1. Download **`MeetingNotes-<version>.dmg`** from the [latest release](https://github.com/paulpwo/meeting-notes/releases/latest).
2. Open it and drag **Meeting Notes** to **Applications**.
3. The release builds are not notarized by Apple yet, so the first launch is blocked. Either open
   **System Settings → Privacy & Security** and click **Open Anyway**, or run:

   ```
   xattr -dr com.apple.quarantine /Applications/MeetingNotes.app
   ```

4. Open the app. The first time, a **getting-started guide** walks you through
   recording, the microphone, your name and voice print, downloading a transcription model (Nemotron
   is recommended for Spanish), the AI for the minutes, the options and what to do after recording.
   Open it again any time from **Meeting Notes → Getting started guide…**, right above Settings.
5. The app lives in the menu bar (waveform icon): press the big button to record. Every model and
   option of the guide is also in **Settings**. macOS asks for **Microphone** and **System Audio
   Recording** permission the first time you record.

Requirements: macOS 14.2 or later on Apple silicon. Minutes need one engine: Claude Code, Pi, Gentle
Shell or OpenCode installed and signed in, or an API key for Claude (Anthropic) or GPT (OpenAI or a
compatible server). Everything else works without them.

### Minutes engines

**Settings → Minutes** lists the engines and marks the installed ones.

| Engine | How it runs | Model | Effort |
|---|---|---|---|
| Claude Code | `claude -p`, no tools, no hooks or MCP servers, no saved session | `sonnet`, `opus`, `haiku` or any id | `--effort` low … max |
| Pi | `pi -p`, no tools, extensions, skills, context files or MCP | its `--list-models` | `--thinking` off … max |
| Gentle Shell | Pi inside Gentle Shell's own home (`gentle-shell -- …`) | its `--list-models` | as Pi |
| OpenCode | `opencode run` with an inline agent whose tools are all off | `opencode models` | the model variant (`#high`) |
| API | one HTTPS request: Anthropic Messages or OpenAI Chat Completions | the provider's `/v1/models` | `output_config.effort` / `reasoning_effort` |

The API key is stored in the macOS Keychain, never in a file. The URL must be HTTPS, except for a
server on this Mac (`localhost`, `127.0.0.1` or a `.local` name: Ollama, LM Studio). The key is never
sent to another host: a redirect to a different host is refused. The confirmation before sending
names the engine and, for the API, the host. OpenCode has no fully isolated mode: its tools are turned
off and every permission denied, but its own plugins and MCP servers from your OpenCode config still
start, and it keeps the session in its history. **Test** sends a one-line prompt to check
the whole chain. Claude Desktop alone is not enough: its bundled command is private, so install
Claude Code.

## Updates

The app updates itself. At every launch (and every hour while it stays open) it checks the latest GitHub release and,
when there is a newer version, shows its notes with **Install**, **Skip this version** and **Remind me
later**. Updates are verified with an EdDSA signature before they are installed, then the app
relaunches. Check by hand from the app menu (**Buscar actualizaciones…**) or **Settings → Updates**,
where automatic checks can also be turned off. Powered by [Sparkle](https://sparkle-project.org).

## Privacy

Recording, echo removal, transcription and speaker identification run locally; no audio ever leaves
the Mac. The speech models are downloaded once from Hugging Face. The only thing that can leave is the
transcript text, and only when you press **Create minutes with AI** and confirm; it goes to the engine
you chose (the confirmation names it). The app never deletes a
recording: processing again only rewrites derived files.

## Build from source

Requires Xcode with Swift 6.2.

```
scripts/build-app.sh                      # builds and signs build/MeetingNotes.app
build/MeetingNotes.app/Contents/MacOS/MeetingNotes --smoke-test
swift test
```

The script signs with your Apple Development identity when it finds one (so macOS keeps the
microphone permission between builds) and ad hoc otherwise. `SIGN_IDENTITY`, `APP_VERSION`,
`AUTHOR_NAME` and `AUTHOR_EMAIL` override the defaults.

### Command line

`meeting-notes-cli` runs the same core without the app (also attached to each release):

```
swift run meeting-notes-cli devices
swift run meeting-notes-cli record --seconds 30
swift run meeting-notes-cli import interview.mp3
swift run meeting-notes-cli process <session-id> [--asr nemotron|parakeet]
swift run meeting-notes-cli models [download|delete|use <engine>]
swift run meeting-notes-cli enroll voice.wav
swift run meeting-notes-cli minutes <session-id> [--engine claude|pi|gentle-shell|opencode|api] [--model <id>] [--effort <level>]
MEETING_NOTES_API_KEY=... swift run meeting-notes-cli minutes <session-id> --engine api --api-format openai --api-url https://api.openai.com/v1 --model <id>
```

Every command accepts `--store <dir>`. The app reads `MEETING_NOTES_SESSIONS_DIR` the same way, which
is how the screenshots above were made with sample data only.

### Where things live

- Sessions: `~/Library/Application Support/MeetingNotes/Sessions/<date_time>/` (`mic.wav`,
  `system.wav`, `transcript.json`, `transcript.md`, `minutes.md`, `insights.json`, `playback.m4a`, `session.json`).
- Voice print and active model: `~/Library/Application Support/MeetingNotes/`.
- Speech models: `~/Library/Application Support/FluidAudio/Models/`.

## Releases

Releases publish themselves. Every push to `main` (except docs-only changes) builds the app on GitHub
Actions, picks the next version from the commit messages since the last tag (Conventional Commits:
`fix:` → patch, `feat:` → minor, `feat!:` or `BREAKING CHANGE` → major), creates the tag and publishes
a release with the `.dmg`, a `.zip` of the app, the command line tool, SHA-256 checksums and the signed
`appcast.xml` the in-app updater reads (needs the `SPARKLE_PRIVATE_KEY` secret).
Pushing a `v*` tag by hand publishes that exact version instead.

If the repository has the secrets `DEVELOPER_ID_P12` (base64), `DEVELOPER_ID_P12_PASSWORD`,
`NOTARY_APPLE_ID`, `NOTARY_PASSWORD` (app-specific password) and `NOTARY_TEAM_ID`, the workflow signs
with Developer ID and notarizes, so step 3 of the install is no longer needed.

## Built with

[FluidAudio](https://github.com/FluidInference/FluidAudio) (Core ML speech models), NVIDIA Nemotron and
Parakeet, pyannote speaker diarization, LocalVQE echo removal, SwiftUI and Core Audio process taps.

## License

Apache License 2.0, see [LICENSE](LICENSE). The speech models are not part of this repository: the app
downloads them on first use and each keeps its own license (Nemotron: OpenMDW 1.1; Parakeet v3 and the
diarization models: CC-BY 4.0; LocalVQE and FluidAudio: Apache 2.0). See [NOTICE](NOTICE).

Made by Paul Osinga.
