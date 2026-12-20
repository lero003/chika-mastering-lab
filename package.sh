#!/bin/zsh
# Package the already-signed build. Never submit, tag or publish from this script.
set -euo pipefail
cd "${0:A:h}"
app="dist/Chika Mastering Lab.app"
version=$(/usr/libexec/PlistBuddy -c 'Print :ChikaReleaseVersion' "$app/Contents/Info.plist")
arch=$(lipo -archs "$app/Contents/MacOS/ChikaLab")
[[ "$arch" == arm64 ]] || { echo 'Expected an arm64 build'; exit 1; }
cmp LICENSE "$app/Contents/Resources/LICENSE.txt"
codesign --verify --deep --strict "$app"
team=$(codesign -dv --verbose=4 "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')
for f in "$app" "$app"/Contents/{MacOS,Frameworks}/*; do
    meta=$(codesign -dv --verbose=4 "$f" 2>&1)
    [[ "$meta" == *"Authority=Developer ID Application:"* && "$meta" == *"Timestamp="* && "$meta" == *"(runtime)"* && "$meta" == *"TeamIdentifier=$team"* ]] || { echo "Missing distribution signature: $f"; exit 1; }
done
stage=$(mktemp -d .build/package.XXXXXXXX)
trap 'find "$stage" -depth -delete' EXIT
name="ChikaMasteringLab-$version-macOS-$arch"
mkdir "$stage/files"
ditto -c -k --keepParent --norsrc --noextattr "$app" "$stage/files/$name.zip"
ditto -x -k "$stage/files/$name.zip" "$stage/unpacked"
codesign --verify --strict --deep "$stage/unpacked/Chika Mastering Lab.app"
"$stage/unpacked/Chika Mastering Lab.app/Contents/MacOS/ffmpeg" -version > /dev/null
mkdir "$stage/CodecSources"
cp LICENSE codecs.sh apollo.sh THIRD_PARTY.md \
    .build/codec-src/{ffmpeg-9.1.tar.xz,lame-4.1.tar.gz} \
    .build/apollo-src/audio.cpp-0.9.8-mr3-acemusic.tar.gz "$stage/CodecSources/"
ditto -c -k --keepParent --norsrc --noextattr "$stage/CodecSources" "$stage/files/ChikaMasteringLab-$version-CodecSources.zip"
(cd "$stage/files" && shasum -a 256 *.zip > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
mkdir -p dist/release
cp "$stage/files"/* dist/release/
