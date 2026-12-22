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
│ (■ 👁 🔒)              (🔊 🎤) │  group A: run, overlay, lock │ group B: sources
│ Turn on Them or Me to start.   │  message slot (only when needed)
│ ────────────────────────────── │
│ ᴀA ──────●──────────────  16 pt│  caption font size
│ ◐  ─────────────────●───   90% │  caption background opacity
└────────────────────────────────┘
```

Padding 12 pt, 10 pt between rows. Group A (actions on captioning) sits on the leading edge where the eye starts; group B (what is captured) on the trailing edge, a separate shape. On macOS 26 each group is a `GlassEffectContainer` whose glass circles blend into one capsule; on macOS 15 it is a `.quaternary` capsule with solid button fills.

### Controls and behavior

Every control is icon-only, so each has a `.help` tooltip and an `accessibilityLabel` with the same words. State is shown by the symbol itself (eye / eye.slash, lock / lock.open, mic / mic.slash), the tint, and the accessibility value, never by color alone.

| Control | Symbol | Tooltip / label | Behavior | Default |
|---|---|---|---|---|
| Run | `play.fill` / `stop.fill`, spinner while busy | Start captions, Stop captions, Starting…, Stopping…, Try again, Retry | `store.toggleCapture()` in every state. Prominent (accent-tinted glass). | Stopped on first launch |
| Overlay | `eye` / `eye.slash` | Show overlay | Shows or hides captions without stopping capture. | On |
| Lock | `lock` / `lock.open` | Lock overlay | Locked: click-through. Unlocked: drag, resize, hover toolbar. | On |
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
- Persist source toggles, overlay visibility, lock state, overlay position and width, font size, and background opacity. Do not persist a forced running state across relaunches.
- The menu bar icon (`captions.bubble` / `captions.bubble.fill`) shows running state without relying on color.
- After Stop, the message slot shows the meeting just saved: "Saved draft · 12 min" (or ★ "Kept · 12 min"), a title field (Return renames and keeps it), and **Keep** / **Meetings…** buttons. The row disappears on the next Start. A meeting where nothing was said is not saved, so no row appears.
- If the meeting cannot be written to disk, the message slot shows "Can't save this meeting: …" in the failure style. Captioning keeps running.

## 4. Screen B — Floating caption overlay

### Purpose

A compact, readable caption surface that floats above meeting windows. **Do not assume the window is automatically hidden from screen shares:** verify per app and capture mode.

### Layout

Compact subtitles, not a dashboard: one dark surface, one row per source with something to show, a round source badge to the left of the text.

```text
                         ( A−  A+  🔒  ⊘ )   ← hover toolbar (unlocked only)
┌────────────────────────────────────────┐
│ (🔊) Let's review the release plan for │  ← final text
│      tomorrow. Can everyone confirm    │  ← partial, 60% opacity
│ (🎤) I'll send the updated checklist.  │
└────────────────────────────────────────┘
  idle:  ┌──────────────────────┐
         │ ○ Listening…         │
         └──────────────────────┘
