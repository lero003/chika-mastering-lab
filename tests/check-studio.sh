#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
xcrun swiftc -swift-version 6 -parse-as-library -O -import-objc-header app/Mixer.h app/Player.swift app/Imports.swift app/Export.swift tests/StudioFlow.swift .build/Mixer.o -o .build/check-studio
.build/check-studio
.venv/bin/python tests/export_album_test.py
