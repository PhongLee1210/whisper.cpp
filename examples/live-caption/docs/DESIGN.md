# Live Caption — UI Design Specification

## 1. Product direction

A minimal, native macOS live-caption utility for meetings. The interface uses a compact **Liquid Glass** aesthetic: glass on controls only, solid and legible surfaces for content, no decoration. The app captures system audio (**Them**) and microphone audio (**Me**) separately and presents labeled captions in a floating overlay visible only on the local screen.

### Principles

1. **One primary action:** Start or Stop captioning.
2. **Read first:** Captions take priority over decoration and controls.
3. **Two clear sources:** Preserve distinct `Them` and `Me` marks.
4. **Stable layout:** Incoming captions must not cause the window to jump or resize unexpectedly.
5. **Minimal configuration:** The only appearance controls are caption font size and background opacity (for readability). No model picker, language picker, translation switch, theme switcher, or advanced settings panel.
6. **Honest feedback:** Each source shows what its pipeline is actually doing (listening, recognizing, transcribing, final, no audio).
7. **Glass for controls, not content:** Liquid Glass (macOS 26+) is one layer deep and only on buttons. Captions sit on a dark, dimmed surface. Every glass surface has a macOS 15 fallback with the same layout.

## 2. Visual language

### Popover colors (follow Light/Dark)

The popover has no custom background: it uses the system window background of `MenuBarExtra(.window)`, so it follows Light/Dark, Increase Contrast and Reduce Transparency. Text uses the semantic `.primary` / `.secondary` styles. Fixed colors are limited to accents (`DesignTokens`, `DesignTokens.Popover`):

| Token | Light | Dark | Use |
|---|---|---|---|
| `primary` / `Popover.accent` | `#1687E8` | `#1687E8` | Start/Stop fill, slider tint. 3.7:1 on white: fills and icons only, never small text |
| `Popover.accentSymbol` | `#0B5FB0` | `#7CC0FF` | Symbol of an "on" toggle (6.4:1 on white) |
| `Popover.meSymbol` | `#0F6B56` | `#6FDCBF` | Me toggle symbol (6.4:1 on white) |
| `Popover.errorText` | `#B03A3A` | `#FF8A80` | Permission and capture errors |
| `success` | `#18856C` | `#18856C` | Running status dot |

### Overlay colors (always dark)

The overlay stays dark in both appearances: white text over a dimmed dark surface reads best over any meeting video. Ratios are against the opaque surface (`DesignTokens.Overlay`):

| Token | Hex | Contrast | Use |
|---|---|---|---|
| `surface` | `#12181F` | — | Caption surface, over a `.hudWindow` behind-window blur |
| `text` | `#FFFFFF` | 17.9:1 | Caption text (partial text at 60%: 7.0:1) |
| `secondaryText` | `#9FB0C2` | 8.0:1 | Listening hint, idle badge |
| `them` | `#7CC0FF` | 9.2:1 | Them badge |
| `me` | `#6FDCBF` | 10.8:1 | Me badge |
| `error` | `#FF8A80` | 7.8:1 | No audio signal |
| `stroke` | white 14% | — | 1 pt inner border |

**Opacity floor.** At 40% surface alpha over a white shared slide, white text drops to 2.5:1; at 70% it is 6.6:1. The Background Opacity setting keeps its 40–100% range, but `CaptionAppearance.surfaceAlpha(forOpacity:)` maps it onto a surface alpha of **0.70–1.00**, so caption text never falls below 4.5:1. With Reduce Transparency on, the surface is fully opaque.

Do not use neon glow, animated gradients, decorative waveforms, or drop shadows (the overlay panel has `hasShadow = false`; depth comes from the 1 pt stroke and glass highlights only).

### Typography and spacing

