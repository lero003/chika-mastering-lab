"""Real-model stress/cancellation checks for the shared Metal inference gate.

Usage:
  .venv/bin/python tests/prelistening_inference.py <hook-runner> \
      --apollo-model PATH --stem-model PATH --out DIR

The hook runner must be a CHIKA_ENABLE_TEST_HOOKS build.  Four copies of the
same 30 s programme are processed with Apollo + all seven options.  The
manifest's test-only diagnostics then report the peak number of simultaneous
inference leases.  Separate runs exercise waiting cancellation and exception
release, then the next track.
"""
from __future__ import annotations
import argparse
import json
import os
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
RATE = 48_000
ALL_OPTIONS = {
    "sideClarity": True, "upperSide": True, "preserveAir": True,
    "presence": True, "body": True, "localizedApollo": True,
    "stemRepair": True,
}


def write_json(path, obj):
    path.write_text(json.dumps(obj, ensure_ascii=False, indent=2))


def make_wavs(ffmpeg, directory):
    source = ROOT / "runs/20261228-122430-stage1/validation/stage_pcm/side-input-08.f32"
    raw = np.fromfile(source, dtype="<f4").reshape(-1, 2)
    clip = raw[118 * RATE:148 * RATE]
    paths = []
    for index in range(1, 5):
        path = directory / f"track-{index:02d}.wav"
        proc = subprocess.run(
            [str(ffmpeg), "-v", "error", "-y", "-f", "f32le", "-ar", str(RATE),
             "-ac", "2", "-i", "pipe:0", "-c:a", "pcm_f32le", str(path)],
            input=np.ascontiguousarray(clip, dtype="<f4").tobytes(),
            capture_output=True)
        if proc.returncode:
            raise RuntimeError(proc.stderr.decode(errors="replace"))
        paths.append(path)
    return paths


def model_library(directory, apollo, stem):
    library = directory / "library"
    (library / "Addons/Apollo").mkdir(parents=True, exist_ok=True)
    (library / "Addons/Stems").mkdir(parents=True, exist_ok=True)
    for source, target in (
        (apollo, library / "Addons/Apollo/apollo-orig.gguf"),
        (stem, library / "Addons/Stems/bs-roformer-ep368-q8_0.gguf"),
    ):
        try:
            os.link(source, target)
        except OSError:
            shutil.copy2(source, target)
    return library


def process_table():
    output = subprocess.check_output(["ps", "-axo", "pid=,ppid=,rss=,comm="], text=True)
    table = {}
    for line in output.splitlines():
        pieces = line.strip().split(None, 3)
        if len(pieces) == 4:
            table[int(pieces[0])] = (int(pieces[1]), int(pieces[2]) * 1024, pieces[3])
    return table


def descendants(root, table):
    children = {}
    for pid, (parent, _, _) in table.items():
        children.setdefault(parent, []).append(pid)
    result, stack = [], [root]
    while stack:
        pid = stack.pop()
        if pid in table:
            result.append(pid)
        stack.extend(children.get(pid, []))
    return result


def directory_bytes(path):
    total = 0
    for root, _, files in os.walk(path):
        for name in files:
            try:
                total += os.path.getsize(os.path.join(root, name))
            except OSError:
                pass
    return total


def working_bytes(destination):
    total = 0
    for path in Path(destination).glob("*/.working-*"):
        total += directory_bytes(path)
    return total


