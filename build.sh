#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
export MACOSX_DEPLOYMENT_TARGET=15.0
./codecs.sh
./apollo.sh
mkdir -p dist .build
stage=$(mktemp -d .build/app.XXXXXXXX)
trap 'find "$stage" -depth -delete' EXIT
bundle="$stage/Chika Mastering Lab.app"
bin="$bundle/Contents/MacOS"
res="$bundle/Contents/Resources"
lib="$bundle/Contents/Frameworks"
mkdir -p "$bin" "$res" "$lib"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.hazakura.ChikaMasteringLab</string>
<key>CFBundleName</key><string>Chika Mastering Lab</string>
<key>CFBundleExecutable</key><string>ChikaLab</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>Chika.icns</string>
<key>CFBundleVersion</key><string>60001</string>
<key>CFBundleShortVersionString</key><string>6.0.0</string>
<key>ChikaReleaseVersion</key><string>6.0.0-beta.1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.music</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleDevelopmentRegion</key><string>ja</string>
</dict></plist>
PLIST
xcrun swift tools/Icon.swift "$stage/Chika.iconset"
iconutil -c icns "$stage/Chika.iconset" -o "$res/Chika.icns"
cp .build/codecs/bin/{ffmpeg,ffprobe} "$bin/"
cp .build/codecs/lib/*.dylib "$lib/"
cp .build/apollo-runtime/bin/audiocpp_cli "$bin/"
cp LICENSE "$res/LICENSE.txt"
{
    cat LICENSE
    printf '\n'
    cat THIRD_PARTY.md .build/codecs/licenses/*.txt .build/apollo-runtime/licenses/*.txt
} > "$res/THIRD_PARTY.txt"
xcrun clang++ -std=c++17 -O3 -fobjc-arc -Wall -Wextra -Werror -framework Accelerate -framework Foundation engine/Engine.mm -o "$bin/ChikaEngine"
xcrun clang -std=c11 -O3 -Wall -Wextra -Werror -c app/Mixer.c -o .build/Mixer.o
xcrun swiftc -target "arm64-apple-macosx${MACOSX_DEPLOYMENT_TARGET}" -swift-version 6 -O -parse-as-library -import-objc-header app/Mixer.h app/*.swift .build/Mixer.o -o "$bin/ChikaLab"
args=(--force --sign "${SIGN_IDENTITY:--}")
if [[ -n "${SIGN_IDENTITY:-}" ]]; then args+=(--timestamp --options runtime); fi
for object in "$lib"/* "$bin"/{ffprobe,ffmpeg,ChikaEngine,audiocpp_cli} "$bundle"; do
    codesign "$args[@]" "$object"
done
codesign --verify --deep --strict "$bundle"
if [[ -e "dist/Chika Mastering Lab.app" ]]; then
    mv "dist/Chika Mastering Lab.app" "$stage/previous.app"
fi
mv "$bundle" dist/
