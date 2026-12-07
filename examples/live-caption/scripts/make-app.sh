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
# Ad-hoc signature with an identifier-only designated requirement: macOS
# privacy grants (Screen Recording, Microphone) then survive rebuilds instead
# of being tied to each build's cdhash. Local development only.
codesign --force --sign - --timestamp=none \
  --requirements '=designated => identifier "local.livecaption.app"' "$app"
echo "Built $app"
