"""Reproduction checks for the pre-listening corrections.

These checks express the required behaviour *after* fixes 1-3.  Running the
same script against the preserved pre-fix harness must fail; the failure log is
kept with the reproduction evidence.  Raw inputs are 48 kHz stereo float32.
"""
from pathlib import Path
import json
import subprocess
import sys
import tempfile

import numpy as np

RATE = 48_000
HARNESS = Path(sys.argv[1]).resolve()
WORK = Path(tempfile.mkdtemp(prefix="chika-prelisten-repro-"))
RESULTS = []


def run(mode, audio, arguments=()):
    p_in = WORK / f"{mode}.in.f32"
    p_out = WORK / f"{mode}.out.f32"
    p_rep = WORK / f"{mode}.json"
    audio.astype("<f4").tofile(p_in)
    proc = subprocess.run(
        [str(HARNESS), mode, str(p_in), str(p_out), str(p_rep), *arguments],
        capture_output=True, text=True, timeout=180,
    )
    if proc.returncode:
        raise RuntimeError(proc.stderr)
    out = np.fromfile(p_out, dtype="<f4").reshape(-1, 2)
    return out, json.loads(p_rep.read_text())


def run_localized(b, a):
    for name, audio in (("b", b), ("a", a)):
        audio.astype("<f4").tofile(WORK / f"loc-{name}.f32")
    proc = subprocess.run(
        [str(HARNESS), "localized", str(WORK / "loc-b.f32"), str(WORK / "loc-a.f32"),
         str(WORK / "loc-out.f32"), str(WORK / "loc.json")],
        capture_output=True, text=True, timeout=180,
    )
    if proc.returncode:
        raise RuntimeError(proc.stderr)
    return (np.fromfile(WORK / "loc-out.f32", dtype="<f4").reshape(-1, 2),
            json.loads((WORK / "loc.json").read_text()))


def validate(x, v, i):
    for name, audio in (("x", x), ("v", v), ("i", i)):
        audio.astype("<f4").tofile(WORK / f"stem-{name}.f32")
    proc = subprocess.run(
        [str(HARNESS), "stem-validate", str(WORK / "stem-x.f32"),
         str(WORK / "stem-v.f32"), str(WORK / "stem-i.f32"),
         str(WORK / "stem.json")],
        capture_output=True, text=True, timeout=180,
    )
    if proc.returncode:
        raise RuntimeError(proc.stderr)
    return json.loads((WORK / "stem.json").read_text())


def bandlimited_noise(n, lo, hi, seed, rms=1.0):
    freqs = np.fft.rfftfreq(n, 1 / RATE)
    spectrum = np.fft.rfft(np.random.default_rng(seed).normal(0, 1, n))
    spectrum[(freqs < lo) | (freqs >= hi)] = 0
    out = np.fft.irfft(spectrum, n)
    return out * rms / np.std(out)