```

### Geometry

- Width **380 pt** by default, minimum **240 pt**.
- Padding **8 pt** vertical × **12 pt** horizontal, **4 pt** between rows, **8 pt** between badge and text. Corner radius **16 pt**. 1 pt inner stroke.
- Source badge: **18 pt** circle, centered on the first caption line; `speaker.wave.2.fill` (Them) or `mic.fill` (Me), 9 pt bold, in the source accent over a 20% accent fill.
- No fixed row heights and no minimum height: the overlay is as tall as its content (toolbar included). It reports its height to the panel controller, which resizes the `NSPanel` with the bottom edge fixed, so it grows upward away from meeting controls.
- Growth applies immediately so text is never clipped. Shrinking waits 1.2 s, so a row that disappears and comes back does not make the panel bounce.
- Line cap per source: **3 lines** when one row is shown, **2 lines** when both are. The overlay is also capped at 40% of the screen height.
- When text exceeds the cap, drop older content in whole units: all recent lines, then only the latest line, then the newest words with earlier words removed two at a time, behind a leading `…`. Never cut mid-line.
- Default position: lower-center of the current display, 96 pt above the Dock area. The saved position is restored on launch.
- Locked: no chrome, pointer events pass through. Unlocked: a 28 × 4 pt grab bar (white, 35%) centered in the top padding; the window can be dragged.
- Width is user-resizable by dragging the left or right edge (240 pt to the screen width, persisted as `overlay.width`). Height is never user-resizable: it follows the content.

### Hover toolbar (unlocked only)

- Appears above the caption box, right-aligned, 6 pt gap, while the pointer is over the panel; hides 0.4 s after the pointer leaves (re-entry cancels the hide). Fades in 0.15 s; no animation with Reduce Motion.
- Four 28 pt icon buttons in one glass group (macOS 15: over a dark capsule): **Smaller text** (`textformat.size.smaller`), **Larger text** (`textformat.size.larger`), each 1 pt and disabled at the range limit; **Lock overlay** (`lock`); **Hide overlay** (`eye.slash`).
- Rendered in dark color scheme so secondary symbols stay light on the dark overlay.
- One click acts even though the panel never activates the app (`OverlayHostingView.acceptsFirstMouse`).

### Pointer and cursor (unlocked only)

| Region | Hover cursor | During operation |
|---|---|---|
| Hover toolbar (`passthroughRect`) | Arrow; clicks go to the SwiftUI buttons | No move or resize starts here |
| Left / right 6 pt edge | `NSCursor.frameResize(position: .left / .right, directions:)`; arrows show `.outward` at minimum width, `.inward` at maximum, otherwise both | Same resize cursor; the opposite edge stays fixed |
| Everywhere else | `NSCursor.openHand` | `NSCursor.closedHand` while moving |
| Outside the overlay, or operation ended outside | Default arrow restored | — |

- One AppKit view (`OverlayInteractionView`) wraps the SwiftUI content, receives every mouse event while unlocked, and decides the cursor for every point. The only exception is the toolbar: SwiftUI reports the toolbar's frame, the controller converts it into the interaction view's coordinates as `passthroughRect`, and `hitTest` hands clicks inside it to the hosting view.
- The tracking area is `.activeAlways`, because the non-activating panel's app is rarely frontmost. Its enter/exit events also drive the toolbar's hover state. The same cursor is never set twice in a row, which avoids flicker.
- Locked: the panel ignores mouse events (click-through), so there is no cursor feedback, dragging, resizing or toolbar.
- No timestamps, decorative icons, or headers in the overlay.

### Row visibility

| Situation | Overlay shows |
|---|---|
| Both sources have text | Two rows |
| One source enabled, or only one has text | One row |
| Source silent after speaking | Its last final caption for **15 s**, then the row collapses |
| Speech detected, no words yet | Row with a pulsing badge and no text |
| Source has no audio for 3 s | Row with a ⚠ badge and `No audio signal` (replaced by captions once they arrive) |
| Nothing to show | One compact `○ Listening…` line |

### Inline status

The source badge carries the status; there are no status rows.

| State | Meaning (engine) | Badge |
|---|---|---|
| Listening | Audio arrives, no speech above the voice threshold | Source symbol in secondary text color over a faint white fill, static |
| Processing | Speech detected, Whisper has not returned text yet | Accent symbol, subtle pulse |
| Transcribing | Partial text on screen, still changing | Accent symbol; partial text at 60% opacity |
| Final | Latest text committed | Accent symbol at 45%; text at full opacity |
| Error | No audio buffers from this source for 3 s | `exclamationmark.triangle.fill` in error color over an error-tinted fill |

- The badge has a tooltip with the state; it is hidden from VoiceOver because the row already reads "Them: <text>" or the state.
- Only Processing animates (SF Symbol pulse), and only while speech is being decoded; it is off with Reduce Motion. Listening is static, because an animation that runs for a whole meeting costs CPU/GPU for no information.
- Partial text follows the final text in the same paragraph; committing only changes its opacity, so nothing jumps.
- A partial update re-renders only its own row. The container observes only each feed's `hasText` and `activity`.
- Pipeline failures (permission, capture stopped) are shown in the popover; the overlay hides.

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

The reply coach card (dark, 380 pt, non-activating panel) gains a chip row and a note strip above the v1 sections:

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
- **AppKit:** Borderless, non-activating floating `NSPanel`, window level, drag behavior, click-through (`ignoresMouseEvents`), toolbar hit-test passthrough, Space/full-screen collection behavior.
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
│       ├── GlassGroup A: run button, GlassIconToggle overlay, GlassIconToggle lock
│       ├── GlassGroup B: GlassIconToggle Them, GlassIconToggle Me
│       ├── message slot (only when needed)
│       └── CompactSliderRow × 2 (@AppStorage)
├── OverlayPanelController (AppKit, owns OverlayHoverState)
│   └── OverlayInteractionView (cursor, move, resize, toolbar passthrough)
│       └── OverlayHostingView (accepts first mouse)
│           └── CompactCaptionOverlay (SwiftUI, reports height and toolbar frame)
│               ├── OverlayToolbar (unlocked + hovered)
│               ├── ListeningHint (nothing to show)
│               └── CaptionRow × 0–2 (each observes its own CaptionFeed)
│                   ├── SourceBadge (status)
│                   └── CappedHeight { ViewThatFits candidates }
│   CaptionLayout: overlay spacing and geometry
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
- Do not communicate state through color alone: symbols change shape (play/stop, eye/eye.slash, lock/lock.open, mic/mic.slash).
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
- [ ] The overlay resizes upward with its bottom edge fixed, without flicker, including when the hover toolbar appears.
- [ ] Font Size (14–28 pt) and Background Opacity (40–100%) update the overlay immediately, persist across relaunches, and never restart capture.
- [ ] User can hide/show and lock/unlock the overlay from the popover, and lock, hide or resize text from the hover toolbar.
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
