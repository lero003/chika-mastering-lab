"""Numerical checks for the pure-DSP additional options and stem validation.

Usage:
  .venv/bin/python tests/restore_options_unit.py .build/check-restore-options

The harness reads/writes raw 48 kHz stereo float PCM.  No model is needed.
"""
from pathlib import Path
import json
import subprocess
import sys
import tempfile

import numpy as np

RATE = 48_000
HARNESS = Path(sys.argv[1]).resolve()
WORK = Path(tempfile.mkdtemp(prefix="chika-options-unit-"))


def run(mode, audio, arguments=()):
    input_path = WORK / f"{mode}.in.f32"
    output_path = WORK / f"{mode}.out.f32"
    report_path = WORK / f"{mode}.json"
    audio.astype("<f4").tofile(input_path)
    result = subprocess.run(
        [str(HARNESS), mode, str(input_path), str(output_path), str(report_path), *arguments],
        capture_output=True, text=True, timeout=120,
    )
    if result.returncode:
        raise RuntimeError(f"{mode}: {result.stderr}")
    output = np.fromfile(output_path, dtype="<f4").reshape(-1, 2)
    return output, json.loads(report_path.read_text())


def run_localized(b, a):
    b_path, a_path = WORK / "b.f32", WORK / "a.f32"
    out_path, report_path = WORK / "localized.out.f32", WORK / "localized.json"
    b.astype("<f4").tofile(b_path)
    a.astype("<f4").tofile(a_path)
    result = subprocess.run(
        [str(HARNESS), "localized", str(b_path), str(a_path), str(out_path), str(report_path)],
        capture_output=True, text=True, timeout=120,
    )
    if result.returncode:
        raise RuntimeError(result.stderr)
    return (np.fromfile(out_path, dtype="<f4").reshape(-1, 2),
            json.loads(report_path.read_text()))


def validate_stems(x, v, i):
    for name, audio in (("x", x), ("v", v), ("i", i)):
        audio.astype("<f4").tofile(WORK / f"stem-{name}.f32")
    report_path = WORK / "stem-validation.json"
    result = subprocess.run(
        [str(HARNESS), "stem-validate", str(WORK / "stem-x.f32"),
         str(WORK / "stem-v.f32"), str(WORK / "stem-i.f32"), str(report_path)],
        capture_output=True, text=True, timeout=120,
    )
    if result.returncode:
        raise RuntimeError(result.stderr)
    return json.loads(report_path.read_text())


def bandlimited_noise(n, lo, hi, seed, rms=1.0):
    freqs = np.fft.rfftfreq(n, 1 / RATE)
    spectrum = np.fft.rfft(np.random.default_rng(seed).normal(0, 1, n))
    spectrum[(freqs < lo) | (freqs >= hi)] = 0
    result = np.fft.irfft(spectrum, n)
    return result * rms / np.std(result)


def localized_fixture():
    n = 12 * RATE
    low = bandlimited_noise(n, 20, 8000, 20, 0.05)
    lower_high = bandlimited_noise(n, 8000, 12000, 23, 0.01)
    upper_high = bandlimited_noise(n, 12000, 20000, 21, 0.05)
    deficit = ((np.arange(n) >= 3 * RATE) & (np.arange(n) < 6 * RATE)).astype(float)
    # This is the level where the old peak guard rejected the same-phase peak
    # but accepted the anti-phase (Mid-cancelling) one.
    scale = 1.0 - deficit + (0.002 / 0.05) * deficit
    b = np.column_stack((low + lower_high + upper_high * scale,
                         low[::-1] + lower_high[::-1] + upper_high[::-1] * scale))
    extra = bandlimited_noise(n, 8000, 20000, 22, 0.02)
    a = b + np.column_stack((extra * deficit, extra[::-1] * deficit))
    return b, a, deficit


def stft_power(audio, n=2048, hop=512):
    window = 0.5 - 0.5 * np.cos(2 * np.pi * np.arange(n) / n)
    frames = np.lib.stride_tricks.sliding_window_view(audio, n)[::hop]
    return np.abs(np.fft.rfft(frames * window, axis=1)) ** 2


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


