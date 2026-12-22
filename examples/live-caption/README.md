# Live Caption

Live captions for meetings on macOS, labeled by speaker, running entirely on your Mac.

Live Caption is a menu bar app. It listens to two sources at once:

- **system audio** (everyone else in the call)
- **your microphone** (you)

It transcribes both locally with whisper.cpp and shows the result in a floating window with one row per speaker turn. No audio, text or screen content leaves the machine.

<p align="center">
  <img src="docs/images/speaker-log-n6.png" width="400" alt="Log mode: participant avatars, who is speaking now, and the transcript grouped into speaker turns">
</p>

> The images are rendered by the app's own `--snapshot` mode from a sample conversation. They are not screenshots of a real meeting.

## What it does

| | |
|---|---|
| **Log mode**: a full transcript you can scroll, filter by speaker, search and copy | **Compact mode**: a 460 pt caption bar for the bottom of the screen |
| <img src="docs/images/speaker-log-n2.png" width="360" alt="Log mode with two people"> | <img src="docs/images/speaker-compact-n6.png" width="460" alt="Compact caption bar"><br><br><img src="docs/images/popover-running.png" width="272" alt="Menu bar popover with start/stop, show, lock and mode controls"><br>Menu bar popover |

- **Speaker turns.** When the same speaker keeps talking, the new text is added to their last turn. Text that is still being decoded is shown at 55% opacity until whisper finalizes it.
- **Participants.** Each person gets a color (from a 10-color palette, in join order) and unique initials. Color is always shown together with the initials and name, never on its own.
  - 2 people are shown as name pills.
  - 3 to 6 people are shown as overlapping avatars.
  - 7 or more show 5 avatars and "+N".
- **Now speaking.** A strip with a live level meter shows who is speaking.
- **Following the live text.** The transcript stays pinned to the newest line. If you scroll up, a "Jump to live" button appears.
- **Filter and search.** Click an avatar to show only that person's turns. Search filters turns by text. Copy puts the transcript on the clipboard as `[m:ss] Name: text`.
- **Lock and unlock.** Unlocked, you can drag the window by its header. Locked, it ignores all clicks so it never gets in the way of the meeting.
- **Accessibility.** VoiceOver announces final turns only, never text that is still changing. Icon buttons have labels. Text contrast is at least 4.5:1.
- **Saved meetings.** Every meeting is written to `~/Documents/Meetings` while it runs, so a crash or force-quit loses at most the line being transcribed. After Stop, the popover offers a title field and **Keep**. The **Meetings** window lists past meetings by day: open one to read it, rename it, copy it as Markdown, reveal it in Finder, or delete it. Drafts are deleted after 7 days; kept meetings stay until you delete them.
- **Speaker separation.** During the call everyone on the far side is one anonymous "Others". After Stop, the saved call audio is diarized on the Mac (pyannote + VBx via FluidAudio, Core ML) and each remote line gets its own Speaker 2, 3, 4… label in the Meetings window and in Copy as Markdown. The job runs at utility priority and never while a call is in progress. The first separation downloads the diarizer models (~21 MB) once.
- **Capture recovery.** If system audio capture stops (sleep, output device change), the app restarts it after 1, 2 and 5 s and marks the missing span as a gap row in the transcript.
- **Look.** Liquid Glass on macOS 26, with an `NSVisualEffectView` fallback on macOS 15.

## Status

| Feature | State |
|---|---|
| Local transcription of system audio and microphone (Metal GPU) | Works |
| Speaker window: Log and Compact modes, filter, search, copy, lock | Works |
| Saved meetings, Meetings window, Markdown copy, 7-day draft retention | Works; force-quit, sleep and device-switch recovery not yet checked by hand |
| "You" for the microphone, "Others" for everyone on the call | Works |
| Speaker separation after Stop (offline diarization of the saved audio) | Works; accuracy on real calls still being spot-checked |
| **Names for remote speakers, read from the Teams meeting window** | **Prototype**: `--probe-speaker` only, not wired into the app yet |

System audio arrives as one mixed stream, so live audio alone can't tell remote speakers apart. After Stop, the saved `system.m4a` is diarized offline and the transcript relabels to Speaker 2, 3, 4… — anonymous, but distinct. Real names would come from reading the meeting window:

1. Find the tile with the active-speaker ring.
2. Read the name under it with on-device Vision OCR.
3. Match each whisper segment to that name by timestamp.

Until that lands, labels stay anonymous: "Others" during the call, Speaker 2+ in saved meetings.

## Requirements

- macOS 15 or later
- Apple Silicon
- Xcode Command Line Tools (full Xcode is not needed)
- CMake

## Build and run

Run from `whisper.cpp/examples/live-caption`:

