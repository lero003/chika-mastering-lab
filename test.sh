#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
./build.sh
.venv/bin/python tests/fixtures.py
tests/check-intra-track.sh
tests/check-v6-ui.sh
xcrun clang++ -std=c++17 -O2 -fobjc-arc -Wall -Wextra -Werror -framework Accelerate \
    -framework Foundation tests/restore_unit.mm -o .build/check-restore-unit
.build/check-restore-unit
xcrun clang++ -std=c++17 -O2 -fobjc-arc -Wall -Wextra -Werror -framework Accelerate \
    -framework Foundation tests/noise_preview_unit.mm -o .build/check-noise-preview-unit
.build/check-noise-preview-unit
xcrun swiftc -swift-version 6 -parse-as-library -O -import-objc-header app/Mixer.h \
    app/Player.swift app/Imports.swift app/ApolloAddon.swift app/Export.swift app/NoisePreview.swift \
    tests/NoisePreviewFlow.swift .build/Mixer.o -o .build/check-noise-preview
.build/check-noise-preview "$PWD/dist/Chika Mastering Lab.app/Contents/MacOS/ChikaEngine" "$PWD/.build/fixtures"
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
.venv/bin/python tests/apollo_length.py "dist/Chika Mastering Lab.app"
.venv/bin/python tests/native_dsp.py
.venv/bin/python tests/deharsh.py
.venv/bin/python tests/deharsh_integration.py "dist/Chika Mastering Lab.app"
.venv/bin/python tests/mp3_frames.py "dist/Chika Mastering Lab.app"
.venv/bin/python tests/apollo_integration.py "dist/Chika Mastering Lab.app"
