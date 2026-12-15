#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
bundle='Chika Mastering Lab 4.app'
mkdir -p "$bundle/Contents/MacOS" .build input output
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.chika.MasteringLab4</string>
<key>CFBundleName</key><string>Chika Mastering Lab 4</string>
<key>CFBundleExecutable</key><string>ChikaLab</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>4.0</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
export MACOSX_DEPLOYMENT_TARGET=15.0
xcrun clang -std=c11 -O3 -Wall -Wextra -Werror -c app/Mixer.c -o .build/Mixer.o
xcrun swiftc -swift-version 6 -O -parse-as-library -import-objc-header app/Mixer.h app/Player.swift app/Imports.swift app/Export.swift app/Studio.swift app/Lab.swift .build/Mixer.o -o "$bundle/Contents/MacOS/ChikaLab"
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