```sh
# 1. Build whisper.cpp as static libraries (one time, about 2 min)
./scripts/build-whisper.sh

# 2. Download the speech model (one time, 466 MB)
sh ../../models/download-ggml-model.sh small

# 3. Build the app bundle
./scripts/make-app.sh

# 4. Launch it
open build/LiveCaption.app
```

Click the captions icon in the menu bar, then **Start Captions**.

On first start, macOS asks for two permissions:

- **Screen & System Audio Recording**: needed for system audio. It is needed even if you only caption your microphone.
- **Microphone**: needed for your voice.

`make-app.sh` signs the app with a stable identifier, so these grants survive rebuilds.

## How it works

```text
 whisper.cpp/                                   examples/live-caption/
 ├── include/whisper.h  ─────── C API ───────►  Sources/CWhisper  (import CWhisper)
 ├── build-static/*.a  ◄── scripts/build-whisper.sh     │ static link (Package.swift)
 └── models/ggml-small.bin ─── make-app.sh copies ─► LiveCaption.app/Contents/Resources/

 Runtime
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │ ScreenCaptureKit SCStream (audio)                                            │
 │  ├─ system audio ─► 16 kHz mono ─► UtteranceBuffer ─┐                        │
 │  └─ microphone   ─► 16 kHz mono ─► UtteranceBuffer ─┤  host-clock timestamps │
 │                                                     ▼                        │
 │                  WhisperTranscriber (actor, one model, Metal)                │
 │                  partial / commit + SegmentTime{start, end}                  │
 │                                                     │                        │
 │ SpeakerResolver ─────── channel + time ──────────► participant               │
 │  (live: mic = You, system = "Others")              │                        │
 │                                                     ▼                        │
 │ TranscriptStore: participants, final turns, one live segment per channel     │
 │                                                     │                        │
 │        menu bar popover  +  floating window (Log | Compact)                  │
 └──────────────────────────────────────────────────────────────────────────────┘

 After Stop (DiarizationQueue; utility priority; never while capture runs):
   system.m4a ─► OfflineDiarizer (FluidAudio, pyannote + VBx, Core ML) ─► speakers.json
   On load:  segments.jsonl + speakers.json ─► SpeakerRelabeler ─► "Speaker 2..N" lines
```

Source layout:

| Folder | Contents |
|---|---|
| `Sources/LiveCaption/Engine` | Audio capture, utterance buffering, whisper calls, offline diarizer (FluidAudio) |
| `Sources/LiveCaption/Engine/SpeakerVision` | Meeting window capture, active-ring detection, name OCR (prototype) |
| `Sources/LiveCaption/Core` | Models, `TranscriptStore`, `SpeakerResolver`, `DiarizationQueue`, `SpeakerRelabeler`, participant layout rules, self-tests |
| `Sources/LiveCaption/Coach` | Coach agents, phrase catalog, meeting note + playbooks, moves, agenda, recap, CLI harness, self-tests |
| `Sources/LiveCaption/UI` | Menu bar popover, overlay panel, `UI/Speaker/` views, `UI/Coach/` panel + hotkey, `UI/Note/` note window |
| `docs/` | UI spec (`DESIGN.md`, `GlassCompact.dc.html`) and README images |

## Meeting coach (⌃⌥K)

**Before the meeting**, write one meeting note in the note window (**Meeting note…** in the popover): goals, your status, risks, questions to raise. A playbook in the note header picks the moves — six built-ins (standup, design review, 1:1, incident, planning, interview) plus your own Markdown files in `~/Documents/Meetings/Playbooks/` (same id replaces the built-in).

**During the meeting**, press **⌃⌥K** for a card with a suggested *move*: Answer, Update, Raise item, Flag risk, Clarify, Push back, Propose, Wrap up. Click a chip to switch moves; Teams keeps focus. The card's outline quotes your own note items ("1. Risk — your risk: warm-up time doubles first requests"), so it never writes your answer. Your own speech auto-marks prep items "likely raised"; one click undoes the mark.

**After the meeting**, the Meetings window's **Recap** button writes `recap.md` next to the transcript: decisions, follow-ups with owners, your promises, and the prep items you didn't raise.

```
Note window ─► NoteStore ─┐
                          ├─ ⌃⌥K: rules suggest a move ─► outline ─► model refines ─► card
transcript ─► Listener ───┘        └─ tracks which items you raised ─► Recap
```

