#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
./build.sh
.venv/bin/python tests/fixtures.py
xcrun swiftc -swift-version 6 -parse-as-library -O -import-objc-header app/Mixer.h app/Player.swift tests/Playback.swift .build/Mixer.o -o .build/check
.build/check "$PWD/.build/fixtures" library.json
.venv/bin/python tests/dsp.py
.venv/bin/python tests/imports.py
tests/check-import.sh

tests/check-studio.sh
tests/check-apollo.sh
.venv/bin/python tests/apollo_addon.py

.venv/bin/python tests/delivery.py
.venv/bin/python tests/standalone.py "dist/Chika Mastering Lab.app"
.venv/bin/python tests/native_dsp.py
.venv/bin/python tests/deharsh.py
.venv/bin/python tests/deharsh_integration.py "dist/Chika Mastering Lab.app"
.venv/bin/python tests/mp3_frames.py "dist/Chika Mastering Lab.app"
.venv/bin/python tests/apollo_integration.py "dist/Chika Mastering Lab.app"
