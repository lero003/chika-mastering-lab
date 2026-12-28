Chika Mastering Lab • Included software

This application uses FFmpeg 9.1 (https://ffmpeg.org/) under the GNU Lesser General
Public License version 2.1 or later, and LAME 4.1 (https://lame.sourceforge.io/)
under the GNU Library General Public License as supplied by LAME.

The audio tools are separate executables and shared libraries. FFmpeg and LAME
are built from the unmodified upstream archives listed below. The build script
codecs.sh configures them for local audio use and rewrites Mach-O library paths
for relocation.
You may replace or modify these libraries and debug such modifications under
their license terms. Re-sign modified binaries locally before use on macOS.

The bundled audio.cpp runtime supports the optional Apollo band-restoration
and BS-RoFormer two-stem add-ons and uses audio.cpp 0.9.8
(https://github.com/0xShug0/audio.cpp), built from the v0.9.8-mr3-acemusic tag
under the Apache License 2.0. The build is limited to the Apollo and BS-RoFormer
model families, uses Metal, and includes the following statically linked components: ggml (MIT),
SentencePiece (Apache-2.0), cJSON (MIT), libyaml (MIT), utf8proc (MIT), and
LZ4 (BSD-2-Clause). OpenMP is disabled, so the runtime has no bundled dynamic
library dependency and only links system frameworks. The build also normalizes
optional eSpeak/soxr search-path literals and compile-time source prefixes in
apollo.sh (Apollo does not use those optional features). Their license texts
follow. The corresponding audio.cpp source archive and build script are
provided in the companion CodecSources archive.

The Apollo model (apollo-orig.gguf) is an optional, separately downloaded
add-on and is not included in this application. It is distributed by
JusperLee/Apollo under the Creative Commons Attribution-ShareAlike 4.0
International license (CC BY-SA 4.0):
https://creativecommons.org/licenses/by-sa/4.0/
Model source: https://huggingface.co/audio-cpp/audio.cpp-gguf/tree/6cfb9fb92f11caa4c99665eff95f9ed44daad818/Apollo-GGUF

The BS-RoFormer model (bs-roformer-ep368-q8_0.gguf) is another optional,
separately downloaded add-on and is not included in this application. It is
distributed in audio.cpp-gguf at fixed revision
b0cc520b36ebcf0434a97184224a670677379895. The model card lists the original
license as Apache-2.0 while noting that the checkpoint source is undocumented.
The weights are intended for local separation; check the original distributor's
terms before commercial use or redistribution.
Model source: https://huggingface.co/audio-cpp/audio.cpp-gguf/tree/b0cc520b36ebcf0434a97184224a670677379895/BS-RoFormer-ep368-GGUF

FFmpeg sources    https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz
LAME sources      https://downloads.sourceforge.net/project/lame/lame/4.1/lame-4.1.tar.gz
audio.cpp source  https://github.com/0xShug0/audio.cpp/archive/refs/tags/v0.9.8-mr3-acemusic.tar.gz
Project           https://github.com/lero003/chika-mastering-lab

The corresponding source archives and build script are provided in the
companion CodecSources archive. Full license texts follow.
