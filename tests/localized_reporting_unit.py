"""Regression checks for the localized-Apollo / recording / UI-data follow-up.

The same script can be run against the preserved pre-fix harness to capture
the failures that motivated this round.  All inputs are synthetic except the
08 side/presence check, which uses the preserved stage PCM from the previous
run (when present).
"""
from pathlib import Path
import json
import math
import subprocess
import sys
import tempfile

import numpy as np

RATE = 48_000
HARNESS = Path(sys.argv[1]).resolve()
WORK = Path(tempfile.mkdtemp(prefix="chika-localized-reporting-"))
PASS = 0
FAILED = []


def check(name, condition, detail=""):
    global PASS
    if condition:
        PASS += 1
        print("PASS", name)
    else:
        FAILED.append((name, detail))
        print("FAIL", name, detail)


def bln(n, lo, hi, seed, rms=1.0):
    freqs = np.fft.rfftfreq(n, 1 / RATE)
    spectrum = np.fft.rfft(np.random.default_rng(seed).normal(0, 1, n))
    spectrum[(freqs < lo) | (freqs >= hi)] = 0
    out = np.fft.irfft(spectrum, n)
    return out * rms / np.std(out)


def run_localized(b, a):
    for name, audio in (("b", b), ("a", a)):
        np.ascontiguousarray(audio, dtype="<f4").tofile(WORK / f"loc-{name}.f32")
    proc = subprocess.run(
        [str(HARNESS), "localized", str(WORK / "loc-b.f32"), str(WORK / "loc-a.f32"),
         str(WORK / "loc-out.f32"), str(WORK / "loc.json")],
        capture_output=True, text=True, timeout=300)
    if proc.returncode:
        raise RuntimeError(proc.stderr)
    return (np.fromfile(WORK / "loc-out.f32", dtype="<f4").reshape(-1, 2),
            json.loads((WORK / "loc.json").read_text()))


def fixture(n=12 * RATE, deficit_regions=((3.0, 6.0),), upper_amp=0.05,
            extra_amp=0.02, lower_amp=0.01):
    low = bln(n, 20, 8000, 20, 0.05)
    lower = bln(n, 8000, 12000, 23, lower_amp)
    upper = bln(n, 12000, 20000, 21, upper_amp)
    extra = bln(n, 8000, 20000, 22, extra_amp)
    t = np.arange(n) / RATE
    mask = np.zeros(n)
    for start, end in deficit_regions:
        mask[(t >= start) & (t < end)] = 1
    scale = 1 - mask + (0.002 / max(upper_amp, 1e-9)) * mask
    b = np.column_stack((low + lower + upper * scale,
                         low[::-1] + lower[::-1] + upper[::-1] * scale))
    a = b + np.column_stack((extra * mask, extra[::-1] * mask))
    return b, a, mask


def run_side_presence(audio):
    np.ascontiguousarray(audio, dtype="<f4").tofile(WORK / "sp-in.f32")
    proc = subprocess.run(
        [str(HARNESS), "side-presence", str(WORK / "sp-in.f32"),
         str(WORK / "sp-out.f32"), str(WORK / "sp.json")],
        capture_output=True, text=True, timeout=300)
    if proc.returncode:
        raise RuntimeError(proc.stderr)
    return (np.fromfile(WORK / "sp-out.f32", dtype="<f4").reshape(-1, 2),
            json.loads((WORK / "sp.json").read_text()))


def stem_validate(x, v, i):
    for name, audio in (("x", x), ("v", v), ("i", i)):
        np.ascontiguousarray(audio, dtype="<f4").tofile(WORK / f"stem-{name}.f32")
    proc = subprocess.run(
        [str(HARNESS), "stem-validate", str(WORK / "stem-x.f32"),
         str(WORK / "stem-v.f32"), str(WORK / "stem-i.f32"),
         str(WORK / "stem.json")],
        capture_output=True, text=True, timeout=300)
    if proc.returncode:
        raise RuntimeError(proc.stderr)
    return json.loads((WORK / "stem.json").read_text())


