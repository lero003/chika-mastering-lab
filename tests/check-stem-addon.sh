#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
xcrun swiftc -swift-version 6 -parse-as-library -O -DSTEM_ADDON_TEST_HOOKS -import-objc-header app/Mixer.h \
    app/Player.swift app/ApolloAddon.swift tests/StemAddonFlow.swift .build/Mixer.o \
    -o .build/check-stem-addon
.venv/bin/python tests/stem_addon.py
