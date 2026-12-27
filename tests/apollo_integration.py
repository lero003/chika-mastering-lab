"""Exercise the optional Apollo band-restoration path through the shipped engine."""
from pathlib import Path
import hashlib
import json
import os
import shlex
import shutil
import subprocess
import sys
import tempfile
import unicodedata
import wave

import numpy as np

APP = Path(sys.argv[1]).resolve()
MACOS = APP / "Contents/MacOS"
ENGINE = MACOS / "ChikaEngine"
FFMPEG = MACOS / "ffmpeg"
FFPROBE = MACOS / "ffprobe"
RATE = 48_000
MODEL_CANDIDATES = [
    Path.home() / "Models/audio-cpp/Apollo-GGUF/apollo-orig.gguf",
    Path.home() / "Library/Application Support/Chika Mastering Lab/Addons/Apollo/apollo-orig.gguf",
]
MODEL = (Path(os.environ["APOLLO_MODEL"]).expanduser() if "APOLLO_MODEL" in os.environ
         else next((path for path in MODEL_CANDIDATES if path.is_file()), MODEL_CANDIDATES[0]))
MODEL_SIZE = 66_398_592
MODEL_SHA = "41ee9eb6c5c265f126c1baaa3aca94d506dd604f4750f6da46d3cec00310df00"
SYSTEM_FFMPEG = shutil.which("ffmpeg")


def install_model(root):
    destination = root / "Addons/Apollo/apollo-orig.gguf"
    destination.parent.mkdir(parents=True)
    try:
        os.link(MODEL, destination)
    except OSError:
        shutil.copyfile(MODEL, destination)


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def stereo_tone(path, seconds=5, channels=2):
    n = seconds * RATE
    t = np.arange(n) / RATE
    rng = np.random.default_rng(20261220)
    left = .14 * np.sin(2 * np.pi * 220 * t) + .04 * np.sin(2 * np.pi * 8800 * t)
    right = .12 * np.sin(2 * np.pi * 330 * t) + .03 * np.sin(2 * np.pi * 10200 * t)
    samples = np.column_stack((left, right)) + rng.normal(0, .003, (n, 2))
    if channels == 1:
        samples = samples[:, :1]
    samples = (np.clip(samples, -.95, .95) * 32767).astype("<i2")
    with wave.open(str(path), "wb") as output:
        output.setparams((channels, 2, RATE, 0, "NONE", ""))
        output.writeframes(samples.tobytes())


def make_tagged_source(root, seconds=5):
    wav = root / "tone.wav"
    stereo_tone(wav, seconds)
    cover = root / "cover.jpg"
    subprocess.run([SYSTEM_FFMPEG, "-loglevel", "error", "-y", "-f", "lavfi",
                    "-i", "color=c=seagreen:s=120x120", "-frames:v", "1", str(cover)],
                   check=True)
    source = root / "source.flac"
    subprocess.run([SYSTEM_FFMPEG, "-loglevel", "error", "-y", "-i", str(wav), "-i", str(cover),
                    "-map", "0:a:0", "-map", "1:v:0", "-c:a", "flac", "-c:v", "copy",
                    "-disposition:v:0", "attached_pic", "-metadata", "title=Apollo 試験",
                    "-metadata", "artist=Chika Test", "-metadata", "album=元アルバム",
                    str(source)], check=True)
    return source


def invoke(engine, root, request, timeout=240):
    path = root / "request.json"
    path.write_text(json.dumps(request))
    raw = subprocess.check_output(
        [str(engine), str(path)], cwd=root, env={"PATH": "", "HOME": str(root)},
        text=True, timeout=timeout,
    )
    rows = [json.loads(line) for line in raw.splitlines()]
    assert rows[-1]["kind"] == "done", rows[-5:]
    numbers = [row["progress"] for row in rows if "progress" in row]
    assert numbers == sorted(numbers), numbers
    return rows


def probe(path):
    return json.loads(subprocess.check_output(
        [str(FFPROBE), "-v", "error", "-of", "json", "-show_format", "-show_streams", str(path)],
        env={"PATH": ""}, text=True,
    ))


def decode_audio(path):
    raw = subprocess.check_output(
        [str(FFMPEG), "-nostdin", "-v", "error", "-i", str(path), "-map", "0:a:0",
         "-ar", str(RATE), "-ac", "2", "-f", "f32le", "-"], env={"PATH": ""},
    )
    return np.frombuffer(raw, "<f4").reshape(-1, 2).copy()


