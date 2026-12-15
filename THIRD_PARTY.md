Chika Mastering Lab • Included software

This application uses FFmpeg 9.1 (https://ffmpeg.org/) under the GNU Lesser General
Public License version 2.1 or later, and LAME 4.1 (https://lame.sourceforge.io/)
under the GNU Library General Public License as supplied by LAME.

The audio tools are separate executables and shared libraries. The builds use the
unmodified upstream archives listed below. The build script codecs.sh configures
them for local audio use and rewrites Mach-O library paths for relocation.
You may replace or modify these libraries and debug such modifications under
their license terms. Re-sign modified binaries locally before use on macOS.

FFmpeg sources    https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz
LAME sources      https://downloads.sourceforge.net/project/lame/lame/4.1/lame-4.1.tar.gz
Project           https://github.com/lero003/chika-mastering-lab

The corresponding source archives and build script are provided in the
companion CodecSources archive. Full license texts follow.
