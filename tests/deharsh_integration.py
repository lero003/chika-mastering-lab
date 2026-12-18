"""Exercise De-Harsh through the shipped engine and four-way comparison pipeline."""
from pathlib import Path
import json
import subprocess
import sys
import tempfile
import wave

import numpy as np

RATE = 48_000
app = Path(sys.argv[1]).resolve()
engine = app / "Contents/MacOS/ChikaEngine"
ffmpeg = app / "Contents/MacOS/ffmpeg"


def fixture(path, seconds=5):
    rng = np.random.default_rng(20261218)
    n = seconds * RATE
    t = np.arange(n) / RATE
    x = np.zeros((n, 2))
    for frequency, amplitude in [(200, .06), (800, .05), (1800, .04),
                                 (8000, .06), (8150, .04), (10000, .04), (12000, .03)]:
        x[:, 0] += amplitude * np.sin(2 * np.pi * frequency * t + .3)
        x[:, 1] += amplitude * np.sin(2 * np.pi * frequency * t + .6)
    x += rng.normal(0, .004, (n, 2))
    x *= .6 / np.max(np.abs(x))
    stereo = (x * 32767).astype("<i2")
    with wave.open(str(path), "wb") as output:
        output.setparams((2, 2, RATE, 0, "NONE", ""))
        output.writeframes(stereo.tobytes())
    return x.astype("f4")


def invoke(root, request):
    req = root / "request.json"
    req.write_text(json.dumps(request))
    raw = subprocess.check_output(
        [str(engine), str(req)], cwd=root, env={"PATH": "", "HOME": str(root)},
        text=True, timeout=180,
    )
    rows = [json.loads(line) for line in raw.splitlines()]
    assert rows[-1]["kind"] == "done", rows[-5:]
    return rows


def decode(path):
    raw = subprocess.check_output(
        [str(ffmpeg), "-nostdin", "-v", "error", "-i", str(path), "-map", "0:a:0",
         "-ar", str(RATE), "-ac", "2", "-f", "f32le", "-"],
        env={"PATH": ""},
    )
    return np.frombuffer(raw, "<f4").reshape(-1, 2)


def band_energy(audio, low, high):
    mono = audio[RATE:4 * RATE, 0].astype("float64")
    spectrum = np.fft.rfft(mono * np.hanning(len(mono)))
    frequency = np.fft.rfftfreq(len(mono), 1 / RATE)
    return float(np.sum(np.abs(spectrum[(frequency >= low) & (frequency <= high)]) ** 2))


def run_exports(tmp, source):
    out = tmp / "out"
    out.mkdir()
    base = {"root": str(tmp), "paths": [str(source)], "known": [],
            "destination": str(out), "preset": "natural", "target": -17.5,
            "highpass": False, "format": "wav"}
    legacy = invoke(tmp, base)
    explicit = invoke(tmp, dict(base, deHarsh="off"))
    legacy_path = Path(next(row["key"] for row in legacy if row["kind"] == "saved"))
    off_path = Path(next(row["key"] for row in explicit if row["kind"] == "saved"))
    old, off = decode(legacy_path), decode(off_path)
    assert old.tobytes() == off.tobytes(), "explicit OFF must match legacy output exactly"
    assert "トゲ抜き" not in off_path.parent.name
    print("PASS engine OFF matches a legacy request bit-for-bit")

    signals = {"off": off}
    saved = {}
    for degree in ("gentle", "medium", "strong", "extreme"):
        rows = invoke(tmp, dict(base, deHarsh=degree))
        path = Path(next(row["key"] for row in rows if row["kind"] == "saved"))
        saved[degree] = next(row for row in rows if row["kind"] == "saved")
        signals[degree] = decode(path)
        assert signals[degree].shape == off.shape and np.isfinite(signals[degree]).all()
        assert saved[degree]["peak"] <= -1.0, saved[degree]
        assert abs(saved[degree]["lufs"] + 17.5) <= .2, saved[degree]
        assert "トゲ抜き" in path.parent.name and " -17.5 LUFS WAV" in path.parent.name
    assert "トゲ抜き弱" in saved["gentle"]["key"] and "トゲ抜き中" in saved["medium"]["key"]
    assert "トゲ抜き強" in saved["strong"]["key"]
    assert "トゲ抜き極" in saved["extreme"]["key"]
    relative = {}
    for degree in ("off", "gentle", "medium", "strong", "extreme"):
        high, mid = band_energy(signals[degree], 7900, 8250), band_energy(signals[degree], 150, 2200)
        relative[degree] = 10 * np.log10(high / mid)
    assert relative["extreme"] < relative["strong"] < relative["medium"] < relative["gentle"] < relative["off"], relative
    print("PASS five WAV exports: peak/LUFS safety and monotonic resonance reduction",
          {key: round(value, 2) for key, value in relative.items()})


def run_comparisons(tmp, source):
    rows = invoke(tmp, {"root": str(tmp), "paths": [str(source)], "known": [],
                        "destination": "", "deHarsh": "off", "comparison": "deharsh"})
    key = next(row["key"] for row in rows if row["kind"] == "added")
    song = json.loads((tmp / "Library" / key / "song.json").read_text())
    assert song["comparison"] == "deharsh" and song["deHarsh"] == "off" and len(song["outputs"]) == 3
    names = [Path(item["path"]).name for item in song["outputs"]]
    assert names == ["B トゲ抜き弱.m4a", "C トゲ抜き中.m4a", "D トゲ抜き強.m4a"], names
    paths = [tmp / song["path"]] + [tmp / item["path"] for item in song["outputs"]]
    assert all(path.is_file() for path in paths)
    assert all(len(decode(path)) == song["frames"] for path in paths)
    assert all(abs(item["lufs"] + 17.5) <= .2 for item in song["outputs"])
    assert all(len(cue["delta"]) == 3 for cue in song["cues"])
    assert all((tmp / cue["sample"]).is_file() for cue in song["cues"])
    print("PASS four-stage De-Harsh comparison: 3 aligned ALAC versions plus snippets")

    other = tmp / "correction"
    other.mkdir()
    rows = invoke(other, {"root": str(other), "paths": [str(source)], "known": [],
                          "destination": "", "deHarsh": "gentle", "comparison": "correction"})
    key = next(row["key"] for row in rows if row["kind"] == "added")
    song = json.loads((other / "Library" / key / "song.json").read_text())
    assert song["comparison"] == "correction" and song["deHarsh"] == "gentle"
    names = [Path(item["path"]).name for item in song["outputs"]]
    assert names == ["B 自然補正.m4a", "C 強め補正.m4a", "D 最高補正.m4a"], names
    assert len(song["outputs"]) == 3 and all(len(decode(other / item["path"])) == song["frames"]
                                            for item in song["outputs"])
    print("PASS legacy correction-axis comparison retains names and applies De-Harsh uniformly")

    invalid = invoke(other, {"root": str(other), "paths": [str(source)], "known": [],
                             "destination": "", "comparison": "deHarsh"})
    assert any(row["kind"] == "failed" and "比較設定" in row.get("message", "") for row in invalid), invalid
    print("PASS comparison mode validation rejects a case-mismatched value")


with tempfile.TemporaryDirectory(prefix="Chika DeHarsh ") as directory:
    tmp = Path(directory)
    source = tmp / "harsh.wav"
    fixture(source)
    run_exports(tmp, source)
    comparison = tmp / "comparison"
    comparison.mkdir()
    run_comparisons(comparison, source)
print("PASS De-Harsh packaged-engine integration suite")