- macOS system font (San Francisco) and SF Symbols only; no bundled fonts or custom icons.
- Popover status: 13 pt semibold. Messages: 12 pt. Slider values: 12 pt, monospaced digits.
- Caption text: medium weight, **16 pt default**, user-adjustable 14–28 pt, line height from `captionLineHeight(size:)`.
- Icon buttons (`DesignTokens.Control`): 32 pt circles, 15 pt medium symbols, 4 pt gap inside a group. Pointer-sized, not touch-sized.
- Spacing scale: 4 / 8 / 12 / 16 / 24 pt.

## 3. Screen A — Menu bar popover

### Purpose

One compact control surface, opened from the menu bar icon. Width **272 pt**; height about 160 pt, growing only for a message. The app runs as a menu bar utility (`LSUIElement = true`) with no Dock icon.

### Layout

```text
┌────────────────────────────────┐
│ ● Live                       ⏻ │  header: status dot + text, Quit
│ (■ 👁)                 (🔊 🎤) │  group A: run, overlay │ group B: sources
│ Turn on Them or Me to start.   │  message slot (only when needed)
│ ────────────────────────────── │
│ ᴀA ──────●──────────────  16 pt│  caption font size
│ ◐  ─────────────────●───   90% │  caption background opacity
└────────────────────────────────┘
```

Padding 12 pt, 10 pt between rows. Group A (actions on captioning) sits on the leading edge where the eye starts; group B (what is captured) on the trailing edge, a separate shape. On macOS 26 each group is a `GlassEffectContainer` whose glass circles blend into one capsule; on macOS 15 it is a `.quaternary` capsule with solid button fills.

### Controls and behavior

Every control is icon-only, so each has a `.help` tooltip and an `accessibilityLabel` with the same words. State is shown by the symbol itself (eye / eye.slash, mic / mic.slash), the tint, and the accessibility value, never by color alone.

| Control | Symbol | Tooltip / label | Behavior | Default |
|---|---|---|---|---|
| Run | `play.fill` / `stop.fill`, spinner while busy | Start captions, Stop captions, Starting…, Stopping…, Try again, Retry | `store.toggleCapture()` in every state. Prominent (accent-tinted glass). | Stopped on first launch |
| Overlay | `eye` / `eye.slash` | Show overlay | Shows or hides captions without stopping capture. | On |
| Them | `speaker.wave.2` / `speaker.slash` | Them · System audio | Enables system-audio capture. | On |
| Me | `mic` / `mic.slash` | Me · Microphone | Enables microphone capture. | On |
| Font size | `textformat.size` + slider | Caption font size | 14–28 pt, 1 pt steps; overlay updates immediately. | 16 pt |
| Opacity | `circle.lefthalf.filled` + slider | Caption background opacity | 40–100%, 5% steps; mapped to the 0.70–1.00 surface alpha. | 90% |
| Quit | `power` | Quit Live Caption (⌘Q) | Stops capture, releases resources, exits. | — |

**Rules:**

- Run is disabled when both sources are off; the message slot says "Turn on Them or Me to start."
- During startup or shutdown the run button shows a small spinner and ignores repeated presses.
- Permission needed: the status reads "Permission required", the message slot names the setting and offers **Open System Settings**; the run button becomes "Try again".
- Capture failed: the message slot shows the error with ⚠; the run button becomes "Retry".
- The message slot takes no space when empty.
- Switching sources while running affects only that source; the other continues.
- Appearance changes never restart capture or reload the model.
- Persist source toggles, overlay visibility, the transcript and coach drawer state, the overlay's bottom-center anchor, font size, and background opacity. Do not persist a forced running state across relaunches.
- The menu bar icon (`captions.bubble` / `captions.bubble.fill`) shows running state without relying on color.
- After Stop, the message slot shows the meeting just saved: "Saved draft · 12 min" (or ★ "Kept · 12 min"), a title field (Return renames and keeps it), and **Keep** / **Meetings…** buttons. The row disappears on the next Start. A meeting where nothing was said is not saved, so no row appears.
- If the meeting cannot be written to disk, the message slot shows "Can't save this meeting: …" in the failure style. Captioning keeps running.

## 4. Screen B — The one caption window

