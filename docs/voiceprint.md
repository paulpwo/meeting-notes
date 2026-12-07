# Owner voice print

## Why

The owner records with plain microphone input (macOS voice processing is off: it records silence on
macOS 27). The microphone therefore also hears a TV, colleagues and anybody else in the room. The
voice print keeps the owner's voice under the owner's label and calls every other microphone voice
"En la sala N".

## How it works

- **Enrolment** (`VoicePrintEnroller`): the owner records speaking alone. The audio is loaded as
  16 kHz mono (`AudioIO.load16kMono`) and diarized with `SpeakerDiarizer.shared`, the same model the
  pipeline uses, because matching compares embeddings from that model only. The dominant speaker (most
  seconds) gives the print: the duration-weighted mean of its segment embeddings, L2-normalized.
  Rejected with a clear error when the dominant speaker has less than 10 s of speech, or when a second
  speaker holds more than 25 % of the speech.
- **Storage** (`VoicePrintStore`): one JSON file (default `~/Library/Application Support/MeetingNotes/voiceprint.json`).
  `load()` returns nil when absent or unreadable; `clear()` removes only that file.
- **Matching** (`OwnerVoiceMatcher`): per diarized speaker ID of the microphone channel, the
  duration-weighted mean embedding (normalized); cosine similarity with the print; every ID at or
  above `print.threshold` is the owner (the diarizer may split one voice into several IDs).
  `similarities(in:)` exposes the per-speaker numbers for diagnostics.

## Calibration of the threshold

Method: enrol on one recording of one voice, then diarize other recordings and compute the cosine
similarity of each diarized speaker with the print. Tool:
`VoicePrintCalibrationTests` (skipped unless `MEETING_NOTES_CALIBRATION_DIR` is set; sets of
`enroll.wav`, `same.wav`, `other.wav`, `mixed.wav`):

```
MEETING_NOTES_CALIBRATION_DIR=<dir> swift test --filter VoicePrintCalibrationTests 2>&1 | grep CALIB
```

Observation: the offline diarizer gives every segment of one speaker ID the same embedding (the
cluster centroid), so similarities are per speaker ID, not per segment.

### a) Synthetic voices (macOS `say`, written to files only)

Enrolment: "Jimena (Enhanced)" reading one Spanish text, 32.5 s. Test: Jimena reading a different text
(27 s) and three other Spanish voices, each alone.

| Test audio | Similarity with the print |
| --- | --- |
| Jimena, other text (owner) | 0.954 |
| Soledad (Enhanced) (other, same country voice family) | 0.254 |
| Mónica | 0.039 |
| Eddy (Spanish (Mexico)) | 0.032 |
| Mixed file, speaker with Mónica | 0.034 |
| Mixed file, speaker with Eddy | 0.074 |

In the mixed file (Soledad, Jimena, Mónica, Jimena, Eddy with 0.8 s pauses) the diarizer put Soledad
and Jimena in the same speaker ID (46 s, similarity 0.884): two similar synthetic voices were not
separated. That is a diarizer limit, not a threshold one (see Known limits).

### b) Real voices

Source: a real recorded meeting (system channel, two people; turn labels from the transcript, which
come from the same diarizer, so approximate). Enrolment on ~31 s of one person's long turns (the
diarizer kept 17.2 s as speech), test on other long turns of both people not used in enrolment.
Run in both directions (each person as "owner").

| Owner | Audio | Similarity |
| --- | --- | --- |
| Persona 1 | same person, other turns (52 s) | 0.855 |
| Persona 1 | other person (79 s) | 0.257 |
| Persona 1 | mixed turns, owner's speaker ID | 0.850 |
| Persona 1 | mixed turns, other person's ID | 0.277 |
| Persona 2 (enrolment 24.5 s) | same person, other turns (79 s) | 0.856 |
| Persona 2 | other person (52 s) | 0.350 |
| Persona 2 | mixed turns, owner's speaker ID | 0.875 |
| Persona 2 | mixed turns, other person's ID | 0.309 |

### Chosen default: 0.60

Same voice: 0.850 to 0.954 (lowest 0.850). Different voice: 0.032 to 0.350 (highest 0.350, a real
person). The default is the middle of the gap, 0.60, about 0.25 from each side.
Observed with 0.60: false accepts 0 of 14 other-voice speaker IDs, false rejects 0 of 8 owner speaker
IDs. The sample is small (two real people, a handful of synthetic voices), so this is a first
calibration, not a guarantee. `VoicePrint.threshold` is stored in the print so it can be tuned later
without re-enrolling.

## Known limits

- Two similar voices can fall in one diarizer speaker ID (the synthetic Soledad/Jimena case): the
  matcher decides per ID, so both become "owner". The same happens if a room voice overlaps with the owner long enough for the diarizer to merge them.
- The print is a speaker embedding, not a security feature; a recording of the owner played by a TV
  would match.
- Enrolment on a different microphone or room than the meeting lowers similarity; the margin above
  (0.85 versus 0.60) absorbs some of it. Re-enrol with the microphone used in meetings.
- Only two real people and TTS voices were measured; accented or very similar real voices (family
  members) may score higher than 0.35.
