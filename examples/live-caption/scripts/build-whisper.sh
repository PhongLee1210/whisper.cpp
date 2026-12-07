#!/usr/bin/env bash
# Builds whisper.cpp static libraries (Metal embedded) into <whisper.cpp>/build-static.
set -euo pipefail
root="$(cd "$(dirname "$0")/../../.." && pwd)"
cmake -S "$root" -B "$root/build-static" \
  -DBUILD_SHARED_LIBS=OFF -DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_TESTS=OFF \
  -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0
cmake --build "$root/build-static" -j 8 --config Release