def run_request(
    engine,
    request_path,
    log_path,
    err_path,
    env,
    cancel_message=None,
    timeout=1800,
):
    destination = Path(json.loads(request_path.read_text())["destination"])
    destination.mkdir(parents=True, exist_ok=True)
    cancel_marker = request_path.with_suffix(".cancel")
    cancel_marker.unlink(missing_ok=True)
    with log_path.open("wb") as out, err_path.open("wb") as error:
        child = subprocess.Popen([str(engine), str(request_path)], cwd=ROOT, env=env,
                                 stdout=out, stderr=error)
        start = time.time()
        peak_tree = peak_engine = peak_working = 0
        peak_commands = {}
        cancel_seen_at = cancel_sent_at = None
        cancel_seen = False
        log_offset = 0
        last_disk = 0.0
        timed_out = False
        while child.poll() is None:
            now = time.time()
            if now - start > timeout:
                timed_out = True
                child.kill()
                break
            try:
                table = process_table()
                tree = descendants(child.pid, table)
                total = sum(table[pid][1] for pid in tree if pid in table)
                engine_rss = table.get(child.pid, (0, 0, ""))[1]
                peak_tree = max(peak_tree, total)
                peak_engine = max(peak_engine, engine_rss)
                for pid in tree:
                    if pid in table:
                        name = Path(table[pid][2]).name
                        peak_commands[name] = max(peak_commands.get(name, 0), table[pid][1])
            except Exception:
                pass
            if now - last_disk >= 0.5:
                peak_working = max(peak_working, working_bytes(destination))
                last_disk = now
            if cancel_message:
                with log_path.open("rb") as reader:
                    reader.seek(log_offset)
                    chunk = reader.read()
                    log_offset = reader.tell()
                if chunk:
                    text = chunk.decode(errors="replace")
                    if not cancel_seen and cancel_message in text:
                        cancel_seen = True
                        cancel_seen_at = time.time()
                    if cancel_seen and cancel_sent_at is None and time.time() - cancel_seen_at >= 0.5:
                        cancel_marker.touch()
                        cancel_sent_at = time.time()
            time.sleep(0.1)
        if child.poll() is None:
            child.wait(timeout=120)
        finish = time.time()
        peak_working = max(peak_working, working_bytes(destination))
        cancel_marker.unlink(missing_ok=True)
    events = []
    for line in log_path.read_text(errors="replace").splitlines():
        try:
            events.append(json.loads(line))
        except json.JSONDecodeError:
            pass
    error_text = err_path.read_text(errors="replace")
    return {
        "returnCode": child.returncode,
        "elapsedSeconds": finish - start,
        "timedOut": timed_out,
        "peakEngineRssBytes": peak_engine,
        "peakProcessTreeRssBytes": peak_tree,
        "peakPerCommandRssBytes": peak_commands,
        "peakWorkingBytes": peak_working,
        "events": events,
        "stderr": error_text,
        "cancelSeen": cancel_seen,
        "cancelDelayAfterMarkerSeconds": (finish - cancel_sent_at)
            if cancel_sent_at is not None else None,
    }


def base_payload(library, destination, paths, options):
    return {
        "root": str(library), "library": str(library),
        "paths": [str(path) for path in paths],
        "destination": str(destination), "format": "wav",
        "preset": "natural", "deHarsh": "gentle", "target": -14,
        "highpass": True, "apollo": True, "matchSelection": False,
        "intraTrackLevel": False, "masteringMode": "restore",
        "restoreOptions": options,
    }


def env_for(work, extra=None):
    env = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(work / "home"),
           "LANG": "ja_JP.UTF-8"}
    if extra:
        env.update(extra)
    return env


def only_manifest(destination):
    files = list(Path(destination).glob("*/export.json"))
    assert len(files) == 1, [str(p) for p in files]
    return json.loads(files[0].read_text())


