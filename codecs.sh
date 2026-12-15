#!/bin/zsh
# Build only the local codecs, filters and tools needed by the audio engine.
set -euo pipefail
cd "${0:A:h}"
base="$PWD/.build"
mkdir -p "$base/codec-src"
cd "$base/codec-src"
fetch() {
    local file="${1:t}"
    if [[ ! -f "$file" ]]; then
        curl --proto '=https' --proto-redir '=https' --fail --location --retry 2 -o "$file.part" "$1"
        mv "$file.part" "$file"
    fi
    echo "$2  $file" | shasum -a 256 -c -
}
fetch https://downloads.sourceforge.net/project/lame/lame/4.1/lame-4.1.tar.gz 9e429838b6f7d222c1c8b13aba22adf51a3dbb5e85ef835a1a9dc3d17967bb11
fetch https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz 1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
export MACOSX_DEPLOYMENT_TARGET=15.0
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
# Relative staging keeps workstation paths out of the packaged binaries.
prefix="$base/codecs"
stamp=$(shasum -a 256 "$base/../codecs.sh" | cut -d' ' -f1)-$(uname -m)
[[ -f "$prefix/done" && "$(cat "$prefix/done")" == "$stamp" ]] && exit 0
work=$(mktemp -d /tmp/chika-codec.XXXXXXXX)
trap 'find "$work" -depth -delete' EXIT
cp *.tar.* "$work/"
cd "$work"
tar xf lame-4.1.tar.gz
tar xf ffmpeg-9.1.tar.xz
mkdir -p out/{bin,lib,licenses}
cp lame-4.1/COPYING out/licenses/LAME-COPYING.txt
cp ffmpeg-9.1/COPYING.LGPLv2.1 out/licenses/FFmpeg-LGPL-2.1.txt
(
    cd lame-4.1
    ac_cv_prog_cc_c23=no CC=clang CFLAGS="-O3 -Wno-implicit-function-declaration" LDFLAGS="-Wl,-headerpad_max_install_names" \
        ./configure --prefix=/lame --disable-static --enable-shared --disable-dependency-tracking --disable-debug --disable-frontend --disable-decoder
    make -j8
    make install DESTDIR="$work"
)
cp -L lame/lib/libmp3lame.0.dylib out/lib/
(
    cd ffmpeg-9.1
    ./configure --prefix=/ffmpeg --enable-shared --disable-static --disable-autodetect --disable-network \
        --disable-debug --disable-doc --disable-avdevice --disable-ffplay --disable-everything \
        --cc=clang --extra-cflags=-I../lame/include --extra-ldflags="-L../lame/lib -Wl,-headerpad_max_install_names" \
        --enable-zlib --enable-libmp3lame --enable-protocol=file,pipe \
        --enable-demuxer=mov,flac,mp3,wav,aiff,aac,caf,ogg,pcm_f32le,image2,image_jpeg_pipe,image_png_pipe \
        --enable-muxer=ipod,mov,mp4,flac,wav,mp3,image2,pcm_f32le,null \
        --enable-parser=aac,aac_latm,ac3,flac,mpegaudio,opus,vorbis,mjpeg,png \
        --enable-decoder='pcm_*,alac,aac,aac_latm,flac,mp3,mp3float,opus,vorbis,mjpeg,png,adpcm_ima_qt,adpcm_ima_wav' \
        --enable-encoder=pcm_f32le,pcm_s24le,pcm_s16le,alac,flac,libmp3lame,mjpeg \
        --enable-filter=aresample,aformat,anull,ebur128,atrim,trim,scale,format,null,transpose,hflip,vflip \
        --enable-bsf=aac_adtstoasc
    make -j10
    make install DESTDIR="$work"
)
cp ffmpeg/bin/{ffmpeg,ffprobe} out/bin/
for f in ffmpeg/lib/*.dylib; do
    [[ -L "$f" ]] || cp "$f" out/lib/
done
for f in out/lib/*; do
    short=$(otool -D "$f" | tail -1)
    short="${short:t}"
    [[ "${f:t}" == "$short" ]] || mv "$f" "out/lib/$short"
done
for f in out/bin/* out/lib/*; do
    chmod u+w "$f"
    if [[ "$f" == *.dylib ]]; then
        install_name_tool -id "@rpath/${f:t}" "$f"
    fi
    for old in $(otool -L "$f" | awk '$1 ~ /^\/(ffmpeg|lame)\// {print $1}'); do
        install_name_tool -change "$old" "@executable_path/../Frameworks/${old:t}" "$f"
    done
    codesign --force -s - "$f"
done
mkdir -p "$prefix"
ditto out "$prefix"
echo "$stamp" > "$prefix/done"