def band_gain_db(before, after, lo, hi, first_sample=0, last_sample=None):
    if last_sample is None:
        last_sample = len(before)
    before, after = before[first_sample:last_sample], after[first_sample:last_sample]
    n, hop = 2048, 512
    window = 0.5 - 0.5 * np.cos(2 * np.pi * np.arange(n) / n)
    count = max(1, (len(before) - n) // hop + 1)
    freqs = np.fft.rfftfreq(n, 1 / RATE)
    selected = (freqs >= lo) & (freqs < hi)

    def power(x):
        frames = np.lib.stride_tricks.sliding_window_view(x, n)[::hop][:count]
        return np.abs(np.fft.rfft(frames * window, axis=1))[:, selected].sum()

    return 10 * np.log10(power(after) / power(before))


def check(name, condition, detail):
    RESULTS.append({"check": name, "passed": bool(condition), "detail": detail})
    if not condition:
        print("FAIL", name, detail)
    else:
        print("PASS", name)


def localized_fixture(n=12 * RATE):
    low = bandlimited_noise(n, 20, 8000, 20, 0.05)
    lower_high = bandlimited_noise(n, 8000, 12000, 23, 0.01)
    upper_high = bandlimited_noise(n, 12000, 20000, 21, 0.05)
    deficit = ((np.arange(n) >= 3 * RATE) & (np.arange(n) < 6 * RATE)).astype(float)
    # Outside the anomaly the material is full-band.  Inside it, the upper
    # high band is reduced to 0.002 RMS while 8-12 kHz and the mid/high
    # reference remain.  This is the level at which the pre-fix app rejected
    # the same-phase 12 kHz peak but still accepted the anti-phase one.
    scale = 1.0 - deficit + (0.002 / 0.05) * deficit
    b = np.column_stack((low + lower_high + upper_high * scale,
                         low[::-1] + lower_high[::-1] + upper_high[::-1] * scale))
    extra = bandlimited_noise(n, 8000, 20000, 22, 0.02)
    a = b + np.column_stack((extra * deficit, extra[::-1] * deficit))
    return b, a, deficit, low, upper_high, low + lower_high


def main():
    n = 12 * RATE
    b, a, deficit, low, high, varied = localized_fixture()
    out, rep = run_localized(b, a)
    check("localized normal fixture applies", rep["applied"], rep)
    check("localized normal fixture changes PCM", np.abs(out - b).max() > 0, float(np.abs(out - b).max()))

    t = np.arange(n) / RATE
    # Narrow 12 kHz peak, 0.2 amplitude for 3 s, in all three channel modes.
    # A correct peak guard must reject all of them before mixing.
    for label, tone in (
        ("same", np.column_stack((np.ones(n), np.ones(n)))),
        ("anti", np.column_stack((np.ones(n), -np.ones(n)))),
        ("left", np.column_stack((np.ones(n), np.zeros(n)))),
    ):
        peak = 0.2 * np.sin(2 * np.pi * 12000 * t) * deficit
        aa = a + peak[:, None] * tone
        out, rep = run_localized(b, aa)
        check(f"12 kHz {label}: rejected, no mixed seconds", not rep["applied"]
              and rep["mixedSeconds"] == 0,
              {"report": rep, "maxDelta": float(np.abs(out - b).max())})
        check(f"12 kHz {label}: PCM identical to b", np.array_equal(out, b.astype("<f4")),
              float(np.abs(out - b).max()))

    # Apollo-side high-band decrease: since b already has a deficit and a makes
    # it worse, there is nothing to adopt.
    worse = b - np.column_stack((0.01 * high * deficit, 0.01 * high[::-1] * deficit))
    out, rep = run_localized(b, worse)
    check("Apollo high-band decrease is rejected as no improvement",
          not rep["applied"] and np.array_equal(out, b.astype("<f4")), rep)

    # Out-of-band steady signals.  The extractor may only operate inside the
    # requested 8-20 kHz missing bands; 7 kHz and 21 kHz must not move.
    tone7 = 0.03 * np.sin(2 * np.pi * 7000 * t)
    tone21 = 0.03 * np.sin(2 * np.pi * 21000 * t)
    b_oob = b + np.column_stack((tone7 + tone21, tone7 + tone21))
    a_oob = a + np.column_stack((tone7 + tone21, tone7 + tone21))
    out, rep = run_localized(b_oob, a_oob)
    g7 = band_gain_db(b_oob.mean(1), out.mean(1), 6800, 7200, 3 * RATE, 6 * RATE)
    g21 = band_gain_db(b_oob.mean(1), out.mean(1), 20800, 21200, 3 * RATE, 6 * RATE)
    check("localized protects 7 kHz and 21 kHz", abs(g7) <= 0.01 and abs(g21) <= 0.01,
          {"gain7k": g7, "gain21k": g21})
    check("localized outside the influence region is b exactly",
          np.array_equal(out[:2 * RATE], b_oob.astype("<f4")[:2 * RATE])
          and np.array_equal(out[7 * RATE:], b_oob.astype("<f4")[7 * RATE:]),
          "check before 2 s and after 7 s")

    # PreserveAir: report-only decisions must not claim a new cutoff, and
    # silence / anti-phase high content / low-frequency-only gain must not be
    # misread as a dark high band.
    rng = np.random.default_rng(20261228)
    bright = rng.normal(0, 0.1, (n, 2))
    _, rep = run("air", bright, ("1",))
    check("preserveAir no-op reports after == before", not rep["applied"]
          and rep["cutoffAfterHz"] == rep["cutoffBeforeHz"], rep)

    silence = np.zeros((n, 2))
    _, rep = run("air", silence, ("1",))
    check("preserveAir silence is not dark", not rep["applied"] and not rep["dark"], rep)

    low_sig = bandlimited_noise(n, 20, 8000, 30, 0.1)
    high_sig = bandlimited_noise(n, 8000, 20000, 31, 0.1)
    anti = np.column_stack((low_sig + high_sig, low_sig - high_sig))
    _, rep = run("air", anti, ("1",))
    check("preserveAir anti-phase high content is not dark",
          not rep["applied"] and not rep["dark"], rep)

    low_added = rng.normal(0, 0.25, (n, 2))
    low_added = np.column_stack((bandlimited_noise(n, 20, 200, 32, 0.2),
                                 bandlimited_noise(n, 20, 200, 33, 0.2)))
    _, rep_base = run("air", bright, ("1",))
    _, rep_low = run("air", bright + low_added, ("1",))
    check("preserveAir ignores low-frequency-only level changes",
          abs(rep_low["highShareDb"] - rep_base["highShareDb"]) <= 0.05,
          {"base": rep_base["highShareDb"], "lowAdded": rep_low["highShareDb"]})

    # Stem validation: the constructive 80+120 Hz example has correlation
    # 0.999911 with a one-sample delay, so a high-correlation shortcut or an
    # even-step-only search must not accept it as aligned.
    m = 3 * RATE
    tt = np.arange(m) / RATE
    v = np.column_stack((0.2 * np.sin(2 * np.pi * 80 * tt),
                         0.2 * np.sin(2 * np.pi * 80 * tt))).astype("<f4")
    i = np.column_stack((0.15 * np.sin(2 * np.pi * 120 * tt),
                         0.15 * np.sin(2 * np.pi * 120 * tt))).astype("<f4")
    x = (v + i).astype("<f4")
    vs, is_ = np.roll(v, 1, axis=0), np.roll(i, 1, axis=0)
    rep = validate(x, vs, is_)
    check("stem validation detects one-sample delay even at correlation 0.999911",
          rep["reason"] == "delay", rep)

    (WORK / "repro-results.json").write_text(json.dumps(RESULTS, ensure_ascii=False, indent=2))
    failures = [r for r in RESULTS if not r["passed"]]
    print(f"REPRO CHECKS RESULT {WORK / 'repro-results.json'}: {len(failures)} failed / {len(RESULTS)}")
    if failures:
        raise AssertionError(f"{len(failures)} reproduction checks failed as expected before fixes")
    print("REPRO CHECKS COMPLETED")


if __name__ == "__main__":
    try:
        main()
    except AssertionError as exc:
        # Preserve the checks that completed before the first failure, too.
        (WORK / "repro-results.json").write_text(
            json.dumps(RESULTS + [{"aborted": str(exc)}], ensure_ascii=False, indent=2))
        print("REPRO FAILURE:", exc)
        raise
