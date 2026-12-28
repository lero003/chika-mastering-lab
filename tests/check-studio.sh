#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
engine=${1:-"$PWD/dist/Chika Mastering Lab.app/Contents/MacOS/ChikaEngine"}
xcrun swiftc -DENGINE_TEST -DSTEM_ADDON_TEST_HOOKS -swift-version 6 -parse-as-library -O -import-objc-header app/Mixer.h app/Player.swift app/Imports.swift app/ApolloAddon.swift app/Export.swift tests/StudioFlow.swift .build/Mixer.o -o .build/check-studio
.build/check-studio "$engine"
.venv/bin/python tests/selection.py "$engine"
.venv/bin/python tests/export_album_test.py