def assert_comparison_a_is_original(root, song):
    """The A block in every comparison WAV must come from A.m4a, never Apollo."""
    original = decode_audio(root / song["path"])
    length = min(len(original), RATE * 10)
    levels = [float(song["lufs"])] + [float(entry["lufs"]) for entry in song["outputs"]]
    gain = 10 ** ((min(levels) - levels[0]) / 20)
    for cue in song["cues"]:
        snippet = decode_audio(root / cue["sample"])
        start = max(0, min(round(cue["time"] * RATE) - length // 2, len(original) - length))
        got = snippet[959:length - 959]
        want = original[start:start + length][959:length - 959] * gain
        error = float(np.mean(np.abs(got - want)))
        assert error < 1e-4, f"comparison WAV A is not the untouched original: mean error {error}"


def test_export(tmp):
    root = tmp / "export"
    root.mkdir()
    install_model(root)
    source = make_tagged_source(root)
    original = digest(source)
    out = root / "out"
    out.mkdir()
    rows = invoke(ENGINE, root, {
        "root": str(root), "library": str(root), "paths": [str(source)], "known": [],
        "destination": str(out), "preset": "natural", "deHarsh": "off",
        "target": -17.5, "highpass": False, "format": "alac", "apollo": True,
    })
    assert [row["kind"] for row in rows if row["kind"] != "progress"] == ["start", "saved", "done"], rows
    saved = next(row for row in rows if row["kind"] == "saved")
    output = Path(saved["key"])
    assert "・帯域復元" in output.parent.name, output
    assert digest(source) == original, "the original source changed"
    assert sorted(p.name for p in output.parent.iterdir()) == sorted([output.name, "export.json"])
    manifest = json.loads((output.parent / "export.json").read_text())
    assert manifest["masteringMode"] == "standard" and manifest["apollo"] is True
    assert not list(out.glob(".working-*")) and not list(root.rglob("apollo-*.wav"))
    messages = [row.get("message", "") for row in rows if row["kind"] == "progress"]
    assert any("帯域を復元中（Apollo） 0 / 2 チャンク" in m for m in messages), messages
    assert any("帯域を復元中（Apollo） 2 / 2 チャンク" in m for m in messages), messages
    chunk_progress = [row["progress"] for row in rows if "チャンク" in row.get("message", "")]
    assert chunk_progress and chunk_progress[-1] > .6, chunk_progress
    info = probe(output)
    audio = next(s for s in info["streams"] if s["codec_type"] == "audio")
    assert audio["codec_name"] == "alac" and audio["sample_rate"] == "48000" and audio["channels"] == 2
    assert int(audio.get("bits_per_raw_sample") or audio.get("bits_per_sample")) == 24
    assert abs(float(info["format"]["duration"]) - 5) < .01
    tags = info["format"].get("tags", {})
    assert tags.get("title") == "Apollo 試験" and tags.get("artist") == "Chika Test", tags
    assert unicodedata.normalize("NFC", tags.get("album", "")) == "元アルバム [自然補正・帯域復元]", tags
    assert any(s.get("disposition", {}).get("attached_pic") for s in info["streams"]), "cover lost"
    print("PASS Apollo export: 48 kHz stereo, tags and cover preserved, no intermediate files")

    missing = tmp / "missing"
    missing.mkdir()
    missing_out = missing / "out"
    missing_out.mkdir()
    missing_source = missing / "source.wav"
    stereo_tone(missing_source)
    rows = invoke(ENGINE, missing, {
        "root": str(missing), "library": str(missing), "paths": [str(missing_source)], "known": [],
        "destination": str(missing_out), "preset": "natural", "deHarsh": "off",
        "target": -17.5, "highpass": False, "format": "wav", "apollo": True,
    })
    failed = [row for row in rows if row["kind"] == "failed"]
    assert failed and "モデルが見つかりません" in failed[0]["message"], rows
    print("PASS missing Apollo model fails with a clear Japanese message")


def test_cancel(tmp):
    root = tmp / "cancel"
    root.mkdir()
    install_model(root)
    source = root / "long.wav"
    stereo_tone(source, seconds=30)
    destination = root / "out"
    destination.mkdir()
    request = root / "request.json"
    request.write_text(json.dumps({
        "root": str(root), "library": str(root), "paths": [str(source)], "known": [],
        "destination": str(destination), "preset": "natural", "deHarsh": "off",
        "target": -17.5, "highpass": False, "format": "wav", "apollo": True,
    }))
    process = subprocess.Popen(
        [str(ENGINE), str(request)], cwd=root, env={"PATH": "", "HOME": str(root)},
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, bufsize=1,
    )
    rows = []
    marker = root / "request.cancel"
    for line in process.stdout:
        row = json.loads(line)
        rows.append(row)
        if "帯域を復元中（Apollo）" in row.get("message", "") and "チャンク" in row["message"] and " 0 / " not in row["message"]:
            marker.write_bytes(b"")
            break
    rows.extend(json.loads(line) for line in process.stdout)
    assert process.wait(timeout=60) == 0
    assert rows[-1]["kind"] == "stopped", rows[-5:]
    assert not any(row["kind"] in ("saved", "added") for row in rows)
    assert not list(destination.iterdir()), list(destination.iterdir())
    assert not list(root.rglob(".working-*"))
    assert not list(root.rglob("apollo-*.wav"))
    visible = subprocess.check_output(["ps", "-axo", "pid=,command="], text=True)
    assert not [line for line in visible.splitlines() if "audiocpp_cli" in line and str(root) in line], "Apollo child survived"
    print("PASS cancellation terminates Apollo and leaves no intermediate WAV")


def instrumented_engine(tmp):
    copy = tmp / "instrumented.app"
    subprocess.run(["ditto", str(APP), str(copy)], check=True)
    macos = copy / "Contents/MacOS"
    cli = macos / "audiocpp_cli"
    real = macos / "audiocpp_cli.real"
    cli.rename(real)
    count = tmp / "apollo-invocations.txt"
    cli.write_text("#!/bin/zsh\nprint -r -- invoked >> " + shlex.quote(str(count)) + "\nexec "
                   + shlex.quote(str(real)) + ' "$@"\n')
    cli.chmod(0o755)
    return macos / "ChikaEngine", count


def invocations(count):
    return len(count.read_text().splitlines()) if count.exists() else 0


def test_compare(tmp):
    root = tmp / "compare"
    root.mkdir()
    install_model(root)
    source = make_tagged_source(root)
    engine, count = instrumented_engine(tmp)
    request = {
        "root": str(root), "library": str(root), "paths": [str(source)], "known": [],
        "destination": "", "comparison": "correction", "deHarsh": "off", "apollo": True,
    }
    rows = invoke(engine, root, request)
    added = next(row["key"] for row in rows if row["kind"] == "added")
    song_path = root / "Library" / added / "song.json"
    song = json.loads(song_path.read_text())
    assert song["apollo"] is True and song["deHarsh"] == "off", song
    assert len(song["outputs"]) == 3 and song["comparison"] == "correction"
    a_path = root / song["path"]
    original_a = a_path.read_bytes()
    first_b = (root / song["outputs"][0]["path"]).read_bytes()
    assert invocations(count) == 1, "one import must perform exactly one Apollo inference"
    for entry in song["outputs"]:
        assert (root / entry["path"]).is_file()
    output_tags = probe(root / song["outputs"][0]["path"])["format"].get("tags", {})
    assert unicodedata.normalize("NFC", output_tags.get("album", "")) == "元アルバム [自然補正・帯域復元]", output_tags
    assert_comparison_a_is_original(root, song)
    chunk_progress = [row["progress"] for row in rows if "チャンク" in row.get("message", "")]
    assert chunk_progress and chunk_progress[-1] > .6, chunk_progress
    print("PASS Apollo comparison import shares one inference across B/C/D")

    request.update(paths=[str(a_path)], reprocess=True, apollo=False)
    rows = invoke(engine, root, request)
    off = json.loads(song_path.read_text())
    assert off["apollo"] is False and len(off["outputs"]) == 3
    assert a_path.read_bytes() == original_a, "A.m4a changed after OFF rebuild"
    assert (root / off["outputs"][0]["path"]).read_bytes() != first_b, "B was not rebuilt"
    assert invocations(count) == 1, "OFF rebuild must not invoke Apollo"
    print("PASS rebuild to OFF keeps A original, updates B/C/D and invokes no Apollo")

    request.update(apollo=True)
    rows = invoke(engine, root, request)
    on = json.loads(song_path.read_text())
    assert on["apollo"] is True and len(on["outputs"]) == 3
    assert a_path.read_bytes() == original_a, "A.m4a changed after ON rebuild"
    assert invocations(count) == 2, "ON rebuild must invoke Apollo exactly once"
    print("PASS rebuild back to ON keeps A original and invokes Apollo once")


assert MODEL.is_file(), f"Apollo model not found: {MODEL} (set APOLLO_MODEL)"
assert MODEL.stat().st_size == MODEL_SIZE, MODEL.stat().st_size
assert digest(MODEL) == MODEL_SHA, "Apollo model SHA-256 mismatch"
assert SYSTEM_FFMPEG, "system ffmpeg is required to generate tagged fixtures"

with tempfile.TemporaryDirectory(prefix="Chika Apollo integration ") as directory:
    tmp = Path(directory)
    test_export(tmp)
    test_cancel(tmp)
    test_compare(tmp)
print("PASS Apollo engine integration suite")