def band_power_gain_db(before, after, lo, hi, first_sample=0, last_sample=None):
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
        return (np.abs(np.fft.rfft(frames * window, axis=1))[:, selected] ** 2).sum()
    return 10 * np.log10(power(after) / power(before))


def side_power_gain_db(before, after, lo, hi):
    def side(x):
        return (x[:, 0].astype(np.float64) - x[:, 1]) / 2
    return band_power_gain_db(side(before), side(after), lo, hi)


def mid_delta(before, after):
    return float(np.abs(((before[:, 0].astype(np.float64) + before[:, 1]) / 2)
                        - ((after[:, 0].astype(np.float64) + after[:, 1]) / 2)).max())


def check(condition, message):
    if not condition:
        raise AssertionError(message)
    print("PASS", message)


def main():
    rng = np.random.default_rng(20261228)
    n = 12 * RATE

    # upperSide
    upper_input = rng.normal(0, 0.1, (n, 2))
    upper, report = run("upper", upper_input)
    check(report["applied"] and report["eligibleBlocks"] == 2,
          "upperSide finds sustained low-correlation flat high-band blocks")
    check(report["maxReductionDb"] <= 1.0000001,
          "upperSide never exceeds its 1 dB ceiling")
    before_side = (upper_input[:, 0] - upper_input[:, 1]) / 2
    after_side = (upper[:, 0] - upper[:, 1]) / 2
    check(abs(band_gain_db(before_side, after_side, 2000, 4000)) < 1e-5,
          "upperSide leaves 2-4 kHz unchanged")
    check(abs(band_gain_db(before_side, after_side, 4000, 8000)) < 1e-5,
          "upperSide leaves 4-8 kHz unchanged")
    check(band_gain_db(before_side, after_side, 12000, 16000, 0, 8 * RATE) < -0.4,
          "upperSide attenuates the 12-16 kHz Side band")
    check(band_gain_db(before_side, after_side, 16000, 20000, 0, 8 * RATE) < -0.4,
          "upperSide attenuates the 16-20 kHz Side band")
    check(mid_delta(upper_input, upper) <= 1e-6,
          "upperSide preserves Mid within 1e-6 full scale")
    check(np.isfinite(upper).all() and len(upper) == len(upper_input),
          "upperSide preserves length and produces finite values")
    zero_side = upper_input.copy()
    zero_side[2 * RATE:6 * RATE, 1] = 0
    protected, protected_report = run("upper", zero_side)
    check(protected_report["reason"] == "applied" and protected_report["protectionIntervals"] == 1,
          "upperSide activates the channel-presence protection")
    check(np.abs(protected[2 * RATE + 1000:6 * RATE - 1000, 1]).max() == 0,
          "upperSide leaves the silent channel exactly zero")
    mono = np.repeat(upper_input[:, :1], 2, axis=1)
    mono_out, mono_report = run("upper", mono)
    check(not mono_report["applied"]
          and np.array_equal(mono_out, mono.astype("<f4")),
          "upperSide is a no-op for mono audio")
    short = upper_input[:2 * RATE]
    short_out, short_report = run("upper", short)
    check(not short_report["applied"]
          and np.array_equal(short_out, short.astype("<f4")),
          "upperSide is a no-op for audio shorter than one block")

    # presence
    side = bandlimited_noise(n, 2000, 4500, 5, 0.08)
    mid = rng.normal(0, 0.02, n)
    presence_input = np.column_stack((mid + side, mid - side))
    presence, report = run("presence", presence_input)
    check(report["applied"] and report["maxReductionDb"] <= 1.0000001,
          "presence applies within its 1 dB ceiling")
    before_side = (presence_input[:, 0] - presence_input[:, 1]) / 2
    after_side = (presence[:, 0] - presence[:, 1]) / 2
    check(band_gain_db(before_side, after_side, 2000, 4000) < -0.2,
          "presence attenuates its 2-4.5 kHz Side band")
    check(abs(band_gain_db(before_side, after_side, 4500, 8000)) < 0.01,
          "presence leaves Side above 4.5 kHz unchanged")
    check(mid_delta(presence_input, presence) <= 1e-6,
          "presence preserves Mid within 1e-6 full scale")
    combined, combined_report = run("side-presence", presence_input)
    combined_presence = (combined[:, 0] - combined[:, 1]) / 2
    check(combined_report["side"]["eligibleBlocks"] == 0
          and not combined_report["side"]["applied"]
          and combined_report["presence"]["applied"],
          "combined mode still applies presence when sideClarity has no eligible block")
    high_gain = band_power_gain_db(before_side, combined_presence, 4000, 4500)
    check(high_gain < -0.2,
          "combined mode keeps presence through 4-4.5 kHz when sideClarity did not fire")
    check(np.array_equal(combined, presence),
          "combined mode equals standalone presence when only presence qualifies")
    check(combined_report["presence"]["maxMidDelta"] <= 1e-6
          and combined_report["side"]["maxMidDelta"] <= 1e-6,
          "combined side/presence keeps Mid within 1e-6")

    # Both detectors qualify and overlap around 4-4.5 kHz.  Outside the
    # overlap the combined output must match the standalone option, and in
    # the overlap it must use the stronger reduction once, never both.
    overlap_side = (bandlimited_noise(n, 2000, 4500, 7, 0.2)
                    + bandlimited_noise(n, 4500, 8000, 8, 0.1))
    mid2 = rng.normal(0, 0.02, n)
    overlap_input = np.column_stack((mid2 + overlap_side, mid2 - overlap_side))
    both, both_report = run("side-presence", overlap_input)
    side_only, side_report = run("side", overlap_input)
    pres_only, pres_report = run("presence", overlap_input)
    check(side_report["applied"] and pres_report["applied"]
          and both_report["side"]["applied"] and both_report["presence"]["applied"],
          "both sideClarity and presence report actual contributions in combined mode")
    for lo, hi in ((2000, 3000), (3000, 3500), (3500, 4000)):
        c = side_power_gain_db(overlap_input, both, lo, hi)
        p = side_power_gain_db(overlap_input, pres_only, lo, hi)
        check(abs(c - p) < 0.02, f"combined matches standalone presence at {lo}-{hi} Hz")
    for lo, hi in ((4500, 6000), (6000, 8000)):
        c = side_power_gain_db(overlap_input, both, lo, hi)
        s = side_power_gain_db(overlap_input, side_only, lo, hi)
        check(abs(c - s) < 0.02, f"combined matches standalone sideClarity at {lo}-{hi} Hz")
    for lo, hi in ((4000, 4250), (4250, 4500)):
        c = side_power_gain_db(overlap_input, both, lo, hi)
        s = side_power_gain_db(overlap_input, side_only, lo, hi)
        p = side_power_gain_db(overlap_input, pres_only, lo, hi)
        stronger = min(s, p)
        check(c <= stronger + 0.02 and c > s + p + 0.02,
              f"overlap {lo}-{hi} Hz uses the stronger reduction once, not the sum")
    zero_side = presence_input.copy()
    zero_side[6 * RATE:, 0] = 0
    zeroed, zero_report = run("side-presence", zero_side)
    check(zero_report["presence"]["applied"]
          and np.abs(zeroed[6 * RATE + 1000:, 0]).max() == 0,
          "combined mode shares the silent-channel protection and preserves Mid")
    zero_side = presence_input.copy()
    zero_side[6 * RATE:, 0] = 0
    zeroed, zero_report = run("presence", zero_side)
    check(zero_report["protectionIntervals"] > 0
          and np.abs(zeroed[6 * RATE + 1000:, 0]).max() == 0,
          "presence shares the silent-channel protection")

    # body
    body_input = rng.normal(0, 0.1, (n, 2))
    body, report = run("body", body_input)
    check(report["applied"] and report["gainDb"] == 0.5,
          "body applies the 0.5 dB low shelf to a thin full-band track")
    check(0.1 < band_gain_db(body_input.mean(1), body.mean(1), 150, 350) < 0.55,
          "body raises 150-350 Hz without exceeding its ceiling")
    check(abs(band_gain_db(body_input.mean(1), body.mean(1), 1000, 8000)) < 0.01,
          "body leaves the midrange essentially unchanged")
    check(report["peakAfter"] >= report["peakBefore"]
          and np.isfinite(body).all() and len(body) == len(body_input),
          "body reports peak before/after and keeps finite data")
    low_rich = bandlimited_noise(n, 20, 500, 6, 0.1)
    low_rich_input = np.column_stack((low_rich, low_rich))
    low_out, low_report = run("body", low_rich_input)
    check(not low_report["applied"] and low_report["reason"] == "not-thin"
          and np.array_equal(low_out, low_rich_input.astype("<f4")),
          "body skips a low-rich track without touching PCM")
    silent = np.zeros((n, 2))
    silent_out, silent_report = run("body", silent)
    check(not silent_report["applied"] and np.array_equal(silent_out, silent.astype("<f4")),
          "body ignores silence")

    # preserveAir
    bright = rng.normal(0, 0.1, (n, 2))
    air_out, report = run("air", bright, ("1",))
    check(not report["applied"] and report["reason"] == "high-band-not-deficient"
          and np.array_equal(air_out, bright.astype("<f4")),
          "preserveAir does not relax a healthy bright track")
    check(report["cutoffAfterHz"] == report["cutoffBeforeHz"]
          and report["cutoffCandidateHz"] == 18500 and report["highBandMeasured"],
          "preserveAir reports no applied cutoff change on a no-op")
    dark = np.column_stack([bandlimited_noise(n, 20, 6000, 8, 0.1) for _ in range(2)])
    dark_out, report = run("air", dark, ("1",))
    check(report["applied"] and report["dark"] and report["reason"] == "applied-dark-high-band",
          "preserveAir detects a dark track")
    check(report["cutoffBeforeHz"] == 16000 and report["cutoffAfterHz"] == 18500,
          "preserveAir relaxes rather than removing the 16 kHz fixed low-pass")
    check(not np.array_equal(dark_out, dark.astype("<f4"))
          and band_gain_db(dark.mean(1), dark_out.mean(1), 8000, 16000) < 0,
          "preserveAir changes the fixed low-pass while retaining filtering")
    apollo_out, report = run("air", bright, ("1", "apollo", "have", "-30", "-20"))
    check(report["applied"] and report["apolloRestored"]
          and report["reason"] == "applied-apollo-restored-high-band"
          and abs(report["apolloHighGainDb"] - 10.0) < 0.05,
          "preserveAir uses the measured immediate Apollo output, not final audio")
    no_apollo_out, report = run("air", bright, ("1", "noapollo", "have", "-30", "-20"))
    check(not report["applied"] and np.array_equal(no_apollo_out, bright.astype("<f4")),
          "preserveAir uses the Apollo flag rather than a stale high-share measurement")
    stale_out, report = run("air", bright, ("1", "apollo", "have", "-30"))
    check(not report["applied"] and np.array_equal(stale_out, bright.astype("<f4")),
          "missing post-Apollo measurement is not treated as restored high band")
    silent_out, report = run("air", np.zeros((n, 2)), ("1",))
    check(not report["applied"] and not report["dark"] and not report["highBandMeasured"]
          and report["reason"] == "not-measurable",
          "preserveAir silence is unmeasurable, not dark")
    low = bandlimited_noise(n, 20, 6000, 38, 0.1)
    anti = np.column_stack((low + bandlimited_noise(n, 8000, 20000, 39, 0.1),
                            low - bandlimited_noise(n, 8000, 20000, 39, 0.1)))
    _, report = run("air", anti, ("1",))
    check(not report["applied"] and not report["dark"],
          "preserveAir measures anti-phase high content from L/R power, not Mid")
    for preset, before, after in ((2, 15000, 17500), (3, 14500, 17000), (4, 13500, 16000)):
        _, report = run("air", dark, (str(preset),))
        check(report["applied"] and report["cutoffBeforeHz"] == before
              and report["cutoffAfterHz"] == after,
              f"preserveAir relaxes the {preset} preset cutoff from {before} to {after} Hz")

    # localized Apollo
    b, a, deficit = localized_fixture()
    localized, report = run_localized(b, a)
    check(report["applied"] and report["selectedRangeCount"] == 1
          and report["ranges"][0][0] < 3.2 and report["ranges"][0][1] > 5.3,
          "localizedApollo selects only the sustained band-limited interval")
    check(report["candidateRangeCount"] == 1 and report["rejectedRangeCount"] == 0
          and report["mixedSeconds"] > 0 and report["changedSeconds"] > 0,
          "localizedApollo separates candidate, adopted interval and real PCM change")
    check(np.isfinite(localized).all() and localized.shape == b.shape,
          "localizedApollo preserves length and finite values")
    check(np.array_equal(localized[:2 * RATE], b.astype("<f4")[:2 * RATE])
          and np.array_equal(localized[int(7 * RATE):], b.astype("<f4")[int(7 * RATE):]),
          "localizedApollo returns b exactly outside the influence region")
    check(abs(band_gain_db(b.mean(1), localized.mean(1), 500, 7500)) < 1e-5,
          "localizedApollo leaves the band below 8 kHz unchanged")
    check(np.abs(localized[int(3.2 * RATE):int(5.4 * RATE)]
                  - b[int(3.2 * RATE):int(5.4 * RATE)]).max() > 0,
          "localizedApollo adds high-band content only where requested")
    check(report["activityFloorDb"] == -50 and report["transitionHz"] == 500,
          "localizedApollo records its activity floor and band-edge transition")
    no_change, report = run_localized(b, b)
    check(not report["applied"] and np.array_equal(no_change, b.astype("<f4"))
          and report["mixedSeconds"] == 0 and report["changedSeconds"] == 0
          and report["ranges"] == [],
          "localizedApollo returns b and reports no mix when Apollo adds nothing")
    flat_low, flat_high = (bandlimited_noise(n, 20, 8000, 30, 0.05),
                           bandlimited_noise(n, 8000, 20000, 31, 0.05))
    flat_b = np.column_stack((flat_low + flat_high, flat_low[::-1] + flat_high[::-1]))
    uniform_a = flat_b + np.column_stack((bandlimited_noise(n, 8000, 20000, 32, 0.02),
                                           bandlimited_noise(n, 8000, 20000, 33, 0.02)[::-1]))
    no_drop, report = run_localized(flat_b, uniform_a)
    check(not report["applied"] and report["reason"] == "no-sustained-high-band-drop"
          and np.array_equal(no_drop, flat_b.astype("<f4")),
          "localizedApollo does not apply without a sustained spectral deficit")
    t = np.arange(n) / RATE
    moderate_peak = 0.04 * np.sin(2 * np.pi * 12000 * t) * deficit
    reduced, report = run_localized(b, a + np.column_stack((moderate_peak, moderate_peak)))
    check(report["applied"] and report["peakControl"] and report["mixWeight"] == 0.5
          and report["reason"] == "applied-reduced-mix",
          "localizedApollo lowers the mix and rechecks a moderate sustained peak")
    huge_peak = 0.2 * np.sin(2 * np.pi * 12000 * t) * deficit
    rejected, report = run_localized(b, a + np.column_stack((huge_peak, huge_peak)))
    check(not report["applied"] and report["peakControl"]
          and report["reason"] == "narrowband-peak"
          and report["candidateSeconds"] > 0 and report["mixedSeconds"] == 0
          and report["changedSeconds"] == 0 and report["ranges"] == []
          and np.array_equal(rejected, b.astype("<f4")),
          "localizedApollo rejects a remaining peak and keeps candidates separate from mixing")
    anti_peak = 0.2 * np.sin(2 * np.pi * 12000 * t) * deficit
    rejected, report = run_localized(b, a + np.column_stack((anti_peak, -anti_peak)))
    check(not report["applied"] and report["peakControl"]
          and report["reason"] == "narrowband-peak"
          and np.array_equal(rejected, b.astype("<f4")),
          "localizedApollo checks Side-shaped anti-phase peaks too")
    worse = b - np.column_stack((
        0.01 * bandlimited_noise(n, 12000, 20000, 40, 0.05) * deficit,
        0.01 * bandlimited_noise(n, 12000, 20000, 41, 0.05) * deficit))
    worse_out, report = run_localized(b, worse)
    check(not report["applied"] and report["reason"] == "no-deficit-improvement"
          and np.array_equal(worse_out, b.astype("<f4")),
          "localizedApollo rejects an Apollo-side high-band decrease")

    # stem validation
    m = 3 * RATE
    x = rng.normal(0, 0.1, (m, 2)).astype("<f4")
    v = rng.normal(0, 0.04, (m, 2)).astype("<f4")
    i = (x - v).astype("<f4")
    report = validate_stems(x, v, i)
    check(report["reason"] == "valid" and report["residualRmsDb"] <= -35
          and report["delayMeasured"] and report["bestLagSamples"] == 0,
          "stem validation accepts an aligned, low-residual, non-leaking pair")
    check(validate_stems(x, v, (i + 0.1 * x).astype("<f4"))["reason"] == "resynthesis-residual",
          "stem validation rejects an excessive resynthesis residual")
    check(validate_stems(x, (-v).astype("<f4"), (-i).astype("<f4"))["reason"] == "polarity",
          "stem validation detects polarity reversal")
    check(validate_stems(x, v[:, ::-1].copy(), i[:, ::-1].copy())["reason"] == "channel-swap",
          "stem validation detects a left/right swap")
    delayed_v, delayed_i = np.roll(v, 100, axis=0), np.roll(i, 100, axis=0)
    delayed = validate_stems(x, delayed_v, delayed_i)
    check(delayed["reason"] == "delay" and delayed["delayMeasured"]
          and delayed["bestLagSamples"] != 0,
          "stem validation detects a shared 100-sample delay")
    tm = 3 * RATE
    tt = np.arange(tm) / RATE
    lv = np.column_stack((0.2 * np.sin(2 * np.pi * 80 * tt),
                          0.2 * np.sin(2 * np.pi * 80 * tt))).astype("<f4")
    li = np.column_stack((0.15 * np.sin(2 * np.pi * 120 * tt),
                          0.15 * np.sin(2 * np.pi * 120 * tt))).astype("<f4")
    lx = (lv + li).astype("<f4")
    odd = validate_stems(lx, np.roll(lv, 1, axis=0), np.roll(li, 1, axis=0))
    check(odd["reason"] == "delay" and odd["delayMeasured"]
          and odd["bestLagSamples"] != 0,
          "stem validation searches odd lags even when correlation is 0.999911")
    silent = np.zeros((m, 2), dtype="<f4")
    unmeasured = validate_stems(silent, silent, silent)
    check(unmeasured["reason"] == "delay-unmeasurable"
          and unmeasured["delayMeasured"] is False
          and unmeasured["bestLagSamples"] is None,
          "unmeasurable stem delay is not reported as lag 0")
    z = rng.normal(0, 0.05, (m, 2))
    leak_i, leak_v = z.astype("<f4"), (0.5 * z).astype("<f4")
    leak_x = (leak_v + leak_i).astype("<f4")
    check(validate_stems(leak_x, leak_v, leak_i)["reason"] == "separation-leak",
          "stem validation detects excessive vocal/instrumental correlation")
    peak_i = rng.normal(0, 0.01, (m, 2)).astype("<f4")
    peak_v = (x - peak_i).astype("<f4")
    peak_v[100, 0] = 5.0
    check(validate_stems(x, peak_v, (x - peak_v).astype("<f4"))["reason"] == "abnormal-peak",
          "stem validation rejects abnormal stem peaks")
    small_i = rng.normal(0, 0.01, (m, 2)).astype("<f4")
    small_v = (x - small_i).astype("<f4")
    check(validate_stems(x, small_v, small_i)["reason"] == "level-balance",
          "stem validation rejects an unbalanced instrumental level")

    print("PASS pure DSP and stem validation numerical suite")


if __name__ == "__main__":
    main()
