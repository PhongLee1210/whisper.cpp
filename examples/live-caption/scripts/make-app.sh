#!/usr/bin/env bash
# Builds release binary and assembles build/LiveCaption.app (ad-hoc signed, stable requirement).
set -euo pipefail
cd "$(dirname "$0")/.."
model="${LIVE_CAPTION_MODEL:-../../models/ggml-small.bin}"
[[ -f "$model" ]] || { echo "Model not found: $model" >&2; exit 1; }

swift build -c release
bin="$(swift build -c release --show-bin-path)/LiveCaption"

app="build/LiveCaption.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/LiveCaption"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp "$model" "$app/Contents/Resources/ggml-small.bin"
# Silero VAD for voice detection; without it the engine gates on loudness.
vad="${LIVE_CAPTION_VAD_MODEL:-../../models/ggml-silero-v6.2.0.bin}"
if [[ -f "$vad" ]]; then
  cp "$vad" "$app/Contents/Resources/ggml-silero-v6.2.0.bin"
else
  echo "warning: VAD model not found ($vad); run ../../models/download-vad-model.sh silero-v6.2.0" >&2
fi
# Ad-hoc signature with an identifier-only designated requirement: macOS
# privacy grants (Screen Recording, Microphone) then survive rebuilds instead
# of being tied to each build's cdhash. Local development only.
codesign --force --sign - --timestamp=none \
  --requirements '=designated => identifier "local.livecaption.app"' "$app"
echo "Built $app"
