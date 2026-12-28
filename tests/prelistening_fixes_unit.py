"""Targeted checks added for the pre-listening fixes.

The pre-fix failure capture lives in the run's repro directory.  This suite
covers the paired natural-material controls, the -55/-50 activity comparison,
side-only 8-12 kHz overlap behaviour, per-section stem delay measurement and
the detection-only presence path.
"""
from pathlib import Path
import json
import subprocess
import sys
import tempfile

import numpy as np

RATE = 48_000
HARNESS = Path(sys.argv[1]).resolve()
WORK = Path(tempfile.mkdtemp(prefix="chika-prelisten-fixes-"))
PASS = 0
FAILED = []


def run(mode, audio, arguments=()):
    p_in = WORK / f"{mode}.in.f32"
    p_out = WORK / f"{mode}.out.f32"
    p_report = WORK / f"{mode}.json"
    audio.astype("<f4").tofile(p_in)
    proc = subprocess.run(
        [str(HARNESS), mode, str(p_in), str(p_out), str(p_report), *arguments],
        capture_output=True, text=True, timeout=300,
    )
    if proc.returncode:
        raise RuntimeError(proc.stderr)
    return np.fromfile(p_out, dtype="<f4").reshape(-1, 2), json.loads(p_report.read_text())


def run_localized(b, a, floor=None):
    for name, audio in (("b", b), ("a", a)):
        audio.astype("<f4").tofile(WORK / f"loc-{name}.f32")
    args = [str(HARNESS), "localized", str(WORK / "loc-b.f32"), str(WORK / "loc-a.f32"),
            str(WORK / "loc-out.f32"), str(WORK / "loc.json")]
    if floor is not None:
        args.append(str(floor))
    proc = subprocess.run(args, capture_output=True, text=True, timeout=300)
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
        capture_output=True, text=True, timeout=300,
    )
    if proc.returncode:
        raise RuntimeError(proc.stderr)
    return json.loads((WORK / "stem.json").read_text())


def run_blend(base, mixture, processed, original):
    paths = {}
    for name, audio in (("base", base), ("input", mixture), ("processed", processed),
                        ("original", original)):
        path = WORK / f"blend-{name}.f32"
        audio.astype("<f4").tofile(path)
        paths[name] = path
    out_path, report_path = WORK / "blend.out.f32", WORK / "blend.json"
    proc = subprocess.run(
        [str(HARNESS), "stem-blend", str(paths["base"]), str(paths["input"]),
         str(paths["processed"]), str(paths["original"]), str(out_path), str(report_path)],
        capture_output=True, text=True, timeout=300)
    if proc.returncode:
        raise RuntimeError(proc.stderr)
    return (np.fromfile(out_path, dtype="<f4").reshape(-1, 2),
            json.loads(report_path.read_text()))


def bandlimited_noise(n, lo, hi, seed, rms=1.0):
    freqs = np.fft.rfftfreq(n, 1 / RATE)
    spectrum = np.fft.rfft(np.random.default_rng(seed).normal(0, 1, n))
    spectrum[(freqs < lo) | (freqs >= hi)] = 0
    out = np.fft.irfft(spectrum, n)
    return out * rms / np.std(out)


def side_power_gain_db(before, after, lo, hi, first=0, last=None):
    if last is None:
        last = len(before)
    def side(x):
        return (x[first:last, 0].astype(np.float64) - x[first:last, 1]) / 2
    n, hop = 2048, 512
    window = 0.5 - 0.5 * np.cos(2 * np.pi * np.arange(n) / n)
    freqs = np.fft.rfftfreq(n, 1 / RATE)
    selected = (freqs >= lo) & (freqs < hi)
    def power(x):
        frames = np.lib.stride_tricks.sliding_window_view(x, n)[::hop]
        return (np.abs(np.fft.rfft(frames * window, axis=1))[:, selected] ** 2).sum()
    return 10 * np.log10(power(side(after)) / power(side(before)))