### Purpose

A single floating window anchored to the bottom center of the screen, above meeting windows: an optional body (transcript, coach drawer, or both), a 44 pt header, and a fixed-height live slot. **Do not assume the window is automatically hidden from screen shares:** verify per app and capture mode.

### Geometry

- One window, four states, driven by two persisted booleans: `showsTranscript` and `showsCoach` (both off is the bar). The meeting note and Meetings windows stay separate.
- Width **760 pt**, clamped to the visible screen width − 48. Height: inset 6 + header 44 + gap 6 + body 330 (when shown) + gap 6 + live slot (fixed per font size) + inset 6. Every part, gap and inset is accounted for in one place, `OverlayGeometry`, so the content always fits the window exactly.
- A 6 pt transparent margin keeps the glass parts off the window bounds, so Liquid Glass edge highlights are never clipped by the window.
- **Bottom-center anchor.** The only saved position is the bottom-center point (`overlay.anchor`). Every state change grows or shrinks the window upward, so the live slot never moves on screen. Growing is immediate; shrinking waits 0.22 s so the body fades out inside the old frame (immediate with Reduce Motion). The anchor's screen is the one whose full frame holds it, else the nearest: an anchor dropped over the Dock or menu bar stays on its screen and the frame is clamped into the visible area, never moved to the main screen. Screen changes re-clamp the frame.
- The window is **always interactive** (there is no lock). Hide stays one click.
- Dragging: empty header space moves the window through `WindowDragHandle`, an AppKit view behind the header that runs its own mouse-tracking loop (`WindowDragGesture` and `performDrag(with:)` did not move the non-key panel). Buttons sit above it, so they always win over the drag. No resize edges: the body height is fixed and the slot follows the font size.

### Glass parts

- One `GlassEffectContainer` (macOS 26): the header, live slot, transcript and coach are separate glass shapes with `glassEffectID`s, so state toggles morph instead of popping. Tinted dark glass with the existing alpha floor (`SpeakerTokens.surfaceAlpha`, ≥ 0.6) keeps captions readable over video.
- macOS 15 and Reduce Transparency keep the HUD-material fallback (`SpeakerSurface`).
- 6 pt gaps between parts, 18 pt corner radius, 1 pt inner stroke, no shadow.

### Header (44 pt)

- Live status + elapsed time: "Live 12:04" while running, "Stopped 34:12" after.
- Speaker color key: a 10 × 3 pt rule + name per live speaker (Others, You). Click a key to filter the transcript to that speaker.
- Controls: Pause / Stop while running. After Stop the window stays in its current state and the controls become **Open in Meetings**; Hide closes it.
- Transcript toggle, coach toggle (⌃⌥K), Hide.
- Empty header space drags the window.

### Live slot (fixed height)

- Height = two live lines at the caption font size, plus the previous final line when the transcript is hidden (with it shown, older lines live in the transcript).
- While waiting for the first words, the slot is compact (38 pt) and shows an icon-only listening cue: a small waveform breathing through the variable-color symbol effect (static with Reduce Motion). It grows once, not per word, when the first caption lands.
- Text is bottom-aligned and clipped at the top with a short fade, so the newest words are always visible and older words scroll out the top.
- Interim words dimmed (0.55), no cursor. The live turn's final text lands in the transcript as segments finalize.

### Transcript panel

- Rows: a 3 pt speaker-color rule (the only per-turn mark), final text, time as the row's tooltip (no per-row hover state: it caused multi-second stalls while scrolling). 10 pt gap on speaker change, 2 pt within a run. Final text only, so the transcript changes per segment, never per word.
- While following, new lines pin to the bottom without animation (the animated `scrollTo` on every resize was the jitter source). Scrolling up stops following and shows a **"N new lines ↓"** pill ("Jump to live" until a line arrives). It counts committed lines, not turns, and the count resets whenever following resumes: by the pill or by scrolling back to the bottom. The pill has a solid dark backing so it reads over the text. The Meetings window keeps its "Jump to live" wording.
- Hover toolbar at the panel's top-right: search, copy. The search field keeps the panel key only while it is open (`CaptionPanel.canBecomeKey`).