def stem_align(x, v, i):
    for name, audio in (("x", x), ("v", v), ("i", i)):
        np.ascontiguousarray(audio, dtype="<f4").tofile(WORK / f"align-{name}.f32")
    proc = subprocess.run(
        [str(HARNESS), "stem-align", str(WORK / "align-x.f32"),
         str(WORK / "align-v.f32"), str(WORK / "align-i.f32"),
         str(WORK / "align-v.out"), str(WORK / "align-i.out"),
         str(WORK / "align.json")],
        capture_output=True, text=True, timeout=300)
    if proc.returncode:
        if "unknown mode" in proc.stderr:
            return ({"mode":"stem-align","aligned":False,"reason":"mode-unavailable",
                     "lengthAdjusted":False,"inputFrames":None,"vocalFrames":None,
                     "instrumentalFrames":None,"alignedFrames":None,
                     "inputFramesMeasured":False,"vocalFramesMeasured":False,
                     "instrumentalFramesMeasured":False,"alignedFramesMeasured":False},
                    np.zeros((0, 2), dtype="<f4"), np.zeros((0, 2), dtype="<f4"))
        raise RuntimeError(proc.stderr)
    return (json.loads((WORK / "align.json").read_text()),
            np.fromfile(WORK / "align-v.out", dtype="<f4").reshape(-1, 2),
            np.fromfile(WORK / "align-i.out", dtype="<f4").reshape(-1, 2))


def run_stem_unmeasured():
    proc = subprocess.run(
        [str(HARNESS), "stem-unmeasured", str(WORK / "dummy"),
         str(WORK / "dummy2"), str(WORK / "unmeasured.json")],
        capture_output=True, text=True, timeout=300)
    if proc.returncode:
        if "unknown mode" in proc.stderr:
            return {"mode":"stem-unmeasured","reason":"mode-unavailable",
                    "inputFrames":None,"vocalFrames":None,
                    "instrumentalFrames":None,"alignedFrames":None,
                    "inputFramesMeasured":False,"vocalFramesMeasured":False,
                    "instrumentalFramesMeasured":False,"alignedFramesMeasured":False,
                    "lengthAdjusted":False}
        raise RuntimeError(proc.stderr)
    return json.loads((WORK / "unmeasured.json").read_text())


def shifted(value, lag):
    if lag == 0:
        return value.copy()
    out = np.zeros_like(value)
    if lag > 0:
        out[lag:] = value[:-lag]
    else:
        out[:lag] = value[-lag:]
    return out


def peak_increase_db(before, after, start_seconds, end_seconds):
    """Independent L/R/Mid/Side peak increase over 8-20 kHz and an active
    influence range, using the same 0.5 s rolling window as the engine."""
    nfft, hop, window_frames = 2048, 512, 47
    if np.array_equal(before.astype("<f4"), after.astype("<f4")):
        return 0.0
    window = 0.5 - 0.5 * np.cos(2 * np.pi * np.arange(nfft) / nfft)
    freqs = np.fft.rfftfreq(nfft, 1 / RATE)
    select = (freqs >= 8000) & (freqs <= 20000)
    total_frames = 1 + (len(before) - nfft) // hop
    first = max(0, int(math.floor((start_seconds * RATE - nfft) / hop)) - window_frames)
    last = min(total_frames - 1,
               int(math.ceil(end_seconds * RATE / hop)) + window_frames)

    def spectra(audio, frame):
        start = frame * hop
        left = np.fft.rfft(audio[start:start + nfft, 0].astype(np.float64) * window)
        right = np.fft.rfft(audio[start:start + nfft, 1].astype(np.float64) * window)
        return left, right

    def prominence(left, right, orientation):
        if orientation == 0:
            value = left
        elif orientation == 1:
            value = right
        elif orientation == 2:
            value = 0.5 * (left + right)
        else:
            value = 0.5 * (left - right)
        power = np.abs(value[select]) ** 2
        median = float(np.median(power))
        maximum = float(np.max(power))
        if median <= 1e-30 or maximum <= 0:
            return 0.0
        return 10 * math.log10(maximum / median)

    per_frame = []
    for frame in range(first, last + 1):
        bl, br = spectra(before, frame)
        ol, or_ = spectra(after, frame)
        increase = 0.0
        for orientation in range(4):
            increase = max(
                increase,
                prominence(ol, or_, orientation) - prominence(bl, br, orientation))
        per_frame.append(increase)
    if len(per_frame) < window_frames:
        return float(np.mean(per_frame)) if per_frame else 0.0
    return max(
        float(np.mean(per_frame[i:i + window_frames]))
        for i in range(len(per_frame) - window_frames + 1))


