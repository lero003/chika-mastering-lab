#!/bin/zsh
# Unit and black-box checks for the optional intra-track correction.
# The test app is temporary; the distributed app is copied, never replaced.
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p .build/intra-track

print "== intra-track unit checks =="
xcrun clang++ -std=c++17 -O2 -fobjc-arc -Wall -Wextra -Werror -framework Accelerate \
    -framework Foundation tests/intra_track_unit.mm -o .build/intra-track/check-intra-unit
.build/intra-track/check-intra-unit

base="$PWD/dist/Chika Mastering Lab.app"
[[ -d "$base" ]] || { print -u2 "Base app not found: $base"; exit 1; }
stage="$(mktemp -d .build/intra-track/test-app.XXXXXXXX)"
cleanup() { find "$stage" -depth -delete 2>/dev/null || true }
trap cleanup EXIT
app="$stage/Chika Mastering Lab - Intra Track Test.app"
mkdir -p "$stage"
cp -R "$base" "$app"

print "== hook-enabled local test engine =="
xcrun clang++ -std=c++17 -O3 -DCHIKA_ENABLE_TEST_HOOKS -fobjc-arc -Wall -Wextra -Werror \
    -framework Accelerate -framework Foundation engine/Engine.mm \
    -o "$app/Contents/MacOS/ChikaEngine"
codesign --force --deep --sign - "$app" >/dev/null
codesign --verify --deep --strict "$app"

engine="$app/Contents/MacOS/ChikaEngine"
baseline="$PWD/.build/intra-track/baseline/Chika Mastering Lab.app/Contents/MacOS/ChikaEngine"
args=("$engine")
if [[ -x "$baseline" ]]; then
    args+=("$baseline")
fi

print "== intra-track export checks =="
.venv/bin/python tests/intra_track_export.py "${args[@]}"
print "PASS intra-track checks"