### Coach drawer (⌃⌥K)

- Inside the window: 290 pt beside the transcript, full width when alone, scrollable, card content unchanged (§4d). The hotkey works from any app without stealing focus and shows the window if hidden.

## 4b. Screen C — Meetings window

### Purpose

Browse, rename, keep, export and delete saved meetings. Opened from **Meetings…** in the popover (`Window("Meetings", id: "meetings")`, 900 × 560 default, 720 × 440 minimum).

### Layout

```text
┌ Sidebar ───────────────┬ Detail ──────────────────────────── [★][⧉][📁][⟲][👥][🗑] ┐
│ ● Recording…    09:32  │ Roadmap review                     (title field)               │
│ Today                  │ 21 Dec 2026 at 09:32 · 42 min · You, Speaker 2,     │
│   Status sync  ★  ⚠︎   │ ┌ ⟳ Separating speakers. Labels update when done. ┐ │
│   Design chat    30%   │ │ ME You                                      0:00 │ │
│   Roadmap review  ★    │ │ S2 Speaker 2                                0:06 │ │
│   09:32 · 42 min       │ │ ───────────── gap 0:09 ─────────────              │ │
│ Yesterday              │ └──────────────────────────────────────────────┘ │
│   Sun 20 Dec 15:05     │                                                            │
│   15:05 · 25 min  6d   │                                                            │
│ Earlier                │                                                            │
└────────────────────────┴──────────────────────────────────────────────────────────────────┘
```

### Behavior

- Sidebar sections: Today / Yesterday / Earlier, newest first. A row shows the title, start time and duration, ★ when kept, otherwise "Expires in Nd" (or "Expires today"; abbreviated "6d" in the diagram), and "Interrupted" when the app quit mid-meeting.
- Speaker separation: after Stop, the meeting's saved audio is diarized in the background (one job at a time, utility priority, never while capture runs). While queued or running the row appends "· Separating speakers… 30%"; a failure appends "· ⚠︎" (help text "Couldn't separate speakers"). The detail shows a quiet banner with a spinner while running, and a warning banner with **Retry** after a failure. Done meetings show Speaker 2/3/4… on the participant line and in the transcript.
- While capturing, the current meeting is pinned on top as "Recording…". Selecting it shows the live transcript, read-only. When it stops, it moves into the list as a saved meeting.
- Detail: the title is editable; Return commits it and marks the meeting kept. Below it: date, duration, participants (relabelled when diarized), then the transcript (`TranscriptList(isLive: false)`, the same rows as the live log) with gap rows "── gap m:ss ──".
- Toolbar (saved meeting selected only): Keep, Copy as Markdown, Reveal in Finder, Recap (writes recap.md), Separate Speakers Again (needs saved audio and no job running; deletes `speakers.json` and re-queues), Delete (confirmation dialog). The current recording can't be deleted.
- Only the selected meeting's transcript is loaded. The list reads only each `meta.json`.

### Storage and retention

