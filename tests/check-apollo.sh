#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
engine=${1:-"$PWD/dist/Chika Mastering Lab.app/Contents/MacOS/ChikaEngine"}
model="${APOLLO_MODEL:-}"
if [[ -z "$model" ]]; then
    for candidate in "$HOME/Models/audio-cpp/Apollo-GGUF/apollo-orig.gguf" \
                     "$HOME/Library/Application Support/Chika Mastering Lab/Addons/Apollo/apollo-orig.gguf"; do
        if [[ -f "$candidate" ]]; then model="$candidate"; break; fi
    done
fi
[[ -n "$model" && -f "$model" ]] || {
    print -u2 "Apollo model not found. Set APOLLO_MODEL or install the add-on model first (checked ~/Models and the app's Addons folder)."
    exit 1
}
xcrun swiftc -swift-version 6 -parse-as-library -O -import-objc-header app/Mixer.h \
    app/Player.swift app/ApolloAddon.swift tests/ApolloAddonFlow.swift .build/Mixer.o \
    -o .build/check-apollo-addon
xcrun swiftc -DENGINE_TEST -swift-version 6 -parse-as-library -O -import-objc-header app/Mixer.h \
    app/Player.swift app/Imports.swift app/ApolloAddon.swift app/Export.swift tests/ApolloFlow.swift .build/Mixer.o \
    -o .build/check-apollo
.build/check-apollo "$engine" "$model" "$PWD/.build/fixtures/apollo5.wav"