def check(name, condition, detail=""):
    global PASS
    if condition:
        PASS += 1
        print("PASS", name)
    else:
        FAILED.append((name, detail))
        print("FAIL", name, detail)


def main():
    rng = np.random.default_rng(20261228)
    n = 12 * RATE
    low = bandlimited_noise(n, 20, 8000, 20, 0.05)
    lower_high = bandlimited_noise(n, 8000, 12000, 23, 0.01)
    upper_high = bandlimited_noise(n, 12000, 20000, 21, 0.05)
    extra = bandlimited_noise(n, 8000, 20000, 22, 0.02)
    stereo = lambda mono: np.column_stack((mono, mono[::-1]))

    # Natural slow high-band fade-out.  It crosses the global-ratio threshold
    # but has no abrupt local edge, so no correction may be adopted.
    fade = np.ones(n)
    fade[8 * RATE:] = 0
    fade[4 * RATE:8 * RATE] = 0.5 + 0.5 * np.cos(np.pi * np.linspace(0, 1, 4 * RATE))
    b_fade = stereo(low + lower_high + upper_high * fade)
    a_fade = b_fade + stereo(extra * fade)
    out, report = run_localized(b_fade, a_fade)
    check("natural slow high-band fade is not adopted",
          not report["applied"] and report["mixedSeconds"] == 0
          and report["changedSeconds"] == 0 and np.array_equal(out, b_fade.astype("<f4")),
          report)
    check("fade candidates are kept as inspected-only",
          all(not c["accepted"] for c in report["candidates"])
          and (not report["candidates"]
               or all(c["reason"] == "no-active-context" for c in report["candidates"])),
          report.get("candidates"))

    # A one-second percussion break is too short to qualify as sustained.
    break_mask = np.ones(n)
    break_mask[5 * RATE:6 * RATE] = 0
    b_break = stereo(low + (lower_high + upper_high) * break_mask)
    a_break = b_break + stereo(extra * (1 - break_mask))
    out, report = run_localized(b_break, a_break)
    check("one-second percussion break is not adopted",
          not report["applied"] and report["candidateRangeCount"] == 0
          and report["mixedSeconds"] == 0 and np.array_equal(out, b_break.astype("<f4")),
          report)

    # Quiet introduction (far below -50 dBFS) with a high-band deficit is not
    # used as evidence, even if the corresponding later material is active.
    intro = np.zeros(n)
    intro[:3 * RATE] = 1
    quiet_scale = np.ones(n)
    quiet_scale[:3 * RATE] = 10 ** (-30 / 20)
    b_quiet = np.column_stack((
        quiet_scale * (low + lower_high + upper_high * (1 - intro)),
        quiet_scale * (low[::-1] + lower_high[::-1] + upper_high[::-1] * (1 - intro))))
    a_quiet = b_quiet + stereo(extra * intro)
    out, report = run_localized(b_quiet, a_quiet)
    check("quiet introduction is not a candidate",
          not report["applied"] and report["candidateRangeCount"] == 0
          and report["mixedSeconds"] == 0 and np.array_equal(out, b_quiet.astype("<f4")),
          report)

    # Windowed activity level, compared at the two candidate floors.
    level = 10 ** (-52 / 20)
    constant = np.column_stack((rng.normal(0, level, n), rng.normal(0, level, n)))
    _, at50 = run_localized(constant, constant, -50)
    _, at55 = run_localized(constant, constant, -55)
    check("known -52 dBFS noise is excluded at -50 and active at -55",
          at50["windowCount"] == 0 and at55["windowCount"] > 0
          and at50["activityFloorDb"] == -50 and at55["activityFloorDb"] == -55,
          {"at50": at50, "at55": at55})

    # SideClarity alone at 8-12 kHz, with a presence-ineligible profile.
    mid = rng.normal(0, 0.02, n)
    side_812 = (bandlimited_noise(n, 2000, 4000, 70, 0.1)
                + bandlimited_noise(n, 8000, 12000, 71, 0.05))
    x_812 = np.column_stack((mid + side_812, mid - side_812))
    combined, combined_report = run("side-presence", x_812)
    side_alone, side_report = run("side", x_812)
    presence_alone, presence_report = run("presence", x_812)
    check("8-12 kHz only: sideClarity fires and presence does not",
          side_report["applied"] and not presence_report["applied"]
          and combined_report["side"]["applied"] and not combined_report["presence"]["applied"],
          combined_report)
    check("8-12 kHz only: combined equals standalone side PCM",
          np.array_equal(combined, side_alone),
          float(np.abs(combined - side_alone).max()))
    check("8-12 kHz only: only the 8-12 kHz Side band is reduced",
          side_power_gain_db(x_812, combined, 8000, 12000) < -0.2
          and abs(side_power_gain_db(x_812, combined, 4000, 8000)) < 0.01
          and abs(side_power_gain_db(x_812, combined, 2000, 4000)) < 0.01,
          "gain check")

    # Different four-second blocks choose different corrections in one run.
    # A silent four-second block between them prevents 4 s detection frames
    # from seeing the other correction's band content.
    sep_n = 16 * RATE
    sep_mid = np.random.default_rng(20261228).normal(0, 0.02, sep_n)
    separate_side = np.zeros(sep_n)
    separate_side[:4 * RATE] = bandlimited_noise(sep_n, 2000, 4500, 72, 0.2)[:4 * RATE]
    separate_side[8 * RATE:12 * RATE] = (
        bandlimited_noise(sep_n, 2000, 4000, 73, 0.1)[8 * RATE:12 * RATE]
        + bandlimited_noise(sep_n, 8000, 12000, 74, 0.05)[8 * RATE:12 * RATE])
    x_sep = np.column_stack((sep_mid + separate_side, sep_mid - separate_side))
    out_sep, sep_report = run("side-presence", x_sep)
    side_sep, _ = run("side", x_sep)
    presence_sep, _ = run("presence", x_sep)
    check("separate blocks select presence first and sideClarity second",
          sep_report["presence"]["applied"] and sep_report["side"]["applied"]
          and sep_report["presence"]["appliedBlocks"] == 1
          and sep_report["side"]["appliedBlocks"] == 1
          and sep_report["presence"]["ranges"] == 1 and sep_report["side"]["ranges"] == 1,
          sep_report)
    # Measure interiors so the 250 ms support margins at block edges do not
    # count as a correction in the neighbouring block.
    check("separate blocks apply only the selected correction in each interior",
          np.array_equal(out_sep[:int(3.5 * RATE)], presence_sep[:int(3.5 * RATE)])
          and np.array_equal(out_sep[int(8.5 * RATE):int(11.5 * RATE)],
                             side_sep[int(8.5 * RATE):int(11.5 * RATE)])
          and side_power_gain_db(x_sep, out_sep, 4000, 4500, 0, int(3.5 * RATE)) < -0.2
          and side_power_gain_db(x_sep, out_sep, 8000, 12000,
                                  int(8.5 * RATE), int(11.5 * RATE)) < -0.2,
          "interval equality and intended-band gains")

    # Detection-only presence path: same answer as the processing detector,
    # and cancellation is honoured without rendering/staging the track.
    presence_side = bandlimited_noise(n, 2000, 4500, 5, 0.08)
    presence_input = np.column_stack((mid + presence_side, mid - presence_side))
    for name, audio, expected in (("presence", presence_input, True),
                                  ("white", np.column_stack((rng.normal(0, .1, n),
                                                              rng.normal(0, .1, n))), False)):
        _, processed = run("presence", audio)
        detected, detect_report = run("presence-detect", audio)
        check(f"detection-only presence matches processing for {name}",
              detect_report["eligible"] == expected
              and detect_report["eligible"] == (processed["eligibleBlocks"] > 0)
              and np.array_equal(detected, audio.astype("<f4")),
              {"processed": processed, "detected": detect_report})
    try:
        run("presence-detect", presence_input, ("1",))
    except RuntimeError as exc:
        check("detection-only presence honours mid-scan cancellation",
              "test-cancel" in str(exc), str(exc))
    else:
        check("detection-only presence honours mid-scan cancellation", False,
              "no error")

    # Delay is measured per active section, including odd ±1/±2 samples.
    nine = 9 * RATE
    tt = np.arange(nine) / RATE
    base_v = np.column_stack((0.2 * np.sin(2 * np.pi * 80 * tt),
                              0.2 * np.sin(2 * np.pi * 80 * tt))).astype("<f4")
    base_i = np.column_stack((0.15 * np.sin(2 * np.pi * 120 * tt),
                              0.15 * np.sin(2 * np.pi * 120 * tt))).astype("<f4")

    def shifted(value, lag):
        if lag == 0:
            return value.copy()
        result = np.zeros_like(value)
        if lag > 0:
            result[lag:] = value[:-lag]
        else:
            result[:lag] = value[-lag:]
        return result

    for part, label in ((0, "beginning"), (1, "middle"), (2, "end")):
        active = np.zeros(nine, dtype=bool)
        active[part * 3 * RATE:(part + 1) * 3 * RATE] = True
        v = np.where(active[:, None], base_v, 0).astype("<f4")
        i = np.where(active[:, None], base_i, 0).astype("<f4")
        x = (v + i).astype("<f4")
        for lag in (-2, -1, 0, 1, 2):
            report = validate(x, shifted(v, lag), shifted(i, lag))
            expected_reason = "valid" if lag == 0 else "delay"
            check(f"{label} active section lag {lag:+d} is measured as {expected_reason}",
                  report["delayMeasured"] and report["bestLagSamples"] == lag
                  and report["reason"] == expected_reason,
                  report)

    # Stem adoption is tested on synthetic arrays before the real-model run.
    # The 2mix base applies a correction for 8 s; the accompaniment path has
    # no change at all.  Nothing may be adopted and base must remain exact.
    blend_n = 12 * RATE
    t = np.arange(blend_n) / RATE
    input_signal = np.column_stack((
        0.03 * np.sin(2 * np.pi * 440 * t) + 0.02 * np.cos(2 * np.pi * 1700 * t),
        0.03 * np.sin(2 * np.pi * 660 * t) + 0.02 * np.cos(2 * np.pi * 2300 * t))).astype("<f4")
    base = input_signal.astype(np.float64).copy()
    eight = np.zeros(blend_n, dtype=bool)
    eight[:8 * RATE] = True
    base[eight, 0] += 0.004 * (1.0 + 0.2 * np.sin(2 * np.pi * 500 * t[eight]))
    base[eight, 1] -= 0.004 * (1.0 + 0.2 * np.sin(2 * np.pi * 500 * t[eight]))
    base = base.astype("<f4")
    original = np.column_stack((
        0.02 * np.sin(2 * np.pi * 110 * t), 0.02 * np.cos(2 * np.pi * 220 * t))).astype("<f4")
    out, report = run_blend(base, input_signal, original, original)
    check("2mix 8 s applied / accompaniment 0 s keeps the base exactly",
          report["ok"] and not report["applied"] and report["adoptionRangeCount"] == 0
          and report["changedFromBaseSeconds"] == 0 and np.array_equal(out, base)
          and abs(report["changedFromInputSeconds"] - 8.0) < 0.01,
          report)

    processed = original.astype(np.float64).copy()
    stem_delta = np.zeros((blend_n, 2))
    for start, end in ((4.0, 6.0), (9.0, 10.5)):
        region = (t >= start) & (t < end)
        stem_delta[region, 0] = 0.003 * np.sin(2 * np.pi * 250 * t[region])
        stem_delta[region, 1] = -0.003 * np.sin(2 * np.pi * 250 * t[region])
    processed = (processed + stem_delta).astype("<f4")
    out, report = run_blend(base, input_signal, processed, original)
    check("partial stem adoption reports two ranges and stem-only seconds",
          report["ok"] and report["applied"] and report["adoptionRangeCount"] == 2
          and len(report["ranges"]) == 2
          and abs(report["adoptionSeconds"] - 3.5) < 0.01
          and abs(report["stemDeltaSeconds"] - 3.5) < 0.01
          and 3.3 < report["changedFromBaseSeconds"] < report["adoptionSeconds"],
          report)
    check("outside adoption and fade the base PCM is unchanged",
          np.array_equal(out[:int(3.9 * RATE)], base[:int(3.9 * RATE)])
          and np.array_equal(out[int(6.1 * RATE):int(8.9 * RATE)],
                             base[int(6.1 * RATE):int(8.9 * RATE)])
          and np.array_equal(out[int(10.6 * RATE):], base[int(10.6 * RATE):]),
          "outside exact")
    candidate = (input_signal.astype(np.float64) + processed.astype(np.float64)
                          - original.astype(np.float64)).astype(np.float32)
    check("inside adoption the result is candidate once, never base plus stem",
          np.array_equal(out[int(4.2 * RATE):int(5.8 * RATE)],
                         candidate[int(4.2 * RATE):int(5.8 * RATE)])
          and np.array_equal(out[int(9.2 * RATE):int(10.3 * RATE)],
                             candidate[int(9.2 * RATE):int(10.3 * RATE)]),
          "candidate exact")
    start = 4 * RATE
    fade_samples = int(0.05 * RATE)
    # At the first changed sample the gate is effectively zero, so the
    # output is base; a hard switch would jump by the full base/candidate
    # difference.  At the end of the fade it is the candidate exactly.
    check("adoption boundary uses a smooth crossfade",
          abs(float(out[start, 0]) - float(base[start, 0])) < 1e-5
          and abs(float(candidate[start, 0]) - float(base[start, 0])) > 0.002
          and abs(float(out[start + fade_samples, 0])
                  - float(candidate[start + fade_samples, 0])) < 1e-6
          and abs(float(out[start - 1, 0]) - float(base[start - 1, 0])) == 0,
          "fade-in endpoints")

    single_base = input_signal.copy()
    single_mixture = input_signal.copy()
    single_processed = original.astype(np.float64).copy()
    single_mask = (t >= 3.0) & (t < 5.0)
    single_processed[single_mask, 0] += 0.003 * np.sin(2 * np.pi * 250 * t[single_mask])
    single_processed[single_mask, 1] -= 0.003 * np.sin(2 * np.pi * 250 * t[single_mask])
    single_processed = single_processed.astype("<f4")
    single_candidate = (single_mixture.astype(np.float64)
                        + single_processed.astype(np.float64)
                        - original.astype(np.float64)).astype(np.float32)
    out, report = run_blend(single_base, single_mixture,
                            single_processed, original)
    check("standalone stem use adopts only its own range",
          report["applied"] and report["adoptionRangeCount"] == 1
          and np.array_equal(out[:int(2.9 * RATE)], single_base[:int(2.9 * RATE)])
          and np.array_equal(out[int(5.1 * RATE):], single_base[int(5.1 * RATE):])
          and np.array_equal(out[int(3.2 * RATE):int(4.8 * RATE)],
                             single_candidate[int(3.2 * RATE):int(4.8 * RATE)]),
          report)

    out, report = run_blend(base, input_signal, processed[:-1], original)
    check("invalid stem length leaves base untouched",
          not report["ok"] and report["reason"] == "invalid-audio"
          and report["adoptionRangeCount"] == 0 and np.array_equal(out, base),
          report)

    print(f"PRE-LISTENING FIX CHECKS: {PASS} passed, {len(FAILED)} failed")
    if FAILED:
        for name, detail in FAILED:
            print("FAILED:", name, detail)
        raise SystemExit(1)


if __name__ == "__main__":
    main()
