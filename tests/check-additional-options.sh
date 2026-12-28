#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"

rt="$PWD/.build/check-additional-options-runtime"
rm -rf "$rt"
mkdir -p "$rt/MacOS" "$rt/Frameworks"
xcrun clang++ -std=c++17 -O3 -DCHIKA_ENABLE_TEST_HOOKS -fobjc-arc \
    -Wall -Wextra -Werror -framework Accelerate -framework Foundation \
    engine/Engine.mm -o "$rt/MacOS/ChikaEngine"
cp .build/codecs/bin/ffmpeg .build/codecs/bin/ffprobe "$rt/MacOS/"
cp .build/codecs/lib/*.dylib "$rt/Frameworks/"
cp .build/apollo-runtime/bin/audiocpp_cli "$rt/MacOS/"

args=("$rt/MacOS/ChikaEngine")
apollo_model="${APOLLO_MODEL:-$HOME/Library/Application Support/Chika Mastering Lab/Addons/Apollo/apollo-orig.gguf}"
if [[ -f "$apollo_model" ]]; then args+=(--apollo-model "$apollo_model"); fi
stem_model="${STEM_MODEL:-$HOME/Library/Application Support/Chika Mastering Lab/Addons/Stems/bs-roformer-ep368-q8_0.gguf}"
if [[ ! -f "$stem_model" && -f .build/stage5/model/bs-roformer-ep368-q8_0.gguf ]]; then
    stem_model="$PWD/.build/stage5/model/bs-roformer-ep368-q8_0.gguf"
fi
if [[ -f "$stem_model" ]]; then args+=(--stem-model "$stem_model"); fi
if [[ -n "${BASELINE_ENGINE:-}" && -f "$BASELINE_ENGINE" ]]; then
    args+=(--baseline-engine "$BASELINE_ENGINE")
elif [[ -f .build/stage2/baseline/ChikaEngine ]]; then
    args+=(--baseline-engine "$PWD/.build/stage2/baseline/ChikaEngine")
fi
.venv/bin/python tests/additional_options_export.py "${args[@]}"
