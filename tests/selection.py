"""Local black-box checks for multi-album export. No user music or settings required."""
from pathlib import Path
import json, subprocess, sys, tempfile, wave

import numpy as np

engine = Path(sys.argv[1]).resolve()
rate = 48000


def fixture(path, level, transient=False):
    path.parent.mkdir()
    t = np.arange(5 * rate) / rate
    samples = level * np.sin(t * 2 * np.pi * 440)
    if transient:
        samples[rate] = .95
    with wave.open(str(path), "wb") as dst:
        dst.setparams((2, 2, rate, 0, "NONE", ""))
        dst.writeframes(np.repeat((samples * 32767).astype("<i2"), 2).tobytes())


def export(root, tracks, fmt, match=None, cancel=False, **settings):
    request = root / "test.json"
    payload = dict(root=str(root), destination=str(root), paths=list(map(str, tracks)),
                   format=fmt, preset="none", target=-14)
    if match is not None:
        payload.update(matchSelection=match)
    request.write_text(json.dumps(dict(payload, **settings)))
    with subprocess.Popen([engine, request], stdout=subprocess.PIPE, text=True) as child:
        events = []
        for line in child.stdout:
            event = json.loads(line)
            events.append(event)
            if cancel and event["kind"] == "prepared":
                request.with_suffix(".cancel").touch()
        assert child.wait() == 0
    request.with_suffix(".cancel").unlink(missing_ok=True)
    assert events[-1]["kind"] == ("stopped" if cancel else "done"), events
    progress = [e["progress"] for e in events if "progress" in e]
    assert progress == sorted(progress)
    assert not list(root.rglob(".working-*"))
    return events


def saved(events):
    return sorted([e for e in events if e["kind"] == "saved"], key=lambda e: e["index"])


def check_group(events, count):
    files = saved(events)
    assert len(files) == count, events
    target, = [e["lufs"] for e in events if e["kind"] == "matched"]
    assert all(abs(e["lufs"]-target) <= .101 and e["peak"] <= -1.1 for e in files)
    assert len(set(Path(e["key"]).name for e in files)) == count
    assert all(Path(e["key"]).is_file() and "音量統一" in e["key"] for e in files)
    print("matched", target, [(e["lufs"], e["peak"]) for e in files], flush=True)
    return target


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as d:
        root = Path(d)
        tracks = [root / album / "Track.wav" for album in ("A", "B", "C")]
        for path, level in zip(tracks, [.35, .025, .08]):
            fixture(path, level, path == tracks[1])
        originals = [p.read_bytes() for p in tracks]
        baseline = saved(export(root, tracks, "wav"))
        assert max(e["lufs"] for e in baseline)-min(e["lufs"] for e in baseline) > 2
        single = saved(export(root, tracks[:1], "wav", True))
        assert Path(single[0]["key"]).read_bytes() == Path(baseline[0]["key"]).read_bytes()
        for fmt in ("wav", "flac", "alac", "mp3"):
            assert check_group(export(root, tracks, fmt, True), 3) < -14.25
        partial = export(root, [tracks[0], root/"missing.wav", tracks[2]], "alac",
                         True, target=-10, referenceLUFS=-17.5, preset="natural")
        assert sum(e["kind"]=="failed" for e in partial) == 1
        assert abs(check_group(partial, 2)+17.5) < .11
        assert not saved(export(root, tracks, "wav", True, cancel=True))
        assert originals == [p.read_bytes() for p in tracks]
        print("PASS original, single, selection, duplicate stems, failed input, reference, cancel")
