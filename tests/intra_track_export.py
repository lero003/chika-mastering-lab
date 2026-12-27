"""End-to-end checks for the optional intra-track level correction.

Usage:
  .venv/bin/python tests/intra_track_export.py <hook-enabled ChikaEngine>
      [optional pre-change ChikaEngine]

All audio stays in temporary folders.  The hook-enabled engine is used only by
the local test build; the distributed application never contains test hooks.
"""
from pathlib import Path
import hashlib
import itertools
import json
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import wave

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
ENGINE = Path(sys.argv[1]).resolve()
BASELINE = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else None
FFMPEG = ENGINE.parent / "ffmpeg"
FFPROBE = ENGINE.parent / "ffprobe"
SR = 48_000
COUNTER = itertools.count()
WORK = Path(tempfile.mkdtemp(prefix="chika-intra-test-"))
FIXTURES = {}
RESULTS = []


def new_dir(prefix):
    return Path(tempfile.mkdtemp(dir=WORK, prefix=prefix))


def fixture(name, parts, *, right_scale=1.0, frequency=1000.0):
    if name in FIXTURES:
        return FIXTURES[name]
    directory = WORK / "fixtures"
    directory.mkdir(exist_ok=True)
    path = directory / f"{name}.wav"
    frames = int(round(sum(part[0] for part in parts) * SR))
    left = np.empty(frames, dtype=np.float64)
    frame = 0
    for seconds, start_db, end_db in parts:
        count = int(round(seconds * SR))
        if frame + count > frames:
            count = frames - frame
        if count <= 0:
            continue
        db = np.linspace(start_db, end_db, count, dtype=np.float64)
        amplitude = 0.1 * np.power(10.0, db / 20.0)
        t = (frame + np.arange(count, dtype=np.float64)) / SR
        left[frame:frame + count] = amplitude * np.sin(2.0 * math.pi * frequency * t)
        frame += count
    stereo = np.column_stack((left, left * right_scale))
    pcm = np.round(np.clip(stereo, -1.0, 1.0) * 32767.0).astype("<i2")
    with wave.open(str(path), "wb") as output:
        output.setparams((2, 2, SR, 0, "NONE", ""))
        output.writeframes(pcm.tobytes())
    FIXTURES[name] = path
    return path


def peaky_fixture():
    name = "peaky-step"
    if name in FIXTURES:
        return FIXTURES[name]
    directory = WORK / "fixtures"
    directory.mkdir(exist_ok=True)
    path = directory / f"{name}.wav"
    frames = 30 * SR
    t = np.arange(frames, dtype=np.float64) / SR
    quiet = t < 15.0
    amplitude = np.where(quiet, 0.05, 0.10)
    left = amplitude * np.sin(2.0 * math.pi * 1000.0 * t)
    impulse_amplitude = np.where(quiet, 0.45, 0.90)
    for index in range(int(30.0 * 2.0)):
        frame = int(round(index * 0.5 * SR))
        if frame < frames:
            left[frame] += impulse_amplitude[frame]
    stereo = np.column_stack((left, left))
    pcm = np.round(np.clip(stereo, -1.0, 1.0) * 32767.0).astype("<i2")
    with wave.open(str(path), "wb") as output:
        output.setparams((2, 2, SR, 0, "NONE", ""))
        output.writeframes(pcm.tobytes())
    FIXTURES[name] = path
    return path


def run(engine, root, payload, *, env_extra=None, on_event=None, timeout=900):
    request = root / f"request-{next(COUNTER)}.json"
    request.write_text(json.dumps(payload))
    env = {"PATH": "", "HOME": str(root)}
    if env_extra:
        env.update(env_extra)
    started = time.time()
    if on_event is not None:
        child = subprocess.Popen(
            [str(engine), str(request)], cwd=root, env=env, text=True,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=1,
        )
        rows = []
        for line in child.stdout:
            row = json.loads(line)
            rows.append(row)
            if on_event(row):
                request.with_suffix(".cancel").touch()
        stderr = child.stderr.read()
        code = child.wait(timeout=timeout)
        assert code == 0, (code, stderr[-2000:], rows[-5:])
    else:
        proc = subprocess.run(
            [str(engine), str(request)], cwd=root, env=env, timeout=timeout,
            capture_output=True, text=True,
        )
        assert proc.returncode == 0, (proc.returncode, proc.stderr[-2000:], proc.stdout[-2000:])
        rows = [json.loads(line) for line in proc.stdout.splitlines()]
    assert rows and (rows[-1]["kind"] == "done" or
                     (on_event is not None and rows[-1]["kind"] == "stopped")), rows[-5:]
    request.unlink(missing_ok=True)
    request.with_suffix(".cancel").unlink(missing_ok=True)
    return rows, time.time() - started


def export(engine, sources, *, root=None, destination=None, env_extra=None,
           on_event=None, timeout=900, **overrides):
    root = root or new_dir("run-")
    destination = destination or new_dir("dest-")
    payload = {
        "root": str(root), "destination": str(destination),
        "paths": [str(source) for source in sources],
        "format": "wav", "preset": "none", "deHarsh": "off", "target": -14,
        "highpass": False, "apollo": False, "matchSelection": False,
    }
    payload.update(overrides)
    rows, elapsed = run(engine, root, payload, env_extra=env_extra,
                        on_event=on_event, timeout=timeout)
    saved = sorted((row for row in rows if row["kind"] == "saved"),
                   key=lambda row: row["index"])
    failed = [row for row in rows if row["kind"] == "failed"]
    return {
        "rows": rows, "saved": saved, "failed": failed, "dest": destination,
        "root": root, "elapsed": elapsed, "payload": payload,
        "folders": [Path(row["key"]).parent for row in saved],
    }


def manifest(result):
    folder = result["folders"][0]
    return json.loads((folder / "export.json").read_text())


def short_term(path, *, raw=False):
    command = [
        str(FFMPEG), "-hide_banner", "-nostats", "-nostdin", "-xerror",
        "-loglevel", "verbose",
    ]
    data = None
    if raw:
        command += ["-f", "f32le", "-ar", str(SR), "-ac", "2", "-i", "pipe:0"]
        data = Path(path).read_bytes()
    else:
        command += ["-protocol_whitelist", "file", "-i", str(path)]
    command += [
        "-map", "0:a:0", "-af", "ebur128=peak=true:framelog=verbose",
        "-f", "null", "-",
    ]
    proc = subprocess.run(command, input=data, capture_output=True)
    assert proc.returncode == 0, proc.stderr.decode()[-2000:]
    levels = {}
    for line in proc.stderr.decode("utf-8", errors="replace").splitlines():
        if "] t:" not in line or " S:" not in line:
            continue
        timing = re.search(r"\] t:\s*([0-9.]+)", line)
        chosen = re.search(r"\sS:\s*([-+0-9.]+)", line)
        if not timing or not chosen:
            continue
        seconds, value = float(timing.group(1)), float(chosen.group(1))
        if seconds + 1e-3 < 3.0 or not math.isfinite(value) or value <= -70.0:
            continue
        levels[round(seconds, 1)] = value
    return levels