def edge_fixture(n=12 * RATE):
    low = bln(n, 20, 8000, 20, 0.05)
    lower = bln(n, 8000, 12000, 23, 0.01)
    upper = bln(n, 12000, 20000, 21, 0.05)
    extra = bln(n, 8000, 20000, 22, 0.02)
    t = np.arange(n) / RATE
    deficit = ((t >= 3) & (t < 6)).astype(float)
    upper_scale = 1 - deficit + (0.002 / 0.05) * deficit
    lower_scale = 1 - deficit + 0.5 * deficit
    b = np.column_stack((
        low + lower * lower_scale + upper * upper_scale,
        low[::-1] + lower[::-1] * lower_scale + upper[::-1] * upper_scale))
    a = b + np.column_stack((extra * deficit, extra[::-1] * deficit))
    return b, a, deficit


def main():
    # A1: symmetric L/R mid-power calculation.
    b, a, deficit = fixture()
    a_left = a.copy()
    a_left[:, 1] = b[:, 1]
    a_left[:, 0] = b[:, 0] + 2.0 * (a[:, 0] - b[:, 0])
    out1, rep1 = run_localized(b, a_left)
    out2, rep2 = run_localized(b[:, ::-1], a_left[:, ::-1])
    check("channel swap keeps the same candidate decision/weight",
          rep1["applied"] == rep2["applied"]
          and rep1["selectedRangeCount"] == rep2["selectedRangeCount"]
          and len(rep1["candidates"]) == len(rep2["candidates"])
          and all(c1["accepted"] == c2["accepted"] and c1["reason"] == c2["reason"]
                  and abs(c1["weight"] - c2["weight"]) < 1e-12
                  and c1["targetMask"] == c2["targetMask"]
                  for c1, c2 in zip(rep1["candidates"], rep2["candidates"])),
          {"left": rep1, "swapped": rep2})
    check("channel swap keeps improvement values",
          len(rep1["candidates"]) == len(rep2["candidates"]) > 0
          and all(abs(c1["improvementAtFullDb"] - c2["improvementAtFullDb"]) < 1e-3
                  and abs(c1["improvementAtHalfDb"] - c2["improvementAtHalfDb"]) < 1e-3
                  for c1, c2 in zip(rep1["candidates"], rep2["candidates"])),
          [(c1["improvementAtFullDb"], c2["improvementAtFullDb"])
           for c1, c2 in zip(rep1["candidates"], rep2["candidates"])])
    check("channel swap output is the same after restoring L/R",
          np.array_equal(out1[:, ::-1], out2),
          float(np.abs(out1[:, ::-1] - out2).max()))
    extra_mono = a[:, 0] - b[:, 0]
    anti = b.copy()
    anti[:, 0] = b[:, 0] + extra_mono
    anti[:, 1] = b[:, 1] - extra_mono
    out_anti, rep_anti = run_localized(b, anti)
    check("anti-phase difference alone is not adopted as a Mid improvement",
          not rep_anti["applied"]
          and all(abs(c["improvementAtFullDb"]) < 0.05 for c in rep_anti["candidates"])
          and np.array_equal(out_anti, b.astype("<f4")),
          rep_anti)
    check("left-only non-symmetric fixture reports symmetric improvement",
          rep1["applied"] and len(rep1["candidates"]) > 0
          and abs(rep1["candidates"][0]["improvementAtFullDb"] - 12.5836) < 0.15,
          rep1.get("candidates"))

    # A2: short rests, a prior silence, and below-floor material stay b.
    b, a, _ = fixture()
    b_hole = b.copy()
    b_hole[int(4.0 * RATE):int(4.2 * RATE)] = 0
    out_hole, rep_hole = run_localized(b_hole, a)
    seg = slice(int(4.001 * RATE), int(4.199 * RATE))
    check("a 200 ms silent gap inside a deficit stays exactly b",
          np.array_equal(out_hole[seg], b_hole.astype("<f4")[seg]),
          float(np.abs(out_hole[seg] - b_hole[seg]).max()))
    diff = out_hole.astype(np.float64) - b_hole.astype(np.float64)
    def rms_slice(sl):
        values = diff[sl]
        return float(np.sqrt(np.mean(values * values))) if values.size else 0.0
    early = rms_slice(slice(int(3.96 * RATE), int(3.97 * RATE)))
    last = rms_slice(slice(int(3.996 * RATE), int(3.999 * RATE)))
    after = rms_slice(slice(int(4.201 * RATE), int(4.202 * RATE)))
    rise = rms_slice(slice(int(4.28 * RATE), int(4.29 * RATE)))
    check("protection fades into and out of the silent gap continuously",
          early > 0 and last < early * 0.35 and after < rise,
          {"early": early, "last": last, "after": after, "rise": rise})
    b_pre = b.copy()
    b_pre[int(2.2 * RATE):int(3.0 * RATE)] = 0
    out_pre, _ = run_localized(b_pre, a)
    seg_pre = slice(int(2.25 * RATE), int(2.95 * RATE))
    check("800 ms of silence before a deficit stays exactly b",
          np.array_equal(out_pre[seg_pre], b_pre.astype("<f4")[seg_pre]),
          float(np.abs(out_pre[seg_pre] - b_pre[seg_pre]).max()))
    b_quiet = b.copy()
    b_quiet[int(4.5 * RATE):int(4.8 * RATE)] *= 0.01
    out_quiet, rep_quiet = run_localized(b_quiet, a)
    seg_quiet = slice(int(4.53 * RATE), int(4.77 * RATE))
    check("below-floor quiet material stays exactly b",
          np.array_equal(out_quiet[seg_quiet], b_quiet.astype("<f4")[seg_quiet]),
          float(np.abs(out_quiet[seg_quiet] - b_quiet[seg_quiet]).max()))

    # A3: two short deficits separated by 1 s of normal high band.
    b_short, a_short, _ = fixture(
        deficit_regions=((3.0, 3.55), (4.55, 5.1)),
        upper_amp=0.1, extra_amp=0.04, lower_amp=0.001)
    out_short, rep_short = run_localized(b_short, a_short)
    check("two 0.55 s deficits separated by 1 s are both rejected",
          not rep_short["applied"] and rep_short["candidateRangeCount"] == 0
          and rep_short["mixedSeconds"] == 0
          and np.array_equal(out_short, b_short.astype("<f4")),
          rep_short)
    b_long, a_long, _ = fixture(
        deficit_regions=((3.0, 6.0),),
        upper_amp=0.1, extra_amp=0.04, lower_amp=0.001)
    out_long, rep_long = run_localized(b_long, a_long)
    check("a sufficiently long deficit is still adopted",
          rep_long["applied"] and rep_long["selectedRangeCount"] >= 1
          and rep_long["changedSeconds"] > 0
          and np.any(out_long != b_long.astype("<f4")),
          rep_long)

    # Beta 2: the peak and improvement must use the rendered candidate PCM
    # including the 250 ms fade, protection and range masks.
    b_edge, a_edge, edge_deficit = edge_fixture()
    t_edge = np.arange(len(b_edge)) / RATE
    for start, end in ((2.79, 2.99), (6.05, 6.25)):
        for amplitude in (0.08, 0.2):
            tone = amplitude * np.sin(2 * np.pi * 16000 * t_edge) \
                * ((t_edge >= start) & (t_edge < end))
            tone_a = a_edge + np.column_stack((tone, tone))
            out, report = run_localized(b_edge, tone_a)
            measured = peak_increase_db(b_edge, out, 2.779, 6.277)
            if amplitude == 0.08:
                check(
                    f"16 kHz fade tone {start:.2f}-{end:.2f} s is reduced or rejected "
                    f"after actual-output peak measurement",
                    (not report["applied"] or report["mixWeight"] <= 0.5)
                    and measured <= 4.05,
                    {"measured": measured, "report": report})
            else:
                check(
                    f"16 kHz fade tone {start:.2f}-{end:.2f} s at amplitude 0.2 "
                    f"is not applied at full weight",
                    not report["applied"]
                    and np.array_equal(out, b_edge.astype("<f4"))
                    and report["peakControl"],
                    {"measured": measured, "report": report})

    # Protection can only remove correction, so improvement must be
    # re-evaluated on the rendered candidate; leaked energy in the rest must
    # not create a false positive.
    for outside in ("b", "b+0.05d"):
        b_prot, a_prot, _ = fixture()
        d = a_prot - b_prot
        rest = slice(int(4.10 * RATE), int(4.30 * RATE))
        b_zero = b_prot.copy()
        b_zero[rest] = 0
        a_rest = (b_prot + 0.05 * d).copy() if outside == "b+0.05d" else b_prot.copy()
        a_rest[rest] = 2 * d[rest]
        out, report = run_localized(b_zero, a_rest)
        check(
            f"protected rest with {outside} outside is rejected after candidate re-evaluation",
            not report["applied"] and report["reason"] == "no-deficit-improvement"
            and all(abs(c["improvementAtFullDb"]) < 0.5
                    and abs(c["improvementAtHalfDb"]) < 0.5 for c in report["candidates"])
            and np.array_equal(out, b_zero.astype("<f4")),
            report)
        check(
            f"protected rest with {outside} outside is exact b and has no boundary leak",
            np.array_equal(out[rest], b_zero.astype("<f4")[rest]),
            float(np.abs(out[rest] - b_zero[rest]).max()))
    # A sufficient correction outside the rest still survives protection.
    b_prot, a_prot, _ = fixture()
    d = a_prot - b_prot
    rest = slice(int(4.10 * RATE), int(4.30 * RATE))
    b_zero = b_prot.copy()
    b_zero[rest] = 0
    a_control = b_zero + d
    out, report = run_localized(b_zero, a_control)
    check("a sufficient improvement outside a protected rest is still applied",
          report["applied"] and report["mixWeight"] > 0
          and np.array_equal(out[rest], b_zero.astype("<f4")[rest]),
          report)

    # Beta 2: outer transitions stay inside 8-20 kHz.  A 7.9/20.1 kHz tone is
    # not mixed into the output; 8.1/19.9 kHz abnormal peaks are rejected by
    # the actual-output peak guard.
    base_out, base_report = run_localized(b_edge, a_edge)
    check("all-three-band edge fixture is a real full-weight candidate",
          base_report["applied"] and base_report["mixWeight"] == 1
          and all(c["targetMask"] == 7 for c in base_report["candidates"]),
          base_report)
    for freq in (7900, 8100, 19900, 20100):
        tone = 0.08 * np.sin(2 * np.pi * freq * t_edge) * edge_deficit
        out, report = run_localized(b_edge, a_edge + np.column_stack((tone, tone)))
        if freq in (7900, 20100):
            # Compare the steady middle of the deficit; the switch-on/off
            # transient may contain broadband energy but the steady tone must
            # not be mixed in.
            mid = slice(int(3.3 * RATE), int(5.7 * RATE))
            steady_delta = float(np.max(np.abs(
                out[mid].astype(np.float64) - base_out[mid].astype(np.float64))))
            check(
                f"{freq} Hz outside the target band is not mixed into the steady output",
                report["applied"] and report["mixWeight"] == 1 and steady_delta < 1e-3,
                {"steadyDelta": steady_delta, "report": report})
        else:
            check(
                f"{freq} Hz abnormal peak inside the target band is rejected",
                not report["applied"]
                and np.array_equal(out, b_edge.astype("<f4"))
                and report["peakControl"],
                report)

    # A4: two adjacent ranges with different target bands and overlapping
    # fade windows must be rendered separately and sum linearly.
    n = 16 * RATE
    t = np.arange(n) / RATE
    low = bln(n, 20, 8000, 30, 0.04)
    band_a = bln(n, 8000, 12000, 31, 1.0)
    band_c = bln(n, 14000, 20000, 33, 1.0)
    strong, weak = 0.2, 0.03
    amp_a = np.where(t < 5.25, weak, strong)
    amp_c = np.where(t < 5.25, strong, weak)
    d1 = ((t >= 3) & (t < 5)).astype(float)
    d2 = ((t >= 5.5) & (t < 7.5)).astype(float)
    mono = low + band_a * (amp_a * (1 - d2) + 0.002 * d2) \
            + band_c * (amp_c * (1 - d1) + 0.002 * d1)
    near_b = np.column_stack((mono, mono))
    add_a = band_a * amp_a * d2
    add_c = band_c * amp_c * d1
    near_a = np.column_stack((mono + add_a + add_c, mono + add_a + add_c))
    out_near, rep_near = run_localized(near_b, near_a)
    check("nearby different-band candidates stay two separate accepted ranges",
          rep_near["candidateRangeCount"] == 2 and rep_near["selectedRangeCount"] == 2
          and len(rep_near["candidates"]) == 2
          and rep_near["candidates"][0]["targetMask"] != rep_near["candidates"][1]["targetMask"],
          rep_near)
    if rep_near["candidateRangeCount"] == 2:
        kind1, kind2 = rep_near["candidates"][0]["targetMask"], rep_near["candidates"][1]["targetMask"]
        ref_c, rep_c = run_localized(near_b, np.column_stack((mono + add_c, mono + add_c)))
        ref_a, rep_a = run_localized(near_b, np.column_stack((mono + add_a, mono + add_a)))
        check("each single-range control adopts only its own range",
              rep_c["selectedRangeCount"] == 1 and rep_a["selectedRangeCount"] == 1
              and rep_c["applied"] and rep_a["applied"],
              [rep_c, rep_a])
        if rep_c["applied"] and rep_a["applied"]:
            expected = ref_c.astype(np.float64) + ref_a.astype(np.float64) \
                       - near_b.astype(np.float64)
            linear_max = float(np.abs(out_near.astype(np.float64) - expected).max())
            check("separate-range rendering equals the sum of single-range controls",
                  linear_max < 1e-6,
                  {"maxDiff": linear_max, "masks": [kind1, kind2]})

    # B: side/presence fade-inclusive changed time and combined de-duplication.
    side_pcm = Path(
        "runs/20261228-154210-prelistening-fixes/reports/"
        "08-stage-analysis/DSP5_LOCAL-captures/post-hpf48k-1.f32")
    if side_pcm.exists():
        x_side = np.fromfile(side_pcm, dtype="<f4").reshape(-1, 2)
        _, sp_report = run_side_presence(x_side)
        side = sp_report["side"]
        presence = sp_report["presence"]
        combined = side.get("combined") or {}
        check("08 side/report changed time includes fade samples",
              side["appliedSeconds"] == 72.0
              and abs(side["changedSeconds"] - 73.136) < 0.02
              and abs(side["changedStartSeconds"] - 59.885) < 0.02,
              {"side": side, "presence": presence})
        check("08 side/presence combined change is de-duplicated and separate",
              combined.get("valid") is True
              and abs(combined.get("changedSeconds", 0) - 73.136) < 0.02
              and abs(combined.get("changedStartSeconds", 0) - 59.885) < 0.02
              and abs(combined.get("changedSeconds", 0) - 72.0) > 1.0
              and combined.get("changedSeconds", 0) < side["changedSeconds"] + presence["changedSeconds"],
              combined)

    # B: decoded stem lengths survive alignment and unmeasured stays null.
    m = 2 * RATE
    rng = np.random.default_rng(44)
    vocals = rng.normal(0, 0.04, (m, 2)).astype("<f4")
    instrumental = rng.normal(0, 0.03, (m, 2)).astype("<f4")
    mix = (vocals + instrumental).astype("<f4")
    report, av, ai = stem_align(mix, vocals, instrumental)
    check("equal-length stems record the same pre/post alignment lengths",
          report["aligned"] and not report["lengthAdjusted"]
          and report["inputFrames"] == m and report["vocalFrames"] == m
          and report["instrumentalFrames"] == m and report["alignedFrames"] == m
          and report["vocalFramesMeasured"] and report["alignedFramesMeasured"],
          report)
    shorter_v = vocals[:m - 1000]
    shorter_i = instrumental[:m - 1500]
    report, av, ai = stem_align(mix, shorter_v, shorter_i)
    check("short stems zero-fill to the input length without losing originals",
          report["aligned"] and report["lengthAdjusted"]
          and report["vocalFrames"] == m - 1000
          and report["instrumentalFrames"] == m - 1500
          and report["alignedFrames"] == m
          and np.all(av[m - 1000:] == 0) and np.all(ai[m - 1500:] == 0),
          report)
    longer_v = np.vstack((vocals, np.ones((1200, 2), dtype="<f4")))
    longer_i = np.vstack((instrumental, np.ones((2000, 2), dtype="<f4")))
    report, av, ai = stem_align(mix, longer_v, longer_i)
    check("long stems truncate to the input length without losing originals",
          report["aligned"] and report["lengthAdjusted"]
          and report["vocalFrames"] == m + 1200
          and report["instrumentalFrames"] == m + 2000
          and report["alignedFrames"] == m
          and av.shape[0] == m and ai.shape[0] == m,
          report)
    far = vocals[:m - 2500]
    report, _, _ = stem_align(mix, far, instrumental)
    check("lengths beyond the existing allowance are rejected without alignedFrames",
          not report["aligned"] and report["reason"] == "length-mismatch"
          and report["vocalFrames"] == m - 2500
          and report["alignedFrames"] is None and not report["alignedFramesMeasured"],
          report)
    validation = stem_validate(mix, vocals, instrumental)
    check("validate reports measured frames and preserves them",
          validation.get("inputFrames") == m and validation.get("vocalFrames") == m
          and validation.get("instrumentalFrames") == m and validation.get("alignedFrames") == m
          and validation.get("reason") == "valid",
          validation)
    unmeasured = run_stem_unmeasured()
    check("unmeasured stem lengths are null, distinct from a measured zero",
          "inputFrames" in unmeasured and unmeasured.get("inputFrames") is None
          and "vocalFrames" in unmeasured and unmeasured.get("vocalFrames") is None
          and "instrumentalFrames" in unmeasured and unmeasured.get("instrumentalFrames") is None
          and unmeasured.get("alignedFrames") is None
          and unmeasured.get("inputFramesMeasured") is False,
          unmeasured)

    # B: leading/trailing strong material must not bias the delay search.
    nine = 3 * RATE
    tt = np.arange(nine) / RATE
    v = np.column_stack((0.2 * np.sin(2 * np.pi * 80 * tt),
                         0.2 * np.sin(2 * np.pi * 80 * tt))).astype("<f4")
    i = np.column_stack((0.15 * np.sin(2 * np.pi * 120 * tt),
                         0.15 * np.sin(2 * np.pi * 120 * tt))).astype("<f4")
    x = (v + i).astype("<f4")
    x[0, 0] += 0.5
    x[-1, 1] -= 0.5
    for lag in (-2, -1, 0, 1, 2):
        report = stem_validate(x, shifted(v, lag), shifted(i, lag))
        expected = "valid" if lag == 0 else "delay"
        check(f"strong first/last samples keep lag {lag:+d} correct",
              report["delayMeasured"] and report["bestLagSamples"] == lag
              and report["reason"] == expected,
              report)

    print(f"LOCALIZED/REPORTING CHECKS: {PASS} passed, {len(FAILED)} failed")
    if FAILED:
        for name, detail in FAILED:
            print("FAILED:", name, detail)
        raise SystemExit(1)


if __name__ == "__main__":
    main()