- `~/Documents/Meetings/<yyyy-MM-dd_HHmm_xxxx>/` per meeting: `meta.json` (title, start, end, kept, interrupted, participants, model, diarization state; written atomically) and `segments.jsonl` (one line per finalized caption or capture gap, appended as it is committed, so a crash loses at most the line being transcribed). The coach adds `note.md` (the meeting note, attached at captions start), `agenda.json` (which note items were raised) and, on demand, `recap.md`.
- `speakers.json` (the diarizer's voice turns) is written once, after separation succeeds — before the meta flips to done, so a crash in between simply reruns. `segments.jsonl` is never rewritten: relabelling happens on load (`SpeakerRelabeler`), so it can be undone and rerun by deleting the sidecar.
- Call audio is saved as `mic.m4a` / `system.m4a` (16 kHz mono AAC, "Save meeting audio" on by default) so speakers can be told apart after the meeting; it expires with the meeting and is deleted with it. The diarizer's models (~21 MB) download once into Application Support.
- New meetings are **drafts**. Drafts older than 7 days are deleted at the next launch. Renaming or pressing Keep makes a meeting **kept**; kept meetings are never deleted automatically.
- At launch, before any capture: meetings without an end time are closed as Interrupted (end = last recorded line), then expired drafts are purged, then interrupted diarization jobs (`pending`/`running` on disk) are re-queued — never while capture runs.

## 4c. Screen D — Meeting note window

### Purpose

Write the meeting note before the meeting: goals, your status, risks, questions to raise. The coach reads this note, and a playbook named in its header picks the card's moves. Opened from **Meeting note…** in the popover (\`Window("Meeting note", id: "note")\`, 540 × 620 default).

### Layout

```text
┌ Meeting note ─────────────────────────────────────────────────┐
│ [Design review ▾] [⧉ Insert template]              [🗑 Clear] │
│ ───────────────────────────────────────────────────────────── │
│ # Goals                                                        │
│ - Recommend one option for the sync service                    │
│ # Risks                                                        │
│ - Warm-up time doubles first requests                          │
│ ───────────────────────────────────────────────────────────── │
│ ⓘ Saved automatically. Design review · 3 items · the coach…   │
└────────────────────────────────────────────────────────────────┘
```

### Behavior

- One Markdown draft, \`~/Documents/Meetings/note-draft.md\`, saved 0.5 s after the last keystroke. It survives the meeting (recurring meetings reuse it) until Clear.
- The playbook picker writes the note's first line (\`playbook: <id>\`): one source of truth for which playbook the coach uses.
- "Insert template" copies the playbook's template section into the note; a non-empty note is asked first.
- When captions start, the note is also attached to the meeting folder as \`note.md\` and kept in sync while captions run.
- Playbooks: six built-ins (standup, design review, 1:1, incident, planning, interview). Markdown files in \`~/Documents/Meetings/Playbooks/\` override a built-in with the same id; a file without front matter becomes a generic playbook named after the file.

## 4d. Coach card (⌃⌥K): moves and note items

The reply coach card (the overlay's coach drawer: 290 pt beside the transcript, full width alone) gains a chip row and a note strip above the v1 sections. Chips wrap onto more lines rather than scroll, so every move stays visible; ✕ closes the drawer (same as ⌃⌥K and the header toggle), ⟳ rebuilds the card, and a drawer restored open at launch builds its card on appear:

```text
┌ Reply coach                          last 29 s · on-device  ⟳  ✕ ┐
│ ●Answer  Clarify  Flag risk  Push back  Propose  Wrap up        │
│ YOUR NOTE                                                        │
│ ✓ Warm-up time doubles first requests                            │
│ ○ Who owns the migration script?                                 │
│ THEY ASKED   And who owns the migration script?                 │
│ … key points, outline with stems, say-it-again (v1 sections) …  │
└──────────────────────────────────────────────────────────────────┘
```

- Chips: the playbook's moves; the suggested one carries a dot, the current one is filled. A click rebuilds the card for that move; the panel never takes focus from the meeting app (the hosting view accepts the first mouse).
- The suggested move is picked by rules, in order: a question put to you → Answer; wrap cues in the last 60 s → Wrap up; an open note item overlapping the last 90 s of talk → Flag risk or Raise item with that item; vague-term cues → Clarify; otherwise the playbook's default. Push back is only ever picked.
- Each move's outline quotes your own note item ("1. Risk — your risk: warm-up time doubles first requests"); the card never invents content.
- Note strip: up to 3 open items, risks first. Your own speech auto-marks an item "likely raised" (at least half its content words within a 30 s window of your talking); one click undoes the mark, a click on an open item marks it raised. Marks are saved to \`<meeting>/agenda.json\`.
- The note adds at most 600 characters to the model's input, keeping the 4k context.

## 4e. Recap

After the meeting, the Meetings window's **Recap** button writes \`<meeting>/recap.md\`:

- Decisions, follow-ups with owners, and your promises. The model summarizes the transcript one chunk at a time (~2000 chars, cut at turn boundaries); your own "I'll…" sentences are found by rule; every model line is grounded against the transcript and deduplicated across chunks. There is no second model pass.
- The prep items you raised (with timestamps) and the ones you did not raise.
- Re-running overwrites the file. Progress shows per chunk ("Recap · chunk 3 of 7"); the recap appears as a card above the transcript.

## 5. Interaction states

| State | Run button | Status text | Message slot | Overlay |
|---|---|---|---|---|
| Stopped | ▶ Start captions | Stopped | — | Hidden |
| No source on | ▶ disabled | Stopped | Turn on Them or Me to start. | Hidden |
| Starting | spinner, Starting… | Starting… | — | Hidden |
| Running | ■ Stop captions | Live | — | Visible if enabled |
| Stopping | spinner, Stopping… | Stopping… | — | Clears after stop |
| Permission needed | ▶ Try again | Permission required | Setting name + Open System Settings | Hidden |
| Capture failed | ▶ Retry | Capture stopped | ⚠ error message | Hidden or last safe text cleared |

Use native macOS permission prompts where available. Never claim capture is running until the pipeline has started successfully.

## 6. Swift implementation

### Framework choices

- **SwiftUI:** Popover, icon buttons, caption rows, hover toolbar, and design tokens.
- **Liquid Glass (macOS 26+):** `glassEffect(_:in:)`, `GlassEffectContainer`, `.regular.tint(_:).interactive()`, all behind `if #available(macOS 26, *)` in `GlassControls.swift`. The deployment target is macOS 15, where the same controls use `.quaternary` and solid fills.
- **AppKit:** Borderless, non-activating floating `NSPanel`, window level, bottom-center anchor bookkeeping, Space/full-screen collection behavior.
- **ScreenCaptureKit:** System audio and microphone capture on supported macOS versions.
- **whisper.cpp C API:** Shared model context and separate inference state per source; inference scheduling is independent of UI rendering.
- **Observation:** `@Observable` store for app state, captions, and capture status.
- **AppStorage:** Font size (`caption.fontSize`) and background opacity (`caption.backgroundOpacity`). Toggles and overlay position persist through `UserDefaults` in `CaptionStore`.

### Suggested component tree

```text
LiveCaptionApp
├── MenuBarExtra (.window, follows system appearance)
│   └── ControlPopoverView
│       ├── header: status dot + text, Quit (⌘Q)
│       ├── GlassGroup A: run button, GlassIconToggle overlay
│       ├── GlassGroup B: GlassIconToggle Them, GlassIconToggle Me
│       ├── message slot (only when needed)
│       └── CompactSliderRow × 2 (@AppStorage)
├── OverlayPanelController (AppKit, one window, bottom-center anchor)
│   └── OverlayHostingView (accepts first mouse)
│       └── SpeakerOverlayRoot (SwiftUI; all sizes from OverlayGeometry)
│           ├── bodyRow (optional, 330 pt): TranscriptPanel + CoachDrawer
│           ├── OverlayHeader (44 pt, WindowDragHandle, color key, controls)
│           └── LiveSlot (fixed height, bottom-aligned, top fade)
├── GlassControls: GlassGroup, GlassIconToggle, GlassIconButtonStyle
└── CaptionStore (@Observable)
    ├── status, source toggles, overlay toggles
    └── CaptionFeed × 2 (@Observable: lines, partial, activity)
```

### Color token example

```swift
enum DesignTokens {
    enum Popover {
        static let width: CGFloat = 272
        static let accent = primary                                  // #1687E8
        static let accentSymbol = Color.dynamic(light: 0x0B5FB0, dark: 0x7CC0FF)
    }
    enum Control { static let size: CGFloat = 32; static let symbolSize: CGFloat = 15 }
    enum Overlay {
        static let surface = Color(hex: 0x12181F)
        static let them = Color(hex: 0x7CC0FF)
        static let me = Color(hex: 0x6FDCBF)
    }
}
```

### Engineering considerations

- Update only changed caption rows; never recreate the `NSPanel` for each transcription event. Transcription state (`CaptionFeed`, per source) is separate from presentation settings (`@AppStorage`).
- Keep audio capture and Whisper inference off the main actor; publish UI state changes on the main actor.
- Use a bounded caption history and avoid per-frame waveform animations.
- Keep permission handling, capture state, and overlay visibility separate to avoid contradictory UI states.
- `--snapshot <dir>` renders PNGs offscreen. `cacheDisplay` cannot flatten Liquid Glass (and drops nearby content with it), so snapshots set `forcesGlassFallback` and show the macOS 15 controls; verify real glass in the running app.
- Test full-screen Teams/Meet, multiple Spaces, multiple monitors, screen sharing, sleep/wake, microphone unplugging, and permission revocation.

## 7. Accessibility

- Caption text stays at or above **4.5:1** at every opacity setting (opacity floor, §2). Small accent text uses the 6.4:1 symbol shades, never `#1687E8`.
- Every icon-only control has a `.help` tooltip and a VoiceOver label with the same words, plus a value ("On"/"Off") and the selected trait for toggles.
- Keyboard: Tab reaches every popover control, Space activates, Escape dismisses, ⌘Q quits.
- Do not communicate state through color alone: symbols change shape (play/stop, eye/eye.slash, mic/mic.slash).
- Respect Light/Dark, Increase Contrast and Reduce Transparency (opaque overlay surface; system-adapted glass), and Reduce Motion (no badge pulse, no toolbar fade).

## 8. Out of scope

No user-facing model selection, language detection settings, translation controls, theme picker, waveform visualizer, audio recording, onboarding wizard, or multi-page preferences window. Transcript history and export are limited to the Meetings window (§4b): Markdown copy only, no other formats, no search across meetings, no cloud sync.

The model (`ggml-small.bin`) and language/transcription configuration remain internal implementation defaults, not UI options. Changes to those defaults require an app update or developer configuration rather than additional user controls.

## 9. Acceptance criteria

- [ ] User can start and stop captions with one obvious button.
- [ ] `Them` and `Me` are independently enabled or disabled.
- [ ] All popover actions fit in one row; the popover is 272 pt wide and about 160 pt tall without a message.
- [ ] Captions appear in a compact, readable, dark floating panel that sizes to its content.
- [ ] Caption text stays at or above 4.5:1 at every Background Opacity value.
- [ ] Progress shows as badge states (Listening, Processing, Transcribing, Final, Error), never as status rows.
- [ ] The overlay grows upward from its bottom-center anchor without flicker; the live slot never moves on a state change.
- [ ] Font Size (14–28 pt) and Background Opacity (40–100%) update the overlay immediately, persist across relaunches, and never restart capture.
- [ ] User can hide the overlay from the header and show it from the popover, and toggle the transcript and coach drawer from the header or ⌃⌥K.
- [ ] Overlay position and width persist across app relaunches.
- [ ] No model, language, translation, or theme customization is visible.
- [ ] Permission denial and capture failure have clear recovery paths.
- [ ] Same layout on macOS 15 (materials) and macOS 26 (Liquid Glass); popover correct in Light and Dark.
- [ ] Full-screen and screen-sharing behavior is verified on the target macOS build.
- [ ] Force-quit during a meeting, relaunch: the meeting shows Interrupted and every committed line is present.
- [ ] Stop mid-sentence: the last sentence is saved.
- [ ] Sleep or switch audio output during a meeting: one meeting record, with a gap row.
- [ ] A draft older than 7 days is gone after relaunch; kept meetings are never purged.
- [ ] Meetings window closed: idle CPU unchanged. A 1-hour meeting opens in under 200 ms.