def raw_pcm(path):
    return np.frombuffer(Path(path).read_bytes(), "<f4").reshape(-1, 2).astype(np.float64)


def decoded_pcm(path):
    proc = subprocess.run(
        [str(FFMPEG), "-nostdin", "-v", "error", "-i", str(path), "-map", "0:a:0",
         "-ar", str(SR), "-ac", "2", "-f", "f32le", "-"],
        capture_output=True, check=True,
    )
    return np.frombuffer(proc.stdout, "<f4").reshape(-1, 2).astype(np.float64)


def rms_db(audio, start, end):
    first = max(0, int(round(start * SR)))
    last = min(len(audio), int(round(end * SR)))
    assert last > first, (start, end, len(audio))
    segment = audio[first:last]
    return float(20.0 * np.log10(max(np.sqrt(np.mean(segment * segment)), 1e-15)))


def last_100ms_gain(before, after):
    assert len(before) >= 4800 and len(after) >= 4800
    return rms_db(after, (len(after) - 4800) / SR, len(after) / SR) - \
        rms_db(before, (len(before) - 4800) / SR, len(before) / SR)


def med(levels, start, end):
    values = [value for seconds, value in levels.items() if start <= seconds <= end]
    assert len(values) >= 5, (start, end, len(values))
    return float(np.median(values))


def near(actual, expected, tolerance, message):
    assert abs(actual - expected) <= tolerance, (message, actual, expected, tolerance)


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def record(result, index=None):
    saved = result["saved"]
    if index is not None:
        saved = [row for row in saved if row["index"] == index]
    assert len(saved) == 1, [row.get("index") for row in result["saved"]]
    return saved[0]


def test_case(name):
    def wrap(function):
        def call():
            started = time.time()
            detail = function() or {}
            RESULTS.append({"case": name, "seconds": round(time.time() - started, 2), **detail})
            print(f"PASS {name} ({time.time() - started:.1f}s)", flush=True)
            return detail
        call.__name__ = function.__name__
        return call
    return wrap


STEP30 = fixture("step30", [(15.0, 0.0, 0.0), (15.0, 6.0, 6.0)])
STEP90 = fixture("step90", [(30.0, 0.0, 0.0), (60.0, 6.0, 6.0)])
MIDDLE = fixture("middle", [(20.0, 0.0, 0.0), (20.0, 4.0, 4.0), (20.0, 0.0, 0.0)])
CONSTANT = fixture("constant", [(30.0, 0.0, 0.0)])
PLUS_TWO = fixture("plus-two", [(12.0, 0.0, 0.0), (12.0, 2.0, 2.0), (12.0, 0.0, 0.0)])
SPIKE = fixture("spike", [(12.0, 0.0, 0.0), (1.0, 8.0, 8.0), (12.0, 0.0, 0.0)])
CRESCENDO = fixture("crescendo", [(12.0, 0.0, 0.0), (8.0, 0.0, 6.0), (12.0, 6.0, 6.0)])
REPEATED = fixture("repeated", [
    (15.0, 0.0, 0.0), (10.0, 6.0, 6.0), (15.0, 0.0, 0.0), (10.0, 6.0, 6.0),
])
QUIET_INTRO = fixture("quiet-intro", [(15.0, -14.0, -14.0), (15.0, 0.0, 0.0)])
DROP_CHORUS = fixture("drop-chorus", [
    (15.0, 6.0, 6.0), (15.0, 0.0, 0.0), (15.0, 6.0, 6.0),
])
PEAKY_STEP = peaky_fixture()
TAIL35 = fixture("tail-35", [(15.0, 0.0, 0.0), (20.0, 6.0, 6.0)])
TAIL60 = fixture("tail-60", [(15.0, 0.0, 0.0), (45.0, 6.0, 6.0)])
TAIL35_05 = fixture("tail-35-05", [(15.0, 0.0, 0.0), (20.05, 6.0, 6.0)])
DIP = fixture("temporary-dip", [
    (15.0, 0.0, 0.0), (20.0, 6.0, 6.0), (5.0, 3.0, 3.0), (30.0, 6.0, 6.0),
])
HIGH5_LOW = fixture("high5-low", [(15.0, 0.0, 0.0), (5.0, 6.0, 6.0), (15.0, 0.0, 0.0)])
HIGH59_LOW = fixture("high59-low", [(15.0, 0.0, 0.0), (5.9, 6.0, 6.0), (15.0, 0.0, 0.0)])
HIGH5_END = fixture("high5-end", [(15.0, 0.0, 0.0), (5.0, 6.0, 6.0)])
HIGH59_END = fixture("high59-end", [(15.0, 0.0, 0.0), (5.9, 6.0, 6.0)])
HIGH6_END = fixture("high6-end", [(15.0, 0.0, 0.0), (6.0, 6.0, 6.0)])
HIGH6_LOW = fixture("high6-low", [(15.0, 0.0, 0.0), (6.0, 6.0, 6.0), (15.0, 0.0, 0.0)])
RAMP6 = fixture("ramp6", [(15.0, 0.0, 0.0), (6.0, 0.0, 6.0), (20.0, 6.0, 6.0)])
SLOW6_16 = fixture("slow6-16", [
    (15.0, 0.0, 0.0), (20.0, 6.0, 6.0), (16.0, 6.0, 0.0), (15.0, 0.0, 0.0),
])
SLOW6_20 = fixture("slow6-20", [
    (15.0, 0.0, 0.0), (20.0, 6.0, 6.0), (20.0, 6.0, 0.0), (15.0, 0.0, 0.0),
])
SLOW4_12 = fixture("slow4-12", [
    (15.0, 0.0, 0.0), (20.0, 4.0, 4.0), (12.0, 4.0, 0.0), (15.0, 0.0, 0.0),
])
LATE5 = fixture("late-lift-5", [
    (40.0, 0.0, 0.0), (20.0, 0.0, 5.0), (60.0, 5.0, 5.0),
])
LATE4 = fixture("late-lift-4", [
    (50.0, 0.0, 0.0), (20.0, 0.0, 4.0), (50.0, 4.0, 4.0),
])
LATE70 = fixture("late-70", [
    (28.0, 0.0, 0.0), (7.0, 0.0, 5.0), (35.0, 5.0, 5.0),
])
LATE70_4 = fixture("late-70-4", [
    (28.0, 0.0, 0.0), (7.0, 0.0, 4.0), (35.0, 4.0, 4.0),
])
INTERLUDE = fixture("late-interlude", [
    (110.0, 0.0, 0.0), (10.0, 0.0, 5.0), (35.0, 5.0, 5.0),
    (10.0, 5.0, -4.0), (10.0, -4.0, -4.0), (10.0, -4.0, 5.0), (65.0, 5.0, 5.0),
])
SHORT_LATE_CHORUS = fixture("short-late-chorus", [
    (25.0, 0.0, 0.0), (6.0, 0.0, 5.0), (12.0, 5.0, 5.0),
    (6.0, 5.0, 0.0), (11.0, 0.0, 0.0),
])
SHORT_LAST_CHORUS = fixture("short-last-chorus", [
    (80.0, 0.0, 0.0), (10.0, 0.0, 5.0), (15.0, 5.0, 5.0),
])
SYMMETRIC_CHORUS = fixture("symmetric-sustained", [
    (20.0, 0.0, 0.0), (20.0, 6.0, 6.0), (20.0, 0.0, 0.0),
    (20.0, 0.0, 0.0), (20.0, 6.0, 6.0), (20.0, 0.0, 0.0),
])
QUIET_LATE_INTRO = fixture("quiet-late-intro", [
    (45.0, -8.0, -8.0), (20.0, -8.0, 3.0), (55.0, 3.0, 3.0),
])
LATE_LOWER = fixture("late-lower", [
    (40.0, 0.0, 0.0), (15.0, 0.0, -3.2), (65.0, -3.2, -3.2),
])
SHORT50_LATE = fixture("short-50-late", [
    (20.0, 0.0, 0.0), (10.0, 0.0, 5.0), (20.0, 5.0, 5.0),
])
OVERLAP = fixture("layer-overlap", [
    (95.0, 0.0, 0.0), (15.0, 0.0, 5.0), (30.0, 5.0, 5.0),
    (10.0, 12.0, 12.0), (50.0, 5.0, 5.0),
])


