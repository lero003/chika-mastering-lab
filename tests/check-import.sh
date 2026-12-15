#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
xcrun swiftc -swift-version 6 -parse-as-library -O -import-objc-header app/Mixer.h app/Player.swift app/Imports.swift tests/ImportFlow.swift .build/Mixer.o -o .build/check-import
.build/check-import