| Agent | Kind | Job |
|---|---|---|
| Listener (`CoachContext`) | rules | The others' talk since you last spoke (or before your last turn), trimmed to ~2,400 chars |
| Move selector | rules | The suggested move from the talk and your open note items (question → Answer, wrap cues → Wrap up, overlapping risk → Flag risk, …) |
| Agenda tracker | rules | Marks note items your own speech covers (≥50 % of content words in a 30 s window); manual clicks always win; saved to `agenda.json` |
| Analyst | on-device model + rules | Their question, key points, options named, and the answer shape (opinion, explain, compare, decide, status, clarify); reads ≤600 chars of your note |
| Planner | rules | The move's outline (or the v1 answer shapes), two stems per step; the item step quotes your note |
| Rephraser | on-device model + rules | 3 short openings to say your own last turn again; or stems to restate their question |
| Guard | rules | Keeps openings ≤ 8 words with one slot, rejects finished sentences, drops points whose words were not said (transcript or note) |
| Recapper | on-device model + rules | `recap.md` per ~2000-char chunk: decisions, follow-ups, promises ("I'll…" found by rule), raised and missed prep items |

| Agent | Kind | Job |
|---|---|---|
| Listener (`CoachContext`) | rules | The others' talk since you last spoke (or before your last turn), trimmed to ~2,400 chars |
| Analyst | on-device model + rules | Their question, key points, options named, and the answer shape (opinion, explain, compare, decide, status, clarify) |
| Planner | rules | 3–4 step outline for the shape, two stems per step from `Coach/PhrasePatterns.swift` |
| Rephraser | on-device model + rules | 3 short openings to say your own last turn again; or stems to restate their question |
| Guard | rules | Keeps openings ≤ 8 words with one slot, rejects finished sentences, drops points whose words weren't said |

- Model: Apple's on-device FoundationModels (macOS 26+, Apple Intelligence on). Nothing leaves the Mac. Without it, the rule-based card still works.
- The rules card shows at once; the model refines it in about 2–7 s.
- Phrase stems follow pattern titles from basicenglishspeaking.com's "100 common phrases and sentence patterns" list; all example sentences are original.
- Try it without a meeting: `.build/debug/LiveCaption --coach-file scripts/fixtures/coach/long-presentation.txt` (add `--rules` to skip the model).
- With a meeting note and a picked move: `.build/debug/LiveCaption --coach-file scripts/fixtures/coach/design-review.txt --note scripts/fixtures/coach/design-review-note.md --move risk --rules`.
- Recap a saved meeting: `.build/debug/LiveCaption --recap scripts/fixtures/coach/recap-meeting --write`.

## Developer commands

```sh
swift build                                                    # debug build
.build/debug/LiveCaption --selftest                            # logic tests (no XCTest without Xcode)
mkdir -p /tmp/lc && .build/debug/LiveCaption --snapshot /tmp/lc   # render the UI to PNGs
LIVE_CAPTION_MODEL=../../models/ggml-small.bin \
  .build/debug/LiveCaption --transcribe-file ../../samples/jfk.wav   # transcribe a file, no permissions needed
LIVE_CAPTION_MODEL=../../models/ggml-small.bin \
  .build/debug/LiveCaption --transcribe-file clip.wav --realtime > run.jsonl   # feed the file through the live pipeline at 1x speed
python3 scripts/compare-transcript.py run.jsonl ref.txt         # coverage, duplicates, out-of-order vs. a reference text
LIVE_CAPTION_MODEL=../../models/ggml-small.bin \
  .build/debug/LiveCaption --e2e-meeting clip.wav /tmp/e2e        # file -> engine -> saved meeting -> Meetings window PNGs, E2E PASS/FAIL
.build/debug/LiveCaption --diarize ~/Documents/Meetings/<folder>  # rerun speaker separation, print turns + label preview (no files changed)
.build/debug/LiveCaption --coach-file scripts/fixtures/coach/me-rambled.txt  # reply coach on a text transcript
.build/debug/LiveCaption --probe-speaker --list                # list meeting windows
.build/debug/LiveCaption --probe-speaker --seconds 60          # print the detected active speaker every 0.5 s
open build/LiveCaption.app --args --autostart                  # launch and start captions at once
```

Without Xcode, the SwiftUI macros `@State`, `#Preview` and `@Entry` don't compile. Use `@Bindable`, `@StateObject` and `@Environment` instead.

## Privacy

- Audio is transcribed and diarized on the device. Nothing is uploaded. (The diarizer's models download once, on the first separation after setup.)
- Call audio is saved — `mic.m4a` / `system.m4a`, on by default, switchable in the popover — so speakers can be told apart after the meeting; others on the call may need to consent. It lives in the meeting folder, expires with the meeting's retention, and is deleted with the meeting.
- Meeting transcripts are saved under `~/Documents/Meetings`. Drafts are deleted after 7 days. Delete any meeting from the Meetings window.
- The reply coach and the recap run Apple's on-device model; the transcript and the note are not sent anywhere.
- The meeting note, agenda and recap stay in `~/Documents/Meetings` next to the transcripts.
- The speaker probe reads meeting window pixels in memory. It writes frames to disk only with `--dump`, which is meant for calibration.

## AI disclosure

This example was developed with substantial help from AI coding assistants (Claude Code and others). It lives in a personal fork and is not part of upstream whisper.cpp.