@test_case("OFF and legacy request reproduce the pre-change WAV")
def test_off():
    old_request = export(ENGINE, [STEP30])
    explicit_off = export(ENGINE, [STEP30], intraTrackLevel=False)
    missing = Path(record(old_request)["key"]).read_bytes()
    off = Path(record(explicit_off)["key"]).read_bytes()
    assert missing == off, "missing flag and explicit OFF differ"
    off_manifest = manifest(explicit_off)
    assert off_manifest["intraTrackLevel"] is False
    off_record = off_manifest["tracks"][0]["intraTrackLevel"]
    assert off_record == {
        "requested": False, "applied": False, "maxReductionDb": 0,
        "skipReason": "off", "skipReasonText": "OFF",
    }, off_record
    detail = {"bytes": len(off), "sha256": sha256(record(explicit_off)["key"])}
    if BASELINE and BASELINE.is_file():
        baseline = export(BASELINE, [STEP30])
        assert Path(record(baseline)["key"]).read_bytes() == off, "pre-change output differs"
        old_saved, new_saved = record(baseline), record(explicit_off)
        for key in ("lufs", "peak", "reduction"):
            assert old_saved[key] == new_saved[key], (key, old_saved[key], new_saved[key])
        long_baseline = export(BASELINE, [LATE70])
        long_off = export(ENGINE, [LATE70], intraTrackLevel=False)
        assert Path(record(long_baseline)["key"]).read_bytes() == \
            Path(record(long_off)["key"]).read_bytes(), "long pre-change output differs"
        assert manifest(long_off)["tracks"][0]["intraTrackLevel"]["applied"] is False
        detail["baseline"] = str(BASELINE)
    else:
        print("  baseline engine not supplied; compared missing-vs-OFF only", flush=True)
    return detail


@test_case("+6 dB: stage and finished-file differences, tail held to end")
def test_high_step():
    capture = new_dir("capture-step-")
    result = export(
        ENGINE, [STEP90], target=-14, matchSelection=True, intraTrackLevel=True,
        env_extra={"CHIKA_TEST_CAPTURE_AUDIO": str(capture)},
    )
    saved = record(result)
    assert "・曲内音量補正" in Path(saved["key"]).parent.name
    assert "・音量統一" not in Path(saved["key"]).parent.name
    data = manifest(result)
    assert data["intraTrackLevel"] is True
    assert data["matchSelection"] is True and data["matchSelectionApplied"] is False
    assert not any(row["kind"] == "matched" for row in result["rows"])
    intra = data["tracks"][0]["intraTrackLevel"]
    assert intra["applied"] is True and len(intra["segments"]) == 1, intra
    segment = intra["segments"][0]
    near(segment["startSeconds"], 30.0, 0.5, "onset")
    near(segment["endSeconds"], 90.0, 0.2, "tail end")
    assert segment["heldToEnd"] is True
    near(segment["reductionDb"], 3.0, 0.2, "segment reduction")
    near(segment["riseLU"], 6.0, 0.3, "measured rise")
    near(intra["maxReductionDb"], 3.0, 0.1, "maximum reduction")
    assert "reduction" in data["tracks"][0], "peak limiter GR must stay separate"

    stage_before = short_term(capture / "intra-pre-48k-1.f32", raw=True)
    stage_after = short_term(capture / "intra-post-48k-1.f32", raw=True)
    before = med(stage_before, 10.0, 25.0)
    near(med(stage_after, 10.0, 25.0), before, 0.15, "pre-step was changed")
    near(med(stage_before, 36.0, 45.0) - before, 6.0, 0.5, "stage input rise changed")
    near(med(stage_after, 36.0, 45.0) - before, 3.0, 0.5, "early stage reduction")
    near(med(stage_after, 82.0, 88.0) - before, 3.0, 0.5, "tail stage reduction")
    near(med(stage_after, 82.0, 88.0), med(stage_after, 36.0, 45.0), 0.3,
         "tail correction disappeared")

    finished = short_term(saved["key"])
    first = med(finished, 5.0, 25.0)
    near(med(finished, 36.0, 45.0) - first, 3.0, 0.5, "early finished difference")
    near(med(finished, 82.0, 88.0) - first, 3.0, 0.5, "tail finished difference")
    near(saved["lufs"], -14.0, 0.15, "finished target")
    assert saved["peak"] <= -1.1
    manifest_text = (Path(saved["key"]).parent / "export.json").read_text()
    assert str(result["dest"]) not in manifest_text and str(result["root"]) not in manifest_text
    return {
        "stageRiseLU": round(med(stage_after, 36.0, 45.0) - before, 2),
        "stageTailRiseLU": round(med(stage_after, 82.0, 88.0) - before, 2),
        "finishedTailDifferenceLU": round(med(finished, 82.0, 88.0) - first, 2),
        "limiterReduction": data["tracks"][0]["reduction"],
        "intraReduction": intra["maxReductionDb"],
    }


