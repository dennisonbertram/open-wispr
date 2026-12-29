#!/usr/bin/env bash
# Measures dictation accuracy and speed with the installed models.
# Usage: Scripts/bench.sh [dev|held-out|all] [raw|clean] [-v]
#        Scripts/bench.sh summaries [01 02 ...] [-v]   (made-up meetings against their answer keys)
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product DictationBench >&2
BIN="$(swift build -c release --show-bin-path)"
# SwiftPM cannot compile the Metal shaders, so take them from the built app.
if [[ ! -e "$BIN/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib" ]]; then
    ditto .build/OpenWispr.app/Contents/Resources/mlx-swift_Cmlx.bundle "$BIN/mlx-swift_Cmlx.bundle"
fi
"$BIN/DictationBench" "$@"