def leftover_staging(destination):
    return [str(p) for p in Path(destination).rglob("*")
            if p.name.startswith(".working-") or p.name.startswith(".replacing-")]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("engine", type=Path)
    parser.add_argument("--apollo-model", type=Path, required=True)
    parser.add_argument("--stem-model", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    engine = args.engine.resolve()
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        raise SystemExit("system ffmpeg is required for fixture generation")
    args.out.mkdir(parents=True, exist_ok=True)
    summary = {}

    with tempfile.TemporaryDirectory(prefix="chika-inference-") as temp:
        work = Path(temp)
        (work / "home").mkdir()
        inputs = make_wavs(ffmpeg, work)
        library = model_library(work, args.apollo_model, args.stem_model)

        # 1. Four all-seven tracks, Apollo + BS-RoFormer.
        stress_dest = work / "stress"
        payload = base_payload(library, stress_dest, inputs, ALL_OPTIONS)
        request = work / "stress.json"
        write_json(request, payload)
        run = run_request(engine, request, args.out / "stress.jsonl",
                          args.out / "stress.stderr", env_for(work))
        manifest = only_manifest(stress_dest)
        tracks = manifest["tracks"]
        diagnostics = manifest.get("testDiagnostics", {})
        events = run.pop("events")
        checks = {
            "fourTracksSaved": len(tracks) == 4 and all(t["status"] == "saved" for t in tracks),
            "allApolloInference": all(
                t.get("apolloInferenceExecuted") is True
                and t["restoreOptions"]["localizedApollo"]["inferenceExecuted"] is True
                for t in tracks),
            "fourStemInferences": all(
                t["restoreOptions"]["stemRepair"]["inferenceExecuted"] for t in tracks),
            "stemAdoptedAll": all(
                t["restoreOptions"]["stemRepair"]["applied"] for t in tracks),
            "soloInference": diagnostics.get("inferenceCalls") == 8
                and diagnostics.get("inferencePeakConcurrent") == 1,
            "stagingCleaned": not leftover_staging(stress_dest),
            "noFailedEvents": not [e for e in events if e["kind"] == "failed"],
        }
        summary["stress"] = {
            "run": run, "diagnostics": diagnostics, "checks": checks,
            "tracks": [{
                "index": t["index"], "status": t["status"],
                "apolloApplied": t["apolloApplied"],
                "apolloInferenceExecuted": t.get("apolloInferenceExecuted"),
                "stemInference": t["restoreOptions"]["stemRepair"]["inferenceExecuted"],
                "stemApplied": t["restoreOptions"]["stemRepair"]["applied"],
                "stemAdoptionSeconds": t["restoreOptions"]["stemRepair"]["adoptionSeconds"],
                "localizedInference": t["restoreOptions"]["localizedApollo"]["inferenceExecuted"],
                "localizedApplied": t["restoreOptions"]["localizedApollo"]["applied"],
            } for t in tracks],
        }
        if not all(checks.values()):
            raise AssertionError({"stress": checks})

        # 2. Cancellation while one lease is held and other tracks are waiting.
        cancel_dest = work / "cancel"
        cancel_request = work / "cancel.json"
        write_json(cancel_request, base_payload(library, cancel_dest, inputs, ALL_OPTIONS))
        cancel = run_request(
            engine, cancel_request, args.out / "cancel.jsonl",
            args.out / "cancel.stderr", env_for(work, {"CHIKA_TEST_APOLLO_HOLD_MS": "8000"}),
            cancel_message="帯域を復元中（Apollo）")
        cancel_events = cancel.pop("events")
        cancel_checks = {
            "cancelled": cancel["returnCode"] == 0 and cancel["cancelSeen"] is True
                and any(e.get("kind") == "stopped" for e in cancel_events),
            "noSaved": not any(e.get("kind") == "saved" for e in cancel_events)
                and not list(cancel_dest.glob("*/export.json")),
            "quickExit": cancel["cancelDelayAfterMarkerSeconds"] is not None
                and cancel["cancelDelayAfterMarkerSeconds"] < 4.0,
            "stagingCleaned": not leftover_staging(cancel_dest),
        }
        summary["cancel"] = {"run": cancel, "checks": cancel_checks}
        if not all(cancel_checks.values()):
            raise AssertionError({"cancel": cancel_checks})

        # 3. An Apollo exception after acquiring the lease must release it so
        #    the next track can finish.
        release_dest = work / "release"
        release_request = work / "release.json"
        release_payload = base_payload(library, release_dest, inputs[:2], {})
        release_payload["restoreOptions"] = None
        del release_payload["restoreOptions"]
        write_json(release_request, release_payload)
        release = run_request(
            engine, release_request, args.out / "release.jsonl",
            args.out / "release.stderr", env_for(work, {"CHIKA_TEST_INFERENCE_FAIL_INDEX": "1"}))
        release_events = release.pop("events")
        release_manifest = only_manifest(release_dest)
        release_tracks = release_manifest["tracks"]
        release_checks = {
            "oneFailedOneSaved": [t["status"] for t in release_tracks].count("failed") == 1
                and [t["status"] for t in release_tracks].count("saved") == 1,
            "nextTrackResumed": release_manifest.get("testDiagnostics", {}).get("inferenceCalls") == 2
                and release_manifest.get("testDiagnostics", {}).get("inferencePeakConcurrent") == 1,
            "failedEventPresent": any(e.get("kind") == "failed" for e in release_events),
            "stagingCleaned": not leftover_staging(release_dest),
        }
        summary["release_apollo"] = {
            "run": release, "tracks": [{"index": t["index"], "status": t["status"]}
                                       for t in release_tracks],
            "diagnostics": release_manifest.get("testDiagnostics", {}),
            "checks": release_checks,
        }
        if not all(release_checks.values()):
            raise AssertionError({"release": release_checks})

        # 4. The same exception path in the BS-RoFormer inference.
        stem_fail_dest = work / "stem-fail"
        stem_fail_request = work / "stem-fail.json"
        stem_fail_payload = base_payload(
            library, stem_fail_dest, inputs[:2], {"stemRepair": True})
        stem_fail_payload["apollo"] = False
        write_json(stem_fail_request, stem_fail_payload)
        stem_fail = run_request(
            engine, stem_fail_request, args.out / "stem-fail.jsonl",
            args.out / "stem-fail.stderr",
            env_for(work, {"CHIKA_TEST_STEM_INFERENCE_FAIL_INDEX": "1"}))
        stem_fail_events = stem_fail.pop("events")
        stem_fail_manifest = only_manifest(stem_fail_dest)
        stem_tracks = stem_fail_manifest["tracks"]
        stem_diagnostics = stem_fail_manifest.get("testDiagnostics", {})
        stem_fail_checks = {
            "bothSavedWithBase": len(stem_tracks) == 2
                and all(t["status"] == "saved" for t in stem_tracks)
                and stem_tracks[0]["restoreOptions"]["stemRepair"]["reason"]
                    == "runtime-launch-failed"
                and stem_tracks[1]["restoreOptions"]["stemRepair"]["inferenceExecuted"],
            "nextStemInferenceRan": stem_diagnostics.get("inferenceCalls") == 2
                and stem_diagnostics.get("inferencePeakConcurrent") == 1,
            "stagingCleaned": not leftover_staging(stem_fail_dest),
        }
        summary["release_stem"] = {
            "run": stem_fail,
            "tracks": [{"index": t["index"], "status": t["status"],
                        "stemReason": t["restoreOptions"]["stemRepair"]["reason"]}
                       for t in stem_tracks],
            "diagnostics": stem_diagnostics,
            "checks": stem_fail_checks,
        }
        if not all(stem_fail_checks.values()):
            raise AssertionError({"stemRelease": stem_fail_checks})

    write_json(args.out / "summary.json", summary)
    print(json.dumps({
        "stress": summary["stress"]["diagnostics"],
        "stressSeconds": round(summary["stress"]["run"]["elapsedSeconds"], 2),
        "stressChecks": summary["stress"]["checks"],
        "cancelChecks": summary["cancel"]["checks"],
        "cancelDelay": summary["cancel"]["run"]["cancelDelayAfterMarkerSeconds"],
        "releaseChecks": summary["release_apollo"]["checks"],
        "stemReleaseChecks": summary["release_stem"]["checks"],
    }, ensure_ascii=False, indent=2))
    print("PASS shared Metal inference, cancellation and exception release")


if __name__ == "__main__":
    main()