@test_case("+4 dB middle: 1 dB reduction then clean recovery")
def test_middle():
    capture = new_dir("capture-middle-")
    result = export(ENGINE, [MIDDLE], target=-14, intraTrackLevel=True,
                    env_extra={"CHIKA_TEST_CAPTURE_AUDIO": str(capture)})
    saved = record(result)
    data = manifest(result)
    intra = data["tracks"][0]["intraTrackLevel"]
    assert intra["applied"] is True and len(intra["segments"]) == 1, intra
    segment = intra["segments"][0]
    near(segment["startSeconds"], 20.0, 0.5, "middle onset")
    assert 38.0 <= segment["endSeconds"] <= 41.0, segment
    assert segment["heldToEnd"] is False
    near(segment["reductionDb"], 1.0, 0.2, "middle reduction")
    before = short_term(capture / "intra-pre-48k-1.f32", raw=True)
    after = short_term(capture / "intra-post-48k-1.f32", raw=True)
    low = med(before, 5.0, 15.0)
    near(med(before, 26.0, 35.0) - low, 4.0, 0.5, "stage input middle rise")
    near(med(after, 26.0, 35.0) - low, 3.0, 0.5, "stage middle reduction")
    near(med(after, 50.0, 57.0) - low, 0.0, 0.25, "stage did not recover")
    finished = short_term(saved["key"])
    first = med(finished, 5.0, 15.0)
    near(med(finished, 26.0, 35.0) - first, 3.0, 0.5,
         "finished middle difference after the 4-to-3 LU reduction")
    near(med(finished, 50.0, 58.0) - first, 0.0, 0.4, "finished recovery")
    near(saved["lufs"], -14.0, 0.15, "finished target")
    return {"stageMiddleRiseLU": round(med(after, 26.0, 35.0) - low, 2),
            "finishedMiddleDifferenceLU": round(med(finished, 26.0, 35.0) - first, 2)}


@test_case("Exact 35/60/35.05 s tails stay corrected through the final 100 ms")
def test_tail_boundaries():
    detail = {}
    for label, source, duration in [
        ("35 s", TAIL35, 35.0), ("60 s", TAIL60, 60.0), ("35.05 s", TAIL35_05, 35.05),
    ]:
        capture = new_dir("capture-tail-")
        result = export(ENGINE, [source], target=-14, intraTrackLevel=True,
                        env_extra={"CHIKA_TEST_CAPTURE_AUDIO": str(capture)})
        saved = record(result)
        intra = manifest(result)["tracks"][0]["intraTrackLevel"]
        assert intra["applied"] is True and len(intra["segments"]) == 1, (label, intra)
        segment = intra["segments"][0]
        assert segment["heldToEnd"] is True, (label, segment)
        near(segment["endSeconds"], duration, 0.001, label + " manifest end")
        near(segment["reductionDb"], 3.0, 0.2, label + " manifest reduction")
        before = raw_pcm(capture / "intra-pre-48k-1.f32")
        after = raw_pcm(capture / "intra-post-48k-1.f32")
        last100 = last_100ms_gain(before, after)
        near(last100, -3.0, 0.05, label + " final 100 ms stage gain")
        finished = decoded_pcm(saved["key"])
        base = rms_db(finished, 5.0, 14.0)
        highMid = rms_db(finished, 20.0, 30.0)
        lastFinished = rms_db(finished, len(finished) / SR - 0.1, len(finished) / SR)
        near(highMid - base, 3.0, 0.35, label + " finished high difference")
        near(lastFinished - base, 3.0, 0.35, label + " finished final-100-ms difference")
        near(lastFinished, highMid, 0.2, label + " final 100 ms returned toward the high level")
        detail[label] = {
            "last100msGainDb": round(last100, 3),
            "finishedTailDifferenceLu": round(lastFinished - base, 3),
        }
        print(f"  tail {label}: final 100 ms stage {last100:.2f} dB, "
              f"finished tail {lastFinished - base:.2f} LU above baseline", flush=True)
    return detail


@test_case("Temporary elevated dip keeps the original baseline and later +6 dB")
def test_temporary_dip():
    capture = new_dir("capture-dip-")
    result = export(ENGINE, [DIP], target=-14, intraTrackLevel=True,
                    env_extra={"CHIKA_TEST_CAPTURE_AUDIO": str(capture)})
    saved = record(result)
    intra = manifest(result)["tracks"][0]["intraTrackLevel"]
    assert intra["applied"] is True and len(intra["segments"]) == 1, intra
    segment = intra["segments"][0]
    assert segment["heldToEnd"] is True, segment
    near(segment["endSeconds"], 70.0, 0.01, "temporary-dip segment end")
    before = raw_pcm(capture / "intra-pre-48k-1.f32")
    after = raw_pcm(capture / "intra-post-48k-1.f32")
    firstHigh = rms_db(after, 25.0, 34.0) - rms_db(before, 25.0, 34.0)
    dip = rms_db(after, 37.0, 39.0) - rms_db(before, 37.0, 39.0)
    finalHigh = last_100ms_gain(before, after)
    near(firstHigh, -3.0, 0.05, "first +6 dB stage gain")
    near(dip, -3.0, 0.05, "elevated dip dropped the accepted correction")
    near(finalHigh, -3.0, 0.05, "final +6 dB stage gain")
    finished = decoded_pcm(saved["key"])
    base = rms_db(finished, 5.0, 14.0)
    near(rms_db(finished, len(finished) / SR - 0.1, len(finished) / SR) - base,
         3.0, 0.35, "finished final +6 dB")
    return {"firstHighDb": round(firstHigh, 3), "dipDb": round(dip, 3),
            "finalHighDb": round(finalHigh, 3)}


