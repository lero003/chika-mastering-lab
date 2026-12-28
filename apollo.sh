#!/bin/zsh
# Build the bundled audio.cpp runtime used by the optional Apollo and
# BS-RoFormer add-ons. Models are never downloaded or embedded here.
set -euo pipefail
cd "${0:A:h}"
base="$PWD/.build"
src_dir="$base/apollo-src"
prefix="$base/apollo-runtime"
archive="$src_dir/audio.cpp-0.9.8-mr3-acemusic.tar.gz"
source_sha=284af6bbbc3498939e726b127cd022f2708ebff4d12af178dc084dd3117a174f

stamp=$(shasum -a 256 "$PWD/apollo.sh" | cut -d' ' -f1)-$(uname -m)
if [[ -f "$prefix/done" && "$(cat "$prefix/done")" == "$stamp" ]]; then exit 0; fi

mkdir -p "$src_dir"
if [[ ! -f "$archive" ]]; then
    curl --proto '=https' --proto-redir '=https' --fail --location --retry 2 \
        -o "$archive.part" \
        https://github.com/0xShug0/audio.cpp/archive/refs/tags/v0.9.8-mr3-acemusic.tar.gz
    mv "$archive.part" "$archive"
fi
echo "$source_sha  $archive" | shasum -a 256 -c -

for tool in cmake ninja; do
    command -v "$tool" >/dev/null || { print -u2 "apollo.sh requires $tool (brew install $tool)"; exit 1; }
done

work=$(mktemp -d /tmp/chika-apollo.XXXXXXXX)
trap 'find "$work" -depth -delete' EXIT
tar xzf "$archive" -C "$work"
src=$(find "$work" -mindepth 1 -maxdepth 1 -type d -name 'audio.cpp-*' -print -quit)
[[ -n "$src" ]] || { print -u2 'audio.cpp source tree not found'; exit 1; }
src=$(cd "$src" && pwd -P)
build="$work/build"
mkdir -p "$build"
build=$(cd "$build" && pwd -P)
export MACOSX_DEPLOYMENT_TARGET=15.0
source_map="-ffile-prefix-map=$src=audio.cpp -fmacro-prefix-map=$src=audio.cpp -ffile-prefix-map=$build=build -fmacro-prefix-map=$build=build"

# The general CLI carries optional eSpeak/soxr search paths aimed at a
# developer's Homebrew prefix. Apollo does not use those features; normalize the
# literals so no workstation path is embedded in the shipped helper.
for file in src/framework/audio/resampling.cpp src/framework/text/espeak_phonemizer.cpp; do
    sed -i '' 's#/opt/homebrew#/usr/local#g' "$src/$file"
done
sed -i '' 's#/opt/homebrew#/usr/local#g' "$src/model_specs/zipvoice.json"

# Only the Apollo and BS-RoFormer model families are linked. Tests, examples,
# model manager and ANE are disabled so the shipped runtime stays small and
# fully offline. OpenMP is off because Homebrew's current libomp bottle requires
# macOS 27 and would make the macOS 15 app fail to load; Metal inference
# measured the same without it.
cmake -S "$src" -B "$build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
    -DAUDIOCPP_MODEL_SET=custom \
    -DAUDIOCPP_MODELS=apollo,bs_roformer \
    -DAUDIOCPP_DEPLOYMENT_BUILD=ON \
    -DAUDIOCPP_BUILD_NATIVE_MODEL_MANAGER=OFF \
    -DENGINE_ENABLE_METAL=ON \
    -DENGINE_ENABLE_NATIVE_CPU=OFF \
    -DENGINE_ENABLE_OPENMP=OFF \
    -DENGINE_ENABLE_ANE=OFF \
    -DENGINE_BUILD_EXAMPLES=OFF \
    -DENGINE_BUILD_TESTS=OFF \
    -DENGINE_BUILD_MODEL_TESTS=OFF \
    -DENGINE_BUILD_EXTENDED_TESTS=OFF \
    -DCMAKE_C_FLAGS="$source_map" \
    -DCMAKE_CXX_FLAGS="$source_map"
cmake --build "$build" --target audiocpp_cli -- -j 8

out="$work/out"
mkdir -p "$out/bin" "$out/licenses"
cp "$build/bin/audiocpp_cli" "$out/bin/audiocpp_cli"
cp "$src/LICENSE" "$out/licenses/audio.cpp-Apache-2.0.txt"
cp "$src/external/ggml/LICENSE" "$out/licenses/ggml-MIT.txt"
cp "$src/external/sentencepiece/LICENSE" "$out/licenses/sentencepiece-Apache-2.0.txt"
cp "$src/external/cJSON/LICENSE" "$out/licenses/cJSON-MIT.txt"
cp "$src/external/libyaml/License" "$out/licenses/libyaml-MIT.txt"
cp "$src/external/utf8proc/LICENSE.md" "$out/licenses/utf8proc-MIT.txt"
cp "$src/external/lz4/LICENSE" "$out/licenses/lz4-BSD-2-Clause.txt"

bin="$out/bin/audiocpp_cli"
bad=$(otool -L "$bin" | awk 'NR > 1 {print $1}' | grep -Ev '^(/usr/lib/|/System/Library/|@executable_path/../Frameworks/)' || true)
[[ -z "$bad" ]] || { print -u2 "unexpected runtime dependency: $bad"; exit 1; }
if LC_ALL=C grep -aq '/opt/homebrew/' "$bin"; then
    print -u2 'apollo.sh: workstation path embedded in audiocpp_cli'
    exit 1
fi
chmod u+w "$bin"
codesign --force -s - "$bin"
mkdir -p "$prefix"
if [[ -d "$prefix" ]]; then find "$prefix" -depth -delete; fi
ditto "$out" "$prefix"
echo "$stamp" > "$prefix/done"
print "Apollo runtime built: $prefix (audiocpp_cli $(stat -f%z "$bin") bytes)"
