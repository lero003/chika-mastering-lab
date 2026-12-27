#!/bin/zsh
# Compile and render the v6 mastering screen at compact, minimum, threshold
# and wide widths, plus processing, completion, error and settings states.
set -euo pipefail
cd "${0:A:h:h}"
out="${1:-$PWD/.build/v6-ui}"
mkdir -p .build
xcrun swiftc -DV6_SNAPSHOTS -swift-version 6 -parse-as-library -O \
    -import-objc-header app/Mixer.h \
    app/DesignSystem.swift app/TrackMetadata.swift app/Player.swift app/Imports.swift \
    app/ApolloAddon.swift app/Export.swift app/NoisePreview.swift app/Studio.swift \
    app/SettingsView.swift app/AppData.swift app/AppLifecycle.swift \
    tests/StudioSnapshots.swift .build/Mixer.o -o .build/check-v6-ui
.build/check-v6-ui "$out"

if [[ ! -f .build/fixtures/1.wav || ! -f .build/fixtures/apollo5.wav ]]; then
    .venv/bin/python tests/fixtures.py
fi
media="$(mktemp -d "${TMPDIR:-/tmp}/chika-v6-metadata.XXXXXX")"
cleanup() { find "$media" -depth -delete 2>/dev/null || true }
trap cleanup EXIT
ffmpeg="$PWD/dist/Chika Mastering Lab.app/Contents/MacOS/ffmpeg"
"$ffmpeg" -nostdin -v error -y -i .build/fixtures/apollo5.wav -i docs/v6/settings.png \
    -map 0:a:0 -map 1:v:0 -c:a alac -c:v mjpeg -vf scale=128:128 -disposition:v attached_pic \
    "$media/first.m4a"
cp "$media/first.m4a" "$media/live.m4a"
"$ffmpeg" -nostdin -v error -y -i .build/fixtures/1.wav -i docs/v6/icon-comparison.png \
    -map 0:a:0 -map 1:v:0 -c:a alac -c:v mjpeg -vf scale=128:128 -disposition:v attached_pic \
    "$media/second.m4a"
xcrun swiftc -swift-version 6 -parse-as-library -O \
    app/TrackMetadata.swift tests/MetadataFlow.swift -o .build/check-metadata
.build/check-metadata "$media/live.m4a" "$media/second.m4a"

xcrun swift tools/Icon.swift "$out/Chika.iconset"
xcrun swift tests/IconCheck.swift "$out/Chika.iconset"
iconutil -c icns "$out/Chika.iconset" -o "$out/Chika.icns"
test -s "$out/Chika.icns"
print "PASS v6 UI snapshots and icon bundle check"