@test_case("Actual 5/5.9/6 s duration boundary and 6 s gradual rise")
def test_duration_boundary():
    skipped = {}
    for label, source, reason in [
        ("5 s to low", HIGH5_LOW, "not-sustained"),
        ("5.9 s to low", HIGH59_LOW, "not-sustained"),
        ("5 s to end", HIGH5_END, "not-sustained"),
        ("5.9 s to end", HIGH59_END, "not-sustained"),
        ("6 s gradual", RAMP6, "gradual"),
    ]:
        capture = new_dir("capture-short-")
        result = export(ENGINE, [source], target=-14, intraTrackLevel=True,
                        env_extra={"CHIKA_TEST_CAPTURE_AUDIO": str(capture)})
        intra = manifest(result)["tracks"][0]["intraTrackLevel"]
        assert intra["applied"] is False, (label, intra)
        assert intra["skipReason"] == reason, (label, intra)
        assert (capture / "intra-pre-48k-1.f32").read_bytes() == \
            (capture / "intra-post-48k-1.f32").read_bytes(), label + ": PCM changed"
        skipped[label] = intra["skipReason"]
        print(f"  {label}: skipped ({intra['skipReason']})", flush=True)

    capture = new_dir("capture-6end-")
    result = export(ENGINE, [HIGH6_END], target=-14, intraTrackLevel=True,
                    env_extra={"CHIKA_TEST_CAPTURE_AUDIO": str(capture)})
    saved = record(result)
    intra = manifest(result)["tracks"][0]["intraTrackLevel"]
    assert intra["applied"] is True and len(intra["segments"]) == 1, intra
    segment = intra["segments"][0]
    assert segment["heldToEnd"] is True and segment["endSeconds"] == 21.0, segment
    before = raw_pcm(capture / "intra-pre-48k-1.f32")
    after = raw_pcm(capture / "intra-post-48k-1.f32")
    last100 = last_100ms_gain(before, after)
    near(last100, -3.0, 0.05, "6 s to end final 100 ms")
    finished = decoded_pcm(saved["key"])
    base = rms_db(finished, 5.0, 14.0)
    lastFinished = rms_db(finished, len(finished) / SR - 0.1, len(finished) / SR)
    near(lastFinished - base, 3.0, 0.35, "6 s to end finished final difference")

    capture = new_dir("capture-6low-")
    result = export(ENGINE, [HIGH6_LOW], target=-14, intraTrackLevel=True,
                    env_extra={"CHIKA_TEST_CAPTURE_AUDIO": str(capture)})
    saved = record(result)
    intra = manifest(result)["tracks"][0]["intraTrackLevel"]
    assert intra["applied"] is True and len(intra["segments"]) == 1, intra
    segment = intra["segments"][0]
    assert segment["heldToEnd"] is False and 20.7 <= segment["endSeconds"] <= 21.3, segment
    before = raw_pcm(capture / "intra-pre-48k-1.f32")
    after = raw_pcm(capture / "intra-post-48k-1.f32")
    near(rms_db(after, 18.0, 19.0) - rms_db(before, 18.0, 19.0),
         -3.0, 0.05, "6 s high stage gain")
    finished = decoded_pcm(saved["key"])
    near(rms_db(finished, 22.0, 35.0) - rms_db(finished, 5.0, 14.0),
         0.0, 0.25, "6 s return did not recover")
    return {**skipped, "6 s to end final100msDb": round(last100, 3)}


@test_case("Slow 16/20 s and +4 dB/12 s returns release without an abrupt fall")
def test_slow_decline_release():
    detail = {}
    for label, source, reduction, duration, finalStart in [
        ("+6 dB / 16 s", SLOW6_16, 3.0, 66.0, 51.0),
        ("+6 dB / 20 s", SLOW6_20, 3.0, 70.0, 55.0),
        ("+4 dB / 12 s", SLOW4_12, 1.0, 62.0, 47.0),
    ]:
        capture = new_dir("capture-slow-")
        result = export(ENGINE, [source], target=-14, intraTrackLevel=True,
                        env_extra={"CHIKA_TEST_CAPTURE_AUDIO": str(capture)})
        saved = record(result)
        intra = manifest(result)["tracks"][0]["intraTrackLevel"]
        assert intra["applied"] is True and len(intra["segments"]) == 1, (label, intra)
        segment = intra["segments"][0]
        assert segment["heldToEnd"] is False, (label, segment)
        assert 35.0 < segment["endSeconds"] < finalStart - 2.0, (label, segment)
        near(segment["reductionDb"], reduction, 0.2, label + " reduction")
        before = raw_pcm(capture / "intra-pre-48k-1.f32")
        after = raw_pcm(capture / "intra-post-48k-1.f32")
        highGain = rms_db(after, 28.0, 34.0) - rms_db(before, 28.0, 34.0)
        baselineGain = rms_db(after, finalStart + 4.0, finalStart + 9.0) - \
            rms_db(before, finalStart + 4.0, finalStart + 9.0)
        lastGain = last_100ms_gain(before, after)
        near(highGain, -reduction, 0.05, label + " high gain")
        near(baselineGain, 0.0, 0.02, label + " final baseline gain")
        near(lastGain, 0.0, 0.05, label + " final 100 ms gain")
        finished = decoded_pcm(saved["key"])
        near(rms_db(finished, 5.0, 14.0),
             rms_db(finished, finalStart + 4.0, min(duration - 1.0, finalStart + 9.0)),
             0.2, label + " final baseline level")
        detail[label] = {
            "endSeconds": segment["endSeconds"],
            "highStageGainDb": round(highGain, 3),
            "finalBaselineStageGainDb": round(baselineGain, 3),
        }
        print(f"  {label}: release at {segment['endSeconds']:.2f} s, "
              f"final baseline {baselineGain:.2f} dB", flush=True)
    return detail


@test_case("Sustained Layer 2: +5/+4 LU late lifts, ramp and quiet interlude")
def test_sustained_layer():
    detail = {}
    for label, source, expected_rise in [
        ("late +5", LATE5, 1.5), ("late +4", LATE4, 1.0),
    ]:
        capture = new_dir("capture-sustained-")
        result = export(ENGINE, [source], target=-14, intraTrackLevel=True,
                        env_extra={"CHIKA_TEST_CAPTURE_AUDIO": str(capture)})
        saved = record(result)
        intra = manifest(result)["tracks"][0]["intraTrackLevel"]
        assert intra["applied"] is True and len(intra["segments"]) == 1, (label, intra)
        segment = intra["segments"][0]
        assert segment["kind"] == "sustained", (label, segment)
        assert segment["heldToEnd"] is True, (label, segment)
        near(segment["reductionDb"], expected_rise, 0.05, label + " strength")
        near(intra["maxReductionDb"], expected_rise, 0.05, label + " maximum")
        near(saved["lufs"], -14.0, 0.15, label + " target")
        assert saved["peak"] <= -1.1
        before = raw_pcm(capture / "intra-pre-48k-1.f32")
        after = raw_pcm(capture / "intra-post-48k-1.f32")
        earlyGain = rms_db(after, 10.0, 20.0) - rms_db(before, 10.0, 20.0)
        highGain = rms_db(after, 80.0, 110.0) - rms_db(before, 80.0, 110.0)
        lastGain = last_100ms_gain(before, after)
        near(earlyGain, 0.0, 0.02, label + " early half changed")
        near(highGain, -expected_rise, 0.05, label + " steady gain")
        near(lastGain, -expected_rise, 0.05, label + " final 100 ms gain")
        detail[label] = {"strengthDb": segment["reductionDb"],
                         "final100msDb": round(lastGain, 3)}
        print(f"  {label}: sustained {segment['reductionDb']:.2f} dB, "
              f"final100ms {lastGain:.2f} dB, held={segment['heldToEnd']}", flush=True)

    capture = new_dir("capture-interlude-")
    result = export(ENGINE, [INTERLUDE], target=-14, intraTrackLevel=True,
                    env_extra={"CHIKA_TEST_CAPTURE_AUDIO": str(capture)})
    saved = record(result)
    intra = manifest(result)["tracks"][0]["intraTrackLevel"]
    sustained = [segment for segment in intra["segments"] if segment["kind"] == "sustained"]
    assert intra["applied"] is True and len(sustained) == 2, intra
    assert sustained[0]["heldToEnd"] is False and sustained[1]["heldToEnd"] is True, sustained
    near(sustained[1]["endSeconds"], 250.0, 0.01, "sustained interlude held end")
    before = raw_pcm(capture / "intra-pre-48k-1.f32")
    after = raw_pcm(capture / "intra-post-48k-1.f32")
    firstHigh = rms_db(after, 130.0, 145.0) - rms_db(before, 130.0, 145.0)
    quietGap = rms_db(after, 168.0, 172.0) - rms_db(before, 168.0, 172.0)
    secondHigh = rms_db(after, 230.0, 240.0) - rms_db(before, 230.0, 240.0)
    lastGain = last_100ms_gain(before, after)
    near(firstHigh, -1.5, 0.05, "first sustained gain")
    near(quietGap, 0.0, 0.02, "quiet interlude did not release")
    near(secondHigh, -1.5, 0.05, "reapplied sustained gain")
    near(lastGain, -1.5, 0.05, "sustained interlude final 100 ms")
    near(saved["lufs"], -14.0, 0.15, "interlude target")
    detail["interlude"] = {"quietGapDb": round(quietGap, 3),
                            "final100msDb": round(lastGain, 3)}
    return detail


