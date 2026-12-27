"""Check the Apollo length contract with a synthetic sibling helper.

The real model is not needed: a copied app gets a temporary audiocpp_cli that
writes a short, exact, or overlong float WAV. This keeps the production engine
and its bundled ffmpeg/ffprobe in the test while making the resampler output
length deterministic.
"""
from pathlib import Path
import json
import math
import struct
import subprocess
import sys
import tempfile
import wave

app = Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory(prefix="Chika Apollo Length ") as tmp:
    root = Path(tmp)
    moved = root / "移動したアプリ.app"
    subprocess.run(["ditto", str(app), str(moved)], check=True)
    tools = moved / "Contents/MacOS"
    engine = tools / "ChikaEngine"
    helper = tools / "audiocpp_cli"
    helper.write_text("""#!/bin/sh
set -eu
audio=""
out=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --audio) audio="$2"; shift 2 ;;
        --out) out="$2"; shift 2 ;;
        *) shift ;;
    esac
done
dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
mode=$(cat "$dir/apollo-length-mode")
    case "$mode" in
        short) "$dir/ffmpeg" -nostdin -v error -xerror -y -i "$audio" -t 1 -c:a pcm_f32le "$out" ;;
        long) "$dir/ffmpeg" -nostdin -v error -xerror -y -stream_loop 1 -i "$audio" -t 6 -c:a pcm_f32le "$out" ;;
        close-short) "$dir/ffmpeg" -nostdin -v error -xerror -y -i "$audio" -t 4.99 -c:a pcm_f32le "$out" ;;
        close-long) "$dir/ffmpeg" -nostdin -v error -xerror -y -stream_loop 1 -i "$audio" -t 5.01 -c:a pcm_f32le "$out" ;;
    *) exit 2 ;;
esac
printf 'apollo.graph.run_ms=1\\n'
""")
    helper.chmod(0o755)
    mode_file = tools / "apollo-length-mode"

    library = root / "library"
    model = library / "Addons/Apollo/apollo-orig.gguf"
    model.parent.mkdir(parents=True)
    model.write_bytes(b"synthetic model placeholder")
    destination = root / "out"
    destination.mkdir()

    source = root / "input.wav"
    with wave.open(str(source), "wb") as out:
        out.setparams((2, 2, 48000, 0, "NONE", ""))
        for k in range(5 * 48000):
            t = k / 48000
            value = int(9000 * math.sin(2 * math.pi * 330 * t) + 700 * math.sin(2 * math.pi * 6200 * t))
            out.writeframesraw(struct.pack("<hh", value, value))

    def invoke(mode):
        mode_file.write_text(mode)
        request = root / "request.json"
        request.write_text(json.dumps({
            "root": str(root), "library": str(library), "paths": [str(source)],
            "destination": str(destination), "format": "wav", "preset": "none",
            "deHarsh": "off", "target": -14, "highpass": False, "apollo": True,
        }))
        raw = subprocess.check_output(
            [str(engine), str(request)],
            env={"PATH": "", "HOME": tmp}, cwd=root, text=True, timeout=180,
        )
        rows = [json.loads(line) for line in raw.splitlines()]
        assert rows[-1]["kind"] == "done", rows[-5:]
        return rows

    for mode in ("short", "long"):
        rows = invoke(mode)
        failures = [row for row in rows if row["kind"] == "failed"]
        assert len(failures) == 1 and "出力長" in failures[0]["message"], rows
        assert not any(row["kind"] == "saved" for row in rows), rows
        assert not list(destination.iterdir()), f"{mode} failure left an output folder"
        print(f"PASS Apollo {mode} output is rejected as a length mismatch", flush=True)

    for mode in ("close-short", "close-long"):
        rows = invoke(mode)
        saved = [row for row in rows if row["kind"] == "saved"]
        assert len(saved) == 1 and Path(saved[0]["key"]).is_file(), rows
        manifest = json.loads((Path(saved[0]["key"]).parent / "export.json").read_text())
        assert manifest["tracks"][0]["source"] == "input.wav", manifest
        assert manifest["apollo"] is True, manifest
        print(f"PASS Apollo {mode} output within rounding tolerance is padded/trimmed and saved", flush=True)
