"""End-to-end checks for the optional restore-beta additions.

Usage:
  .venv/bin/python tests/additional_options_export.py <hook-enabled ChikaEngine>
      [--apollo-model PATH] [--stem-model PATH] [--baseline-engine PATH]

The pure DSP, compatibility, validation and cancellation checks always run.
Real Apollo/BS-RoFormer inference checks run when their models are supplied.
No listening evaluation is implied by these tests.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import struct
import subprocess
import tempfile
import unicodedata
import wave
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
SR = 48_000
WORK = Path(tempfile.mkdtemp(prefix="chika-additional-options-"))
ALL_OPTIONS = [
    "sideClarity", "upperSide", "preserveAir", "presence",
    "body", "localizedApollo", "stemRepair",
]
FIVE_OPTIONS = ["sideClarity", "upperSide", "preserveAir", "presence", "body"]


def check(condition, message):
    if not condition:
        raise AssertionError(message)
    print("PASS", message)


def new_dir(name):
    path = WORK / name
    path.mkdir(parents=True, exist_ok=True)
    return path


def write_float_wav(path, audio):
    audio = np.ascontiguousarray(audio, dtype="<f4")
    proc = subprocess.run(
        [str(FFMPEG), "-v", "error", "-y", "-f", "f32le", "-ar", str(SR), "-ac", "2",
         "-i", "pipe:0", "-c:a", "pcm_f32le", str(path)],
        input=audio.tobytes(), capture_output=True,
    )
    check(proc.returncode == 0, f"fixture written: {path.name}")


def bandlimited_noise(n, lo, hi, seed, rms=1.0):
    freqs = np.fft.rfftfreq(n, 1 / SR)
    spectrum = np.fft.rfft(np.random.default_rng(seed).normal(0, 1, n))
    spectrum[(freqs < lo) | (freqs >= hi)] = 0
    result = np.fft.irfft(spectrum, n)
    return result * rms / np.std(result)


def make_fixtures():
    rng = np.random.default_rng(20261228)
    fixtures = {}
    n = 12 * SR
    white = rng.normal(0, 0.1, (n, 2))
    fixtures["white"] = white
    fixtures["white_path"] = WORK / "white.wav"
    write_float_wav(fixtures["white_path"], white)
    dark = np.column_stack([
        bandlimited_noise(n, 20, 6000, 8, 0.1),
        bandlimited_noise(n, 20, 6000, 9, 0.1),
    ])
    fixtures["dark_path"] = WORK / "dark.wav"
    write_float_wav(fixtures["dark_path"], dark)
    second = rng.normal(0, 0.1, (n, 2))
    fixtures["white2_path"] = WORK / "white2.wav"
    write_float_wav(fixtures["white2_path"], second)
    side = bandlimited_noise(n, 2000, 4500, 5, 0.08)
    mid = rng.normal(0, 0.02, n)
    fixtures["presence_path"] = WORK / "presence.wav"
    write_float_wav(fixtures["presence_path"], np.column_stack((mid + side, mid - side)))
    long = rng.normal(0, 0.1, (30 * SR, 2))
    fixtures["long_path"] = WORK / "long.wav"
    write_float_wav(fixtures["long_path"], long)
    sp = ROOT / "runs/20261228-122430-stage1/validation/stage_pcm/side-input-08.f32"
    if sp.exists():
        raw = np.fromfile(sp, dtype="<f4").reshape(-1, 2)
        available = len(raw) // SR
        for start, end, name in ((118, 148, "stem30.wav"), (242, 259, "apollo30.wav")):
            if start + 10 <= available:
                write_float_wav(WORK / name, raw[start * SR:min(end, available) * SR])
    return fixtures


FFMPEG = Path()


def request(base, options=None, **overrides):
    payload = dict(base)
    payload.update(overrides)
    if options is not None:
        payload["restoreOptions"] = options
    return payload


def base_request(library, destination, paths, **overrides):
    payload = {
        "root": str(library), "library": str(library),
        "paths": [str(path) for path in paths],
        "destination": str(destination),
        "format": "wav", "preset": "natural", "deHarsh": "gentle",
        "target": -14, "highpass": True, "apollo": False,
        "matchSelection": False, "intraTrackLevel": False,
        "masteringMode": "restore",
    }
    payload.update(overrides)
    return payload


def run_engine(engine, payload, env_extra=None, timeout=300):
    request_path = WORK / f"request-{next(COUNTER)}.json"
    request_path.write_text(json.dumps(payload, ensure_ascii=False))
    env = {"PATH": "", "HOME": str(WORK)}
    if env_extra:
        env.update(env_extra)
    proc = subprocess.run(
        [str(engine), str(request_path)], cwd=WORK, env=env,
        capture_output=True, text=True, timeout=timeout,
    )
    check(proc.returncode == 0, f"{engine.name} request completes")
    events = [json.loads(line) for line in proc.stdout.splitlines() if line.strip()]
    check(bool(events) and events[-1]["kind"] == "done", "engine request ends with done")
    request_path.unlink(missing_ok=True)
    return events


def manifest_for(destination):
    files = sorted(Path(destination).glob("*/export.json"))
    if not files:
        return None
    return json.loads(files[0].read_text())


def output_files(destination):
    folder = sorted(Path(destination).glob("*/export.json"))[0].parent
    return sorted(path for path in folder.iterdir() if path.name != "export.json")


def wav_pcm(path):
    data = Path(path).read_bytes()
    assert data[:4] == b"RIFF" and data[8:12] == b"WAVE"
    offset = 12
    while offset + 8 <= len(data):
        name = data[offset:offset + 4]
        size = struct.unpack_from("<I", data, offset + 4)[0]
        start = offset + 8
        if name == b"data":
            return data[start:start + size]
        offset = start + size + (size & 1)
    raise AssertionError(f"no data chunk in {path}")


def wav_pcm24(path):
    raw = wav_pcm(path)
    assert len(raw) % 3 == 0
    values = np.frombuffer(raw, dtype=np.uint8).reshape(-1, 3).astype(np.int32)
    signed = values @ np.array([1, 256, 65536])
    return np.where(signed & 0x800000, signed - 0x1000000, signed)


def check_wav_compatible(first, second, message, max_lsb=1):
    delta = np.abs(wav_pcm24(first) - wav_pcm24(second))
    check(len(delta) > 0 and int(delta.max()) <= max_lsb,
          f"{message} (max {int(delta.max()) if len(delta) else 0} LSB)")


def add_model(library, relative, source):
    target = Path(library) / relative
    target.parent.mkdir(parents=True, exist_ok=True)
    try:
        os.link(source, target)
    except OSError:
        shutil.copy2(source, target)
    return target


def model_library(name, apollo=None, stem=None):
    library = new_dir(name)
    if apollo:
        add_model(library, "Addons/Apollo/apollo-orig.gguf", apollo)
    if stem:
        add_model(library, "Addons/Stems/bs-roformer-ep368-q8_0.gguf", stem)
    return library


def check_reports(track):
    for key in ("sideClarity", "upperSide", "presence"):
        report = track["restoreOptions"][key]
        limit = 1.5 if key == "sideClarity" else 1.0
        check(report["maxReductionDb"] <= limit + 1e-6, f"{key} report respects {limit} dB ceiling")
    check(track["restoreOptions"]["body"]["maxGainDb"] <= 0.5 + 1e-9, "body report respects +0.5 dB ceiling")
    check(track["restoreOptions"]["preserveAir"]["cutoffAfterHz"] <= 19000,
          "preserveAir report never removes the fixed low-pass")


def main():
    global FFMPEG
    global COUNTER
    parser = argparse.ArgumentParser()
    parser.add_argument("engine")
    parser.add_argument("--apollo-model", type=Path)
    parser.add_argument("--stem-model", type=Path)
    parser.add_argument("--baseline-engine", type=Path)
    args = parser.parse_args()
    engine = Path(args.engine).resolve()
    FFMPEG = engine.parent / "ffmpeg"
    check(FFMPEG.exists(), "ffmpeg sibling exists")
    fixtures = make_fixtures()

    apollo_model = args.apollo_model
    if not apollo_model:
        candidate = Path.home() / "Library/Application Support/Chika Mastering Lab/Addons/Apollo/apollo-orig.gguf"
        if candidate.exists():
            apollo_model = candidate
    stem_model = args.stem_model
    if not stem_model:
        for candidate in (
            ROOT / ".build/stage5/model/bs-roformer-ep368-q8_0.gguf",
            Path.home() / "Library/Application Support/Chika Mastering Lab/Addons/Stems/bs-roformer-ep368-q8_0.gguf",
        ):
            if candidate.exists():
                stem_model = candidate
                break
    apollo_model = apollo_model.resolve() if apollo_model and apollo_model.exists() else None
    stem_model = stem_model.resolve() if stem_model and stem_model.exists() else None

    library = new_dir("library-empty")

    # Strict request validation.
    invalid_cases = []
    for label, options in [
        ("not-a-dictionary", []),
        ("unknown-key", {"unknown": True}),
        ("integer-value", {"sideClarity": 1}),
        ("string-value", {"sideClarity": "true"}),
        ("null-value", {"sideClarity": None}),
        ("list-value", {"sideClarity": []}),
    ]:
        invalid_cases.append((label, base_request(library, new_dir(f"invalid-{label}"), [fixtures["white_path"]],
                                                    restoreOptions=options)))
    invalid_cases += [
        ("standard-mode", base_request(library, new_dir("invalid-standard"), [fixtures["white_path"]],
                                       masteringMode="standard", restoreOptions={"sideClarity": True})),
        ("air-without-deharsh", base_request(library, new_dir("invalid-air"), [fixtures["white_path"]],
                                             deHarsh="off", restoreOptions={"preserveAir": True})),
        ("localized-without-apollo", base_request(library, new_dir("invalid-localized"), [fixtures["white_path"]],
                                                 restoreOptions={"localizedApollo": True})),
        ("stem-without-model", base_request(library, new_dir("invalid-stem"), [fixtures["white_path"]],
                                           restoreOptions={"stemRepair": True})),
    ]
    for label, payload in invalid_cases:
        events = run_engine(engine, payload)
        check(any(event["kind"] == "failed" for event in events),
              f"invalid request rejected: {label}")
        check(manifest_for(payload["destination"]) is None, f"invalid request saves nothing: {label}")
    compare = base_request(library, new_dir("compare"), [fixtures["white_path"]],
                           restoreOptions={"sideClarity": True})
    compare.pop("destination")
    events = run_engine(engine, compare)
    check(any(event["kind"] == "failed" for event in events), "comparison rejects additional options")
    reprocess = base_request(library, new_dir("reprocess"), [fixtures["white_path"]],
                             restoreOptions={"body": True}, reprocess=True)
    events = run_engine(engine, reprocess)
    check(any(event["kind"] == "failed" for event in events), "reprocessing rejects additional options")
    measured = {
        "root": str(library), "library": str(library),
        "paths": [str(fixtures["white_path"])], "measureOnly": True,
        "intraTrackLevel": False, "restoreOptions": {"accent": False},
    }
    measured["restoreOptions"] = {"body": True}
    events = run_engine(engine, measured)
    check(any(event["kind"] == "failed" for event in events), "reference measurement rejects additional options")

    # All-false and omitted options follow the legacy path and are bit-identical.
    off_dest, allfalse_dest = new_dir("off"), new_dir("allfalse")
    run_engine(engine, base_request(library, off_dest, [fixtures["white_path"]]))
    run_engine(engine, base_request(library, allfalse_dest, [fixtures["white_path"]],
                                    restoreOptions={key: False for key in ALL_OPTIONS}))
    off_manifest, false_manifest = manifest_for(off_dest), manifest_for(allfalse_dest)
    check("restoreOptions" not in off_manifest and "restoreOptions" not in false_manifest,
          "omitted and all-false options retain the legacy manifest shape")
    check_wav_compatible(output_files(off_dest)[0], output_files(allfalse_dest)[0],
                         "omitted and all-false options are PCM-compatible",
                         max_lsb=1)

    # Five applied-eligible DSP options on white noise.
    pure_dest = new_dir("pure-five")
    events = run_engine(engine, base_request(library, pure_dest, [fixtures["white_path"]],
                                             restoreOptions={key: True for key in FIVE_OPTIONS}))
    manifest = manifest_for(pure_dest)
    track = manifest["tracks"][0]
    check(set(manifest["restoreOptions"]) == set(FIVE_OPTIONS), "manifest lists exactly the five pure options")
    check(set(track["restoreOptions"]) == set(FIVE_OPTIONS), "track record lists exactly the five pure options")
    check_reports(track)
    check(track["restoreOptions"]["sideClarity"].get("combined", {}).get("valid") is True
          and track["restoreOptions"]["presence"].get("combined", {}).get("valid") is True
          and track["restoreOptions"]["sideClarity"]["combined"] ==
              track["restoreOptions"]["presence"]["combined"],
          "side/presence combined reporting is separate and shared without double counting")
    for key in FIVE_OPTIONS:
        check(track["restoreOptions"][key]["requested"] is True, f"{key} is recorded as requested")
    check(track["restoreOptions"]["presence"]["applied"] is False,
          "presence skips non-prominent white-noise Side content")
    folder = unicodedata.normalize("NFC", output_files(pure_dest)[0].parent.name)
    check("追加5項目" in folder,
          "five additional options use the short folder suffix")
    check(all(suffix not in folder for suffix in (
        "左右の滲み抑制", "超高域の広がり", "高域の抜け", "中高域の濁り", "中低域の厚み")),
        "the short suffix replaces the five long option labels")
    manifest_text = (output_files(pure_dest)[0].parent / "export.json").read_text()
    for absolute in (str(WORK), str(library), str(ROOT)):
        check(absolute not in manifest_text, f"manifest contains no absolute path: {absolute}")

    # Deterministic naming: legacy all-off name, short name, duplicates and
    # the same option count with a different setting.  A test-only fixed
    # timestamp makes the collision and byte-length checks reproducible.
    fixed_env = {"CHIKA_TEST_FOLDER_STAMP": "2026-12-28 235959"}
    names_dest = new_dir("folder-names")

    def folder_names():
        return sorted(unicodedata.normalize("NFC", p.parent.name)
                      for p in names_dest.glob("*/export.json"))

    run_engine(engine, base_request(library, names_dest, [fixtures["white_path"]],
                                    format="alac"), env_extra=fixed_env)
    legacy_name = unicodedata.normalize("NFC", folder_names()[0])
    check(legacy_name == "2026-12-28 235959 自然補正 -14 LUFS ALAC・トゲ抜き弱・リストア β",
          f"all-off keeps the legacy folder name ({legacy_name})")
    naming_common = dict(format="alac", target=-17.5, preset="maximum", deHarsh="extreme")
    for attempt in range(2):
        run_engine(engine, base_request(library, names_dest, [fixtures["white_path"]],
                                        restoreOptions={key: True for key in FIVE_OPTIONS},
                                        **naming_common), env_extra=fixed_env)
    expected_short = "2026-12-28 235959 最高補正 -17.5 LUFS ALAC・トゲ抜き極・リストア β・追加5項目"
    names = folder_names()
    check(expected_short in names and expected_short + " (2)" in names,
          "same option count/settings uses a decimal target and incrementing serial")
    check(len(names) == 3 and len(set(names)) == 3,
          "duplicate saves create a second folder without overwriting the first")
    run_engine(engine, base_request(library, names_dest, [fixtures["white_path"]],
                                    restoreOptions={key: True for key in FIVE_OPTIONS},
                                    format="flac", target=-14, preset="strong",
                                    deHarsh="medium"), env_extra=fixed_env)
    expected_other = "2026-12-28 235959 強め補正 -14 LUFS FLAC・トゲ抜き中・リストア β・追加5項目"
    check(expected_other in folder_names(),
          "the same option count with another setting is saved separately")
    for name in folder_names():
        for serial in ("", " (10000)"):
            test_name = name + serial
            check(len(test_name.encode("utf-8")) <= 255
                  and len(unicodedata.normalize("NFD", test_name).encode("utf-8")) <= 255,
                  "every generated folder name fits 255 bytes with a maximum serial")

    # Each of the five pure options works on its own.
    single_inputs = {
        "sideClarity": fixtures["white_path"],
        "upperSide": fixtures["white_path"],
        "presence": fixtures["presence_path"],
        "body": fixtures["white_path"],
        "preserveAir": fixtures["dark_path"],
    }
    for key, input_path in single_inputs.items():
        destination = new_dir(f"single-{key}")
        run_engine(engine, base_request(library, destination, [input_path],
                                        restoreOptions={key: True}))
        manifest = manifest_for(destination)
        if manifest is None:
            raise AssertionError(f"single {key} did not produce a manifest")
        check(set(manifest["restoreOptions"]) == {key},
              f"single {key} is recorded without any other option")
        report = manifest["tracks"][0]["restoreOptions"][key]
        check(report["applied"] is True, f"single {key} applies on its representative signal")

    # A skipped option must leave the finished WAV byte-for-byte equivalent at PCM level.
    skipped_dest = new_dir("skipped-presence")
    run_engine(engine, base_request(library, skipped_dest, [fixtures["white_path"]],
                                    restoreOptions={"presence": True}))
    track = manifest_for(skipped_dest)["tracks"][0]
    check(track["restoreOptions"]["presence"]["applied"] is False,
          "single presence option is skipped on white noise")
    check_wav_compatible(output_files(off_dest)[0], output_files(skipped_dest)[0],
                         "a skipped additional option leaves finished WAV PCM unchanged",
                         max_lsb=1)

    # PreserveAir actually applies to a dark track in the engine path.
    dark_dest = new_dir("dark-air")
    run_engine(engine, base_request(library, dark_dest, [fixtures["dark_path"]],
                                    restoreOptions={"preserveAir": True}))
    air = manifest_for(dark_dest)["tracks"][0]["restoreOptions"]["preserveAir"]
    check(air["applied"] is True and air["cutoffAfterHz"] == 18500,
          "preserveAir is connected to the engine's fixed low-pass")

    # Existing restore fallback pauses all additions and preserves fallback PCM.
    fallback_off, fallback_on = new_dir("fallback-off"), new_dir("fallback-on")
    run_engine(engine, base_request(library, fallback_off, [fixtures["white_path"]]),
               {"CHIKA_TEST_RESTORE_FAIL": "1"})
    run_engine(engine, base_request(library, fallback_on, [fixtures["white_path"]],
                                    restoreOptions={key: True for key in FIVE_OPTIONS}),
               {"CHIKA_TEST_RESTORE_FAIL": "1"})
    fallback_track = manifest_for(fallback_on)["tracks"][0]
    check(fallback_track["restoreStatus"] == "fallback",
          "restore fallback is still recorded")
    for key in FIVE_OPTIONS:
        check(fallback_track["restoreOptions"][key]["reason"] == "restore-fallback",
              f"{key} is paused on existing restore fallback")
    check_wav_compatible(output_files(fallback_off)[0], output_files(fallback_on)[0],
                         "restore fallback with additions equals fallback without additions",
                         max_lsb=1)

    # A side-stage exception fails the track and leaves no saved file.
    fail_dest = new_dir("side-fail")
    events = run_engine(engine, base_request(library, fail_dest, [fixtures["white_path"]],
                                             restoreOptions={"sideClarity": True}),
                        {"CHIKA_TEST_SIDE_FAIL": "1"})
    check(any(event["kind"] == "failed" for event in events)
          and manifest_for(fail_dest) is None,
          "a side-stage exception does not save a track")

    # Representative presets, DeHarsh strengths, HPF and all four formats.
    combinations = [
        ("none", "off", False, "alac", {"sideClarity": True, "upperSide": True}),
        ("strong", "medium", True, "flac", {"sideClarity": True, "presence": True, "body": True}),
        ("maximum", "extreme", True, "mp3", {"upperSide": True, "body": True}),
        ("natural", "gentle", True, "wav", {"preserveAir": True}),
    ]
    for preset, deharsh, hpf, fmt, options in combinations:
        destination = new_dir(f"combo-{preset}-{deharsh}-{fmt}")
        events = run_engine(engine, base_request(
            library, destination, [fixtures["white_path"]], preset=preset,
            deHarsh=deharsh, highpass=hpf, format=fmt, restoreOptions=options))
        manifest = manifest_for(destination)
        check(manifest and manifest["format"] == fmt and manifest["preset"],
              f"options export succeeds: {preset}/{deharsh}/{fmt}")
        check(set(manifest["restoreOptions"]) == set(options), f"options recorded: {preset}/{deharsh}/{fmt}")
        check(len(output_files(destination)) == 1, f"one encoded output exists: {preset}/{deharsh}/{fmt}")

    # Multiple tracks, loudness matching and intra-track level correction.
    pair_dest = new_dir("pair")
    events = run_engine(engine, base_request(
        library, pair_dest, [fixtures["white_path"], fixtures["white2_path"]],
        format="wav", matchSelection=True, intraTrackLevel=True,
        restoreOptions={"sideClarity": True, "upperSide": True, "body": True}))
    pair_manifest = manifest_for(pair_dest)
    check(pair_manifest and len(pair_manifest["tracks"]) == 2
          and pair_manifest["matchSelection"] is True
          and pair_manifest["intraTrackLevel"] is True,
          "options work with two tracks, loudness matching and intra-track level correction")
    check(all("restoreOptions" in track for track in pair_manifest["tracks"]),
          "both tracks record the additional option results")

    # Cancellation during the side stage leaves no staged audio.
    cancel_dest = new_dir("cancel-side")
    payload = base_request(library, cancel_dest, [fixtures["long_path"]],
                           restoreOptions={"sideClarity": True})
    request_path = WORK / "cancel-request.json"
    request_path.write_text(json.dumps(payload))
    env = {"PATH": "", "HOME": str(WORK), "CHIKA_TEST_SIDE_DELAY_MS": "200"}
    child = subprocess.Popen([str(engine), str(request_path)], cwd=WORK, env=env,
                             text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=1)
    saw = False
    cancel_marker = request_path.with_suffix(".cancel")
    rows = []
    for line in child.stdout:
        row = json.loads(line)
        rows.append(row)
        if row.get("kind") == "progress" and "左右の滲み" in (row.get("message") or ""):
            cancel_marker.touch()
            saw = True
    stderr = child.stderr.read()
    code = child.wait(timeout=300)
    request_path.unlink(missing_ok=True)
    cancel_marker.unlink(missing_ok=True)
    check(code == 0 and saw and any(row.get("kind") == "stopped" for row in rows),
          "cancel during a side stage stops the request")
    check(manifest_for(cancel_dest) is None, "cancelled option export saves no track")
    leftovers = [p for p in Path(cancel_dest).rglob("*") if p.name.startswith(".working-")]
    check(not leftovers, "cancelled option export removes staging folders")

    # Baseline compatibility for standard and restore-beta exports with no options.
    if args.baseline_engine and args.baseline_engine.exists():
        baseline = args.baseline_engine.resolve()
        baseline_runtime = new_dir("baseline-runtime")
        baseline_macos = baseline_runtime / "MacOS"
        baseline_macos.mkdir(parents=True, exist_ok=True)
        shutil.copy2(baseline, baseline_macos / "ChikaEngine")
        for tool in ("ffmpeg", "ffprobe"):
            shutil.copy2(engine.parent / tool, baseline_macos / tool)
        frameworks = engine.parent.parent / "Frameworks"
        if frameworks.exists():
            shutil.copytree(frameworks, baseline_runtime / "Frameworks", dirs_exist_ok=True)
        for mode in ("standard", "restore"):
            new_dest, old_dest = new_dir(f"baseline-new-{mode}"), new_dir(f"baseline-old-{mode}")
            common = dict(masteringMode=mode, format="wav", preset="natural",
                          deHarsh="gentle", highpass=True, target=-14)
            run_engine(engine, base_request(library, new_dest, [fixtures["white_path"]], **common))
            run_engine(baseline_macos / "ChikaEngine",
                       base_request(library, old_dest, [fixtures["white_path"]], **common))
            check_wav_compatible(output_files(new_dest)[0], output_files(old_dest)[0],
                                 f"{mode} without additions is PCM-compatible with the pre-change engine",
                                 max_lsb=1)
    else:
        print("SKIP baseline-engine compatibility (no --baseline-engine supplied)")

    # Optional real-model checks.
    if apollo_model:
        apollo_library = model_library("library-apollo", apollo=apollo_model)
        apollo_clip = WORK / "apollo30.wav"
        if not apollo_clip.exists():
            print("SKIP localized Apollo (eighteen-song Stage 1 PCM is unavailable)")
        else:
            normal_dest, localized_dest = new_dir("apollo-normal"), new_dir("apollo-localized")
            run_engine(engine, base_request(apollo_library, normal_dest, [apollo_clip],
                                            apollo=True, format="wav"))
            localized_events = run_engine(
                engine, base_request(apollo_library, localized_dest, [apollo_clip],
                                     apollo=True, format="wav",
                                     restoreOptions={"localizedApollo": True}))
            normal_track = manifest_for(normal_dest)["tracks"][0]
            localized_track = manifest_for(localized_dest)["tracks"][0]
            localized = localized_track["restoreOptions"]["localizedApollo"]
            check(normal_track.get("apolloInferenceExecuted") is True
                  and normal_track["apolloApplied"] is True,
                  "ordinary Apollo records inference and actual application")
            check(localized_track.get("apolloInferenceExecuted") is True,
                  "localized Apollo records the successful inference")
            check(localized_track["apolloApplied"] == localized["applied"],
                  "localized top-level apolloApplied follows the actual mix, not inference")
            saved_localized = next(
                (event for event in localized_events if event.get("kind") == "saved"), None)
            check(saved_localized is not None
                  and saved_localized.get("apolloApplied") == localized["applied"]
                  and saved_localized["restoreOptions"]["localizedApollo"]["applied"] == localized["applied"]
                  and saved_localized["restoreOptions"]["localizedApollo"].get("candidateSeconds")
                      == localized.get("candidateSeconds")
                  and "ranges" in saved_localized["restoreOptions"]["localizedApollo"],
                  "saved event carries detailed localized ranges and matches export.json")
            check(localized["inferenceExecuted"] is True, "localized Apollo reports that inference ran")
            check(localized["maxDropDb"] >= 10.0 or localized["reason"] in
                  ("no-deficit-improvement", "narrowband-peak", "no-sustained-high-band-drop"),
                  "localized Apollo records the inspected high-band drop")
            check(localized["candidateRangeCount"] >= 1
                  and localized["candidateSeconds"] > 0
                  and localized["candidateSeconds"] >= localized["mixedSeconds"],
                  "localized Apollo separates inspected candidates from adopted duration")
            if localized["applied"]:
                check(localized["mixedSeconds"] > 0 and localized["changedSeconds"] > 0
                      and localized["maxSampleDelta"] > 0
                      and len(localized["ranges"]) == localized["selectedRangeCount"] >= 1,
                      "localized Apollo records adopted intervals and actual mixed delta")
                check(any(entry["selectedSeconds"] > 0
                          for entry in localized["bands"].values()),
                      "localized Apollo records the selected target bands")
                check(wav_pcm(output_files(localized_dest)[0]) != wav_pcm(output_files(normal_dest)[0]),
                      "localized Apollo output differs from ordinary Apollo")
            else:
                check(localized["reason"] in ("no-deficit-improvement", "narrowband-peak")
                      and localized["selectedRangeCount"] == 0
                      and localized["mixedSeconds"] == 0
                      and localized["changedSeconds"] == 0
                      and localized["ranges"] == []
                      and localized["remainingPeakIncreaseDb"] == 0,
                      "localized Apollo keeps rejected candidates out of mix/change totals")
                check(localized["candidates"][0]["accepted"] is False
                      and localized["candidates"][0]["reason"] in
                      ("no-deficit-improvement", "narrowband-peak"),
                      "localized Apollo reports why the candidate was not adopted")
                check(wav_pcm(output_files(localized_dest)[0]) != wav_pcm(output_files(normal_dest)[0]),
                      "rejected localized Apollo keeps b rather than the ordinary Apollo output")

            fallback_dest = new_dir("apollo-localized-fallback")
            run_engine(engine, base_request(
                apollo_library, fallback_dest, [apollo_clip],
                apollo=True, format="wav",
                restoreOptions={"localizedApollo": True}),
                {"CHIKA_TEST_RESTORE_FAIL": "1"})
            fallback_track = manifest_for(fallback_dest)["tracks"][0]
            check(fallback_track["restoreStatus"] == "fallback"
                  and fallback_track["restoreOptions"]["localizedApollo"]["reason"] == "restore-fallback"
                  and fallback_track.get("apolloInferenceExecuted") is True
                  and fallback_track["apolloApplied"] is True
                  and fallback_track["restoreOptions"]["localizedApollo"].get("inferenceExecuted") is True,
                  "restore fallback pauses localized mixing, runs ordinary Apollo and records both")

            corrupt_root = new_dir("library-bad-apollo")
            (corrupt_root / "Addons/Apollo").mkdir(parents=True, exist_ok=True)
            (corrupt_root / "Addons/Apollo/apollo-orig.gguf").write_bytes(b"not a model")
            bad_dest = new_dir("bad-apollo")
            events = run_engine(engine, base_request(
                corrupt_root, bad_dest, [WORK / "apollo30.wav"], apollo=True,
                restoreOptions={"localizedApollo": True}))
            check(any(event["kind"] == "failed" for event in events)
                  and manifest_for(bad_dest) is None,
                  "Apollo inference failure is not hidden by the localized option")
    else:
        print("SKIP localized Apollo (no --apollo-model supplied)")

    if stem_model:
        stem_library = model_library("library-stem", stem=stem_model)
        no_overlap_dest = new_dir("stem-no-overlap")
        run_engine(engine, base_request(
            stem_library, no_overlap_dest, [fixtures["white_path"]],
            restoreOptions={"stemRepair": True}))
        no_overlap = manifest_for(no_overlap_dest)["tracks"][0]["restoreOptions"]["stemRepair"]
        check(no_overlap["inferenceExecuted"] is False
              and no_overlap["reason"] == "no-overlap-suspected",
              "stem inference is skipped when vocal/band overlap is not suspected")
        check(no_overlap.get("inputFrames") is None
              and no_overlap.get("vocalFrames") is None
              and no_overlap.get("instrumentalFrames") is None
              and no_overlap.get("alignedFrames") is None
              and no_overlap.get("alignedFramesMeasured") is False,
              "unrun stem inference records unmeasured lengths as null, not zero")
        stem_clip = WORK / "stem30.wav"
        if not stem_clip.exists():
            print("SKIP BS-RoFormer inference (eighteen-song Stage 1 PCM is unavailable)")
        else:
            stem_dest = new_dir("stem-ok")
            events = run_engine(engine, base_request(
                stem_library, stem_dest, [stem_clip],
                restoreOptions={"stemRepair": True}), timeout=600)
            stem = manifest_for(stem_dest)["tracks"][0]["restoreOptions"]["stemRepair"]
            check(stem["inferenceExecuted"] is True, "BS-RoFormer inference is recorded")
            check(stem["applied"] is True and stem["reason"] == "applied",
                  "BS-RoFormer two-stem correction is applied on the eligible track")
            check(stem["residualRmsDb"] <= -35 and stem["remixCorrelation"] >= 0.98
                  and stem["bestLagSamples"] == 0,
                  "stem lengths, polarity, channels, delay and resynthesis pass validation")
            check(stem.get("inputFrames", 0) > 0
                  and stem.get("vocalFrames", 0) > 0
                  and stem.get("instrumentalFrames", 0) > 0
                  and stem.get("alignedFrames") == stem["inputFrames"]
                  and stem.get("inputFramesMeasured") is True
                  and stem.get("vocalFramesMeasured") is True
                  and stem.get("instrumentalFramesMeasured") is True
                  and stem.get("alignedFramesMeasured") is True,
                  "stem records decoded lengths, original counts and aligned real length")
            check(stem["bands"]["2000-4500"]["toneApplied"] is True,
                  "accompaniment-only mud reduction is recorded")
            check(stem["modelId"] == "bs-roformer-ep368-q8_0.gguf"
                  and stem["modelVersion"] and stem["runtimeVersion"],
                  "stem model and runtime versions are recorded")

            # Test fallback while keeping the normal mixing path.
            fallback_stem_dest, fallback_none_dest = new_dir("stem-fallback"), new_dir("stem-none")
            run_engine(engine, base_request(
                stem_library, fallback_stem_dest, [stem_clip], restoreOptions={"stemRepair": True}),
                {"CHIKA_TEST_STEM_FAIL": "1"}, timeout=600)
            run_engine(engine, base_request(stem_library, fallback_none_dest, [stem_clip]),
                       timeout=600)
            fallback_stem = manifest_for(fallback_stem_dest)["tracks"][0]["restoreOptions"]["stemRepair"]
            check(fallback_stem["applied"] is False and fallback_stem["reason"] == "runtime-failed",
                  "stem runtime failure falls back to the 2mix route")
            check_wav_compatible(output_files(fallback_stem_dest)[0],
                                 output_files(fallback_none_dest)[0],
                                 "stem fallback output equals the same request without the stem stage",
                                 max_lsb=1)

            bad_root = model_library("library-bad-stem")
            bad_model = bad_root / "Addons/Stems/bs-roformer-ep368-q8_0.gguf"
            bad_model.parent.mkdir(parents=True, exist_ok=True)
            with bad_model.open("wb") as handle:
                handle.write(b"\x01")
                handle.truncate(172_533_760)
            bad_stem_dest = new_dir("stem-checksum")
            run_engine(engine, base_request(
                bad_root, bad_stem_dest, [stem_clip], restoreOptions={"stemRepair": True}),
                timeout=600)
            bad_stem = manifest_for(bad_stem_dest)["tracks"][0]["restoreOptions"]["stemRepair"]
            check(bad_stem["reason"] == "model-checksum" and bad_stem["applied"] is False,
                  "corrupted stem model falls back to the 2mix route")

            missing_dest = new_dir("stem-missing")
            events = run_engine(engine, base_request(
                new_dir("library-missing-stem"), missing_dest, [stem_clip],
                restoreOptions={"stemRepair": True}))
            check(any(event["kind"] == "failed" for event in events)
                  and manifest_for(missing_dest) is None,
                  "stem option without an installed model is rejected as a dependency error")

            cancel_dest = new_dir("stem-cancel")
            payload = base_request(stem_library, cancel_dest, [stem_clip],
                                   restoreOptions={"stemRepair": True})
            request_path = WORK / "stem-cancel-request.json"
            request_path.write_text(json.dumps(payload))
            env = {"PATH": "", "HOME": str(WORK), "CHIKA_TEST_STEM_DELAY_MS": "1200"}
            child = subprocess.Popen([str(engine), str(request_path)], cwd=WORK, env=env,
                                     text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=1)
            saw = False
            cancel_marker = request_path.with_suffix(".cancel")
            rows = []
            for line in child.stdout:
                row = json.loads(line)
                rows.append(row)
                if row.get("kind") == "progress" and "歌と伴奏を分離中" in (row.get("message") or ""):
                    cancel_marker.touch()
                    saw = True
            stderr = child.stderr.read()
            code = child.wait(timeout=600)
            request_path.unlink(missing_ok=True)
            cancel_marker.unlink(missing_ok=True)
            check(code == 0 and saw and any(row.get("kind") == "stopped" for row in rows),
                  "cancel during stem separation stops the request")
            check(manifest_for(cancel_dest) is None, "cancelled stem export saves no track")
    else:
        print("SKIP BS-RoFormer inference (no --stem-model supplied)")

    stem_clip = WORK / "stem30.wav"
    if apollo_model and stem_model and stem_clip.exists():
        all_library = model_library("library-all7", apollo=apollo_model, stem=stem_model)
        all_dest = new_dir("all-seven")
        events = run_engine(engine, base_request(
            all_library, all_dest, [stem_clip], apollo=True, format="wav",
            restoreOptions={key: True for key in ALL_OPTIONS}), timeout=900)
        manifest = manifest_for(all_dest)
        check(manifest is not None, "all-seven real-model export succeeds")
        track = manifest["tracks"][0]
        check(set(manifest["restoreOptions"]) == set(ALL_OPTIONS)
              and set(track["restoreOptions"]) == set(ALL_OPTIONS),
              "all seven options are recorded together")
        check(track["restoreOptions"]["localizedApollo"]["inferenceExecuted"] is True,
              "all-seven export runs Apollo inference for localizedApollo")
        check(track["restoreOptions"]["stemRepair"]["inferenceExecuted"] is True
              and track["restoreOptions"]["stemRepair"]["applied"] is True,
              "all-seven export runs and adopts BS-RoFormer on the overlap-suspected clip")
        check(track["restoreOptions"]["presence"]["applied"] is True
              and track["restoreOptions"]["sideClarity"]["applied"] is True,
              "stem path applies side/mid-high corrections to accompaniment")
        folder = unicodedata.normalize("NFC", output_files(all_dest)[0].parent.name)
        check("追加7項目" in folder,
              "all-seven folder name uses the short 追加7項目 suffix")
        worst = folder + " (10000)"
        check(len(worst.encode("utf-8")) <= 255
              and len(unicodedata.normalize("NFD", worst).encode("utf-8")) <= 255,
              "all-seven folder name fits 255 UTF-8 bytes with maximum serial in NFC and NFD")
        check(all(field in track["restoreOptions"] for field in ALL_OPTIONS),
              "all seven detailed option records remain in export.json")
    else:
        print("SKIP all-seven real-model combination (models or Stage 1 clip unavailable)")

    print("PASS additional restore-option export suite")
    shutil.rmtree(WORK, ignore_errors=True)


if __name__ == "__main__":
    COUNTER = iter(range(100000))
    main()