@test_case("Sustained Layer 2 protections leave the audio unchanged")
def test_sustained_protections():
    reasons = {}
    for label, source in [
        ("short late chorus", SHORT_LATE_CHORUS),
        ("short last chorus", SHORT_LAST_CHORUS),
        ("symmetric repeated chorus", SYMMETRIC_CHORUS),
        ("quiet introduction", QUIET_LATE_INTRO),
        ("later half lower", LATE_LOWER),
        ("shorter than 60 s", SHORT50_LATE),
    ]:
        capture = new_dir("capture-sustained-skip-")
        result = export(ENGINE, [source], target=-14, intraTrackLevel=True,
                        env_extra={"CHIKA_TEST_CAPTURE_AUDIO": str(capture)})
        intra = manifest(result)["tracks"][0]["intraTrackLevel"]
        assert not any(segment["kind"] == "sustained" for segment in intra.get("segments", [])), \
            (label, intra)
        assert intra["applied"] is False, (label, intra)
        assert (capture / "intra-pre-48k-1.f32").read_bytes() == \
            (capture / "intra-post-48k-1.f32").read_bytes(), label + ": PCM changed"
        reasons[label] = intra["skipReason"]
        print(f"  {label}: {intra['skipReason']}", flush=True)
    return reasons


@test_case("Layer 1 + Layer 2 overlap is capped at 3.0 dB")
def test_two_layer_overlap():
    capture = new_dir("capture-two-layer-")
    result = export(ENGINE, [OVERLAP], target=-14, intraTrackLevel=True,
                    env_extra={"CHIKA_TEST_CAPTURE_AUDIO": str(capture)})
    saved = record(result)
    intra = manifest(result)["tracks"][0]["intraTrackLevel"]
    kinds = [segment["kind"] for segment in intra["segments"]]
    assert "step" in kinds and "sustained" in kinds, intra
    near(intra["maxReductionDb"], 3.0, 0.01, "two-layer maximum")
    before = raw_pcm(capture / "intra-pre-48k-1.f32")
    after = raw_pcm(capture / "intra-post-48k-1.f32")
    cap = 10.0 ** (-3.0 / 20.0)
    audible = np.abs(before) > 1e-4
    ratio = np.abs(after[audible]) / np.abs(before[audible])
    assert np.all(ratio <= 1.0 + 1e-5), "two-layer render boosted a sample"
    assert np.all(ratio >= cap - 1e-5), "two-layer sample exceeded the 3 dB cap"
    near(rms_db(after, 145.0, 146.0) - rms_db(before, 145.0, 146.0),
         -3.0, 0.05, "capped overlap gain")
    near(saved["lufs"], -14.0, 0.15, "overlap target")
    assert saved["peak"] <= -1.1
    return {"kinds": kinds, "maxReductionDb": intra["maxReductionDb"]}


@test_case("Sustained Layer 2 works with matching, modes and four formats")
def test_sustained_modes_and_formats():
    matched = export(ENGINE, [LATE70, LATE70_4], target=-14, matchSelection=True,
                     intraTrackLevel=True)
    matched_rows = [row for row in matched["rows"] if row["kind"] == "matched"]
    assert len(matched_rows) == 1 and len(matched["saved"]) == 2
    data = manifest(matched)
    strengths = [track["intraTrackLevel"]["segments"][0]["reductionDb"]
                 for track in data["tracks"]]
    near(strengths[0], 1.5, 0.05, "matched sustained 1.5")
    near(strengths[1], 1.0, 0.05, "matched sustained 1.0")
    assert all(track["intraTrackLevel"]["segments"][0]["kind"] == "sustained"
               for track in data["tracks"])
    assert all(abs(row["lufs"] - matched_rows[0]["lufs"]) <= 0.101 and row["peak"] <= -1.1
               for row in matched["saved"])
    result = {"matched": matched_rows[0]["lufs"], "strengths": strengths}

    for fmt in ("alac", "wav", "flac", "mp3"):
        exported = export(ENGINE, [LATE70], format=fmt, target=-14, intraTrackLevel=True)
        saved = record(exported)
        track = manifest(exported)["tracks"][0]
        assert track["intraTrackLevel"]["segments"][0]["kind"] == "sustained", fmt
        near(saved["lufs"], -14.0, 0.21, fmt + " target")
        assert saved["peak"] <= -1.1, (fmt, saved["peak"])
        result[fmt] = saved["lufs"]

    natural = export(ENGINE, [LATE70], target=-14, preset="natural", deHarsh="gentle",
                     highpass=True, format="wav", intraTrackLevel=True)
    natural_data = manifest(natural)
    assert natural_data["tracks"][0]["intraTrackLevel"]["segments"][0]["kind"] == "sustained"
    assert natural_data["highpass"] is True and natural_data["deHarsh"] == "gentle"
    near(record(natural)["lufs"], -14.0, 0.15, "natural target")

    restore = export(ENGINE, [LATE70], target=-14, masteringMode="restore",
                     intraTrackLevel=True)
    restore_data = manifest(restore)
    assert restore_data["masteringMode"] == "restore"
    assert restore_data["tracks"][0]["masteringMode"] == "restore"
    assert restore_data["tracks"][0]["intraTrackLevel"]["segments"][0]["kind"] == "sustained"
    near(record(restore)["lufs"], -14.0, 0.15, "restore target")
    return result


