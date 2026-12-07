# Live Caption

A macOS menu bar app that shows live captions for meetings. It transcribes system audio (**Them**) and your microphone (**Me**) on your Mac with whisper.cpp; audio never leaves the machine.

Requirements: macOS 15+, Apple Silicon, Xcode Command Line Tools, CMake.

## Start the app

Run from `whisper.cpp/examples/live-caption`:

```sh
# 1. Build whisper.cpp as static libraries (one time, about 2 min)
./scripts/build-whisper.sh

# 2. Download the speech model (one time, 466 MB)
sh ../../models/download-ggml-model.sh small

# 3. Build the app
./scripts/make-app.sh

# 4. Launch it
open build/LiveCaption.app
```

Click the captions icon in the menu bar, then **Start Captions**. On first start, macOS asks for:

- **Screen & System Audio Recording**, for "Them". This permission is needed even when only "Me" is on.
- **Microphone**, for "Me".

`make-app.sh` signs with a stable identifier-only requirement, so these grants survive rebuilds. (Builds made before this change need one re-grant.)

## How it connects to whisper.cpp

```text
 whisper.cpp/                                   examples/live-caption/
 ├── include/whisper.h  ─────── C API ───────►  Sources/CWhisper  (module: import CWhisper)
 ├── ggml/include/                                      │
 ├── build-static/*.a  ◄── scripts/build-whisper.sh     │ static link (Package.swift)
 │     libwhisper, libggml*, ggml-metal                 ▼
 └── models/ggml-small.bin ─── make-app.sh copies ─► LiveCaption.app/Contents/Resources/

 Runtime (inside LiveCaption.app)
 ┌───────────────────────────────────────────────────────────────────────────────┐
 │  ScreenCaptureKit SCStream                                                      │
 │   ├─ system audio ─► 16 kHz mono ─► UtteranceBuffer (Them) ─┐                  │
 │   └─ microphone   ─► 16 kHz mono ─► UtteranceBuffer (Me)   ─┤ every 1 s        │
 │                                                              ▼                  │
 │                         WhisperTranscriber (actor)                             │
 │                         one whisper_context (shared model, Metal GPU)          │
 │                         one whisper_state per speaker                          │
 │                         whisper_full_with_state() ─► partial / commit text     │
 │                                                              │                  │
 │                                                              ▼                  │
 │   CaptionStore (@Observable) ─► menu bar popover  +  floating caption overlay  │
 └───────────────────────────────────────────────────────────────────────────────┘
```

## Developer commands

```sh
swift build                                              # debug build
LIVE_CAPTION_MODEL=../../models/ggml-small.bin \
  .build/debug/LiveCaption --transcribe-file ../../samples/jfk.wav   # test transcription, no permissions needed
.build/debug/LiveCaption --snapshot /tmp/lc               # render UI to PNGs for review
open build/LiveCaption.app --args --autostart             # launch and start captions at once
log stream --predicate 'subsystem == "local.livecaption.app"' --level info   # audio levels every 5 s
```

Without Xcode, the SwiftUI `@State`, `#Preview` and `@Entry` macros don't compile. Use `@Bindable`, `@StateObject` and `@Environment` instead.

UI spec: [docs/DESIGN.md](docs/DESIGN.md).