@test_case("No-op shapes leave the stage PCM untouched")
def test_noops():
    cases = [
        ("constant", CONSTANT, {"no-candidate"}),
        ("+2 dB", PLUS_TWO, {"no-candidate"}),
        ("1 s burst", SPIKE, {"not-sustained", "no-candidate", "unstable"}),
        ("crescendo", CRESCENDO, {"gradual", "unstable", "no-candidate"}),
        ("repeated A/chorus", REPEATED, {"repeated-dynamics"}),
        ("quiet introduction", QUIET_INTRO, {"quiet-intro"}),
        ("drop chorus", DROP_CHORUS, {"earlier-comparable-high", "repeated-dynamics"}),
    ]
    reasons = {}
    for label, source, expected in cases:
        capture = new_dir("capture-noop-")
        result = export(ENGINE, [source], target=-14, intraTrackLevel=True,
                        env_extra={"CHIKA_TEST_CAPTURE_AUDIO": str(capture)})
        data = manifest(result)
        intra = data["tracks"][0]["intraTrackLevel"]
        assert intra["applied"] is False, (label, intra)
        assert intra["skipReason"] in expected, (label, intra)
        assert (capture / "intra-pre-48k-1.f32").read_bytes() == \
            (capture / "intra-post-48k-1.f32").read_bytes(), f"{label}: PCM changed"
        reasons[label] = intra["skipReason"]
        print(f"  {label}: {intra['skipReason']} / {intra['skipReasonText']}", flush=True)
    return reasons


@test_case("Album matching and per-track state; failed track excluded")
def test_album_and_failure():
    separate = export(ENGINE, [STEP30, CONSTANT], target=-14, matchSelection=False,
                      intraTrackLevel=True)
    assert not any(row["kind"] == "matched" for row in separate["rows"])
    assert len(separate["saved"]) == 2
    separate_data = manifest(separate)
    assert separate_data["tracks"][0]["intraTrackLevel"]["applied"] is True
    assert separate_data["tracks"][1]["intraTrackLevel"]["applied"] is False
    assert separate_data["tracks"][1]["intraTrackLevel"]["skipReason"] == "no-candidate"
    assert "・曲内音量補正" in Path(separate["saved"][0]["key"]).parent.name
    assert "・音量統一" not in Path(separate["saved"][0]["key"]).parent.name

    result = export(ENGINE, [STEP30, CONSTANT], target=-14, matchSelection=True,
                    intraTrackLevel=True)
    matched = [row for row in result["rows"] if row["kind"] == "matched"]
    assert len(matched) == 1, matched
    data = manifest(result)
    assert data["intraTrackLevel"] is True and data["matchSelectionApplied"] is True
    assert data["tracks"][0]["intraTrackLevel"]["applied"] is True
    assert data["tracks"][1]["intraTrackLevel"]["applied"] is False
    assert data["tracks"][1]["intraTrackLevel"]["skipReason"] == "no-candidate"
    assert len(result["saved"]) == 2
    assert all(abs(row["lufs"] - matched[0]["lufs"]) <= 0.101 and row["peak"] <= -1.1
               for row in result["saved"])
    assert "・音量統一" in Path(result["saved"][0]["key"]).parent.name
    assert "・曲内音量補正" in Path(result["saved"][0]["key"]).parent.name

    capture = new_dir("capture-failure-")
    failed_run = export(
        ENGINE, [MIDDLE, CONSTANT], target=-14, matchSelection=True,
        intraTrackLevel=True,
        env_extra={"CHIKA_TEST_INTRA_FAIL_INDEX": "1",
                   "CHIKA_TEST_CAPTURE_AUDIO": str(capture)},
    )
    assert failed_run["failed"] and failed_run["failed"][0]["index"] == 1
    assert "曲内音量補正" in failed_run["failed"][0]["message"]
    assert len(failed_run["saved"]) == 1 and failed_run["saved"][0]["index"] == 2
    failed_manifest = manifest(failed_run)
    failed_track = failed_manifest["tracks"][0]
    assert failed_track["status"] == "failed" and "曲内音量補正" in failed_track["error"]
    assert failed_track["intraTrackLevel"]["applied"] is False
    assert failed_track["intraTrackLevel"]["skipReason"] == "failed"
    assert failed_manifest["tracks"][1]["status"] == "saved"
    matched_failed = [row for row in failed_run["rows"] if row["kind"] == "matched"]
    assert len(matched_failed) == 1
    assert abs(failed_run["saved"][0]["lufs"] - matched_failed[0]["lufs"]) <= 0.101
    assert not list(failed_run["dest"].rglob(".working-*"))
    assert not (capture / "intra-post-48k-1.f32").exists()
    assert (capture / "intra-post-48k-2.f32").exists()
    return {"matched": matched[0]["lufs"], "failure": failed_run["failed"][0]["message"]}


@test_case("CD target and reference loudness keep the stage correction")
def test_targets():
    detail = {}
    for key, options in {
        "CD -10": {"target": -10},
        "reference -12.5": {"target": -10, "referenceLUFS": -12.5},
    }.items():
        capture = new_dir("capture-target-")
        result = export(ENGINE, [STEP30], intraTrackLevel=True,
                        env_extra={"CHIKA_TEST_CAPTURE_AUDIO": str(capture)},
                        **options)
        saved = record(result)
        data = manifest(result)
        wanted = -10.0 if key == "CD -10" else -12.5
        near(saved["lufs"], wanted, 0.15, key)
        assert data["tracks"][0]["intraTrackLevel"]["applied"] is True
        finished = short_term(saved["key"])
        first = med(finished, 4.0, 11.0)
        near(med(finished, 19.0, 26.0) - first, 3.0, 0.5, key + " high")
        near(med(finished, 27.0, 29.0) - first, 3.0, 0.5, key + " tail")
        if key.startswith("reference"):
            assert data["requestedTargetLUFS"] == -10.0
            assert data["targetLUFS"] == -12.5
            assert data["referenceLUFS"] == -12.5
        detail[key] = saved["lufs"]
    return detail


@test_case("Mode, correction order and output formats")
def test_modes_and_formats():
    natural = export(
        ENGINE, [STEP30], target=-14, preset="natural", deHarsh="gentle",
        highpass=True, format="wav", intraTrackLevel=True,
    )
    natural_saved = record(natural)
    natural_data = manifest(natural)
    assert natural_data["tracks"][0]["intraTrackLevel"]["applied"] is True
    near(natural_saved["lufs"], -14.0, 0.15, "natural target")
    assert natural_data["deHarsh"] == "gentle"
    assert natural_data["highpass"] is True

    restore = export(ENGINE, [STEP30], target=-14, masteringMode="restore",
                     intraTrackLevel=True)
    restore_data = manifest(restore)
    assert restore_data["masteringMode"] == "restore"
    assert restore_data["tracks"][0]["masteringMode"] == "restore"
    assert restore_data["tracks"][0]["intraTrackLevel"]["applied"] is True
    near(record(restore)["lufs"], -14.0, 0.15, "restore target")

    format_results = {}
    for fmt in ("alac", "wav", "flac", "mp3"):
        result = export(ENGINE, [STEP30], format=fmt, target=-14, intraTrackLevel=True)
        saved = record(result)
        data = manifest(result)
        assert data["tracks"][0]["intraTrackLevel"]["applied"] is True, (fmt, data["tracks"][0])
        assert "・曲内音量補正" in Path(saved["key"]).parent.name
        near(saved["lufs"], -14.0, 0.21, fmt + " target")
        assert saved["peak"] <= -1.1, (fmt, saved["peak"])
        finished = short_term(saved["key"])
        first = med(finished, 5.0, 11.0)
        near(med(finished, 19.0, 26.0) - first, 3.0, 0.6, fmt + " high")
        near(med(finished, 27.0, 29.0) - first, 3.0, 0.6, fmt + " tail")
        format_results[fmt] = round(med(finished, 19.0, 26.0) - first, 2)
    return {"restoreStatus": restore_data["tracks"][0]["restoreStatus"], **format_results}


@test_case("Peak-limiter reduction stays separate from intra-track reduction")
def test_limiter_separation():
    result = export(ENGINE, [PEAKY_STEP], target=-10, intraTrackLevel=True)
    saved = record(result)
    data = manifest(result)
    track = data["tracks"][0]
    assert track["intraTrackLevel"]["applied"] is True, track["intraTrackLevel"]
    near(track["intraTrackLevel"]["maxReductionDb"], 3.0, 0.1, "intra-track maximum")
    assert track["reduction"] > 0.1, track["reduction"]
    assert saved["peak"] <= -1.1
    print(f"  limiter GR {track['reduction']:.1f} dB / intra-track "
          f"{track['intraTrackLevel']['maxReductionDb']:.1f} dB / final {saved['lufs']:.1f} LUFS",
          flush=True)
    return {"limiterReductionDb": track["reduction"],
            "intraReductionDb": track["intraTrackLevel"]["maxReductionDb"],
            "finalLufs": saved["lufs"]}


@test_case("Cancellation during stage analysis leaves no working files")
def test_cancel():
    trigger = lambda row: row.get("kind") == "progress" and row.get("message") == "曲内の音量変化を解析中"
    result = export(
        ENGINE, [STEP30], target=-14, intraTrackLevel=True,
        env_extra={"CHIKA_TEST_INTRA_DELAY_MS": "700"},
        on_event=trigger,
    )
    assert not result["saved"], result["rows"]
    assert result["rows"][-1]["kind"] == "stopped"
    assert not list(result["dest"].rglob(".working-*"))
    assert not [path for path in result["dest"].iterdir() if path.is_dir()]

    # With two tracks, one finished file and the interrupted track must remain
    # distinguishable in export.json.  Only track 2 is delayed so track 1 saves
    # first and the cancellation lands while track 2 is still in the stage.
    partial = export(
        ENGINE, [STEP30, CONSTANT], target=-14, matchSelection=False,
        intraTrackLevel=True,
        env_extra={"CHIKA_TEST_INTRA_DELAY_MS": "5000",
                   "CHIKA_TEST_INTRA_DELAY_INDEX": "2"},
        on_event=lambda row: row.get("kind") == "saved",
    )
    assert len(partial["saved"]) == 1 and partial["rows"][-1]["kind"] == "stopped"
    interrupted = manifest(partial)
    assert interrupted["intraTrackLevel"] is True
    statuses = [track["status"] for track in interrupted["tracks"]]
    assert statuses.count("saved") == 1 and statuses.count("notProcessed") == 1, statuses
    untouched = next(track for track in interrupted["tracks"] if track["status"] == "notProcessed")
    assert untouched["intraTrackLevel"]["requested"] is True
    assert untouched["intraTrackLevel"]["applied"] is False
    assert untouched["intraTrackLevel"]["skipReason"] == "not-processed", untouched
    assert not list(partial["dest"].rglob(".working-*"))
    return {"events": [row["kind"] for row in result["rows"] if row["kind"] != "progress"],
            "partialStatuses": statuses}


@test_case("Apollo + intra-track correction (when the model is available)")
def test_apollo():
    model_candidates = [
        os.environ.get("APOLLO_MODEL"),
        str(Path.home() / "Models/audio-cpp/Apollo-GGUF/apollo-orig.gguf"),
        str(Path.home() / "Library/Application Support/Chika Mastering Lab/Addons/Apollo/apollo-orig.gguf"),
    ]
    model = next((Path(value) for value in model_candidates if value and Path(value).is_file()), None)
    if model is None:
        print("SKIP Apollo + intra-track: model not available on this machine", flush=True)
        return {"skipped": "apollo model unavailable"}
    library = new_dir("apollo-library-")
    addon = library / "Addons/Apollo"
    addon.mkdir(parents=True)
    (addon / "apollo-orig.gguf").symlink_to(model)
    source = fixture("apollo-step", [(12.0, 0.0, 0.0), (12.0, 6.0, 6.0)])
    result = export(
        ENGINE, [source], target=-14, apollo=True, library=str(library),
        intraTrackLevel=True,
        timeout=1200,
    )
    saved = record(result)
    data = manifest(result)
    assert data["apollo"] is True and data["tracks"][0]["apolloApplied"] is True
    assert data["tracks"][0]["intraTrackLevel"]["applied"] is True
    near(saved["lufs"], -14.0, 0.15, "Apollo target")
    finished = short_term(saved["key"])
    first = med(finished, 4.0, 10.0)
    near(med(finished, 16.0, 20.0) - first, 3.0, 0.6, "Apollo early difference")
    near(med(finished, 20.5, 23.0) - first, 3.0, 0.6, "Apollo tail difference")
    return {"apolloApplied": True, "stageApplied": True}


def main():
    assert FFMPEG.is_file() and FFPROBE.is_file(), "bundled FFmpeg tools are required"
    tests = [
        test_off, test_high_step, test_middle, test_tail_boundaries, test_temporary_dip,
        test_duration_boundary, test_slow_decline_release, test_sustained_layer,
        test_sustained_protections, test_two_layer_overlap, test_sustained_modes_and_formats,
        test_noops, test_album_and_failure, test_targets, test_modes_and_formats,
        test_limiter_separation, test_cancel, test_apollo,
    ]
    print(f"Engine: {ENGINE}", flush=True)
    if BASELINE:
        print(f"Baseline: {BASELINE}", flush=True)
    for test in tests:
        test()
    report_path = ROOT / ".build/intra-track/intra-track-report.json"
    report_path.parent.mkdir(parents=True, exist_ok=True)
    report_path.write_text(json.dumps({"cases": RESULTS}, ensure_ascii=False, indent=2))
    print(f"Report: {report_path}", flush=True)
    print(f"PASS intra-track export ({len(RESULTS)} cases)", flush=True)
    # The report is useful on failure; remove successful temporary media.
    shutil.rmtree(WORK, ignore_errors=True)


if __name__ == "__main__":
    main()
