#!/usr/bin/env python3
"""High-precision EBU R128 / BS.1770-4 integrated loudness measurement.

The app's JSON stores FFmpeg's one-decimal LUFS/true-peak summary.  Those
values are not used here: integrated loudness is recomputed from decoded
48 kHz PCM with the 400 ms / 100 ms gated blocks and the standard K-weighting
filters.  True peak is measured with 4x oversampling.  Use this for the
0.2-LU comparison-copy check and for reporting precision beyond 0.1 LU.
"""
from __future__ import annotations
import argparse
import json
import subprocess
from pathlib import Path

import numpy as np
from scipy.signal import lfilter, resample_poly

# BS.1770-4 K-weighting coefficients at 48 kHz.
B_SHELF = np.array([1.53512485958697, -2.69169618940638, 1.19839281085285])
A_SHELF = np.array([1.0, -1.69065929318241, 0.73248077421585])
B_HP = np.array([1.0, -2.0, 1.0])
A_HP = np.array([1.0, -1.99004745483398, 0.99007225036621])
BLOCK = 19200
STEP = 4800


def decode(path: Path, ffmpeg: str | Path) -> np.ndarray:
    raw = subprocess.check_output(
        [str(ffmpeg), "-v", "error", "-nostdin", "-i", str(path), "-map", "0:a:0",
         "-vn", "-ac", "2", "-ar", "48000", "-f", "f32le", "-"],
        text=False)
    return np.frombuffer(raw, dtype="<f4").reshape(-1, 2).astype(np.float64)


def integrated_loudness(samples: np.ndarray) -> float:
    if len(samples) < BLOCK:
        return float("-inf")
    weighted = np.empty_like(samples)
    for channel in range(2):
        x = samples[:, channel]
        x = lfilter(B_SHELF, A_SHELF, x)
        x = lfilter(B_HP, A_HP, x)
        weighted[:, channel] = x
    squares = weighted * weighted
    cumulative = np.vstack([np.zeros((1, 2)), np.cumsum(squares, axis=0)])
    starts = np.arange(0, len(samples) - BLOCK + 1, STEP)
    ends = starts + BLOCK
    means = (cumulative[ends] - cumulative[starts]) / BLOCK
    # Sum of channel mean squares, channel weights 1.0 for L and R.
    z = means.sum(axis=1)
    with np.errstate(divide="ignore"):
        loudness = -0.691 + 10.0 * np.log10(z)
    absolute = loudness > -70.0
    if not np.any(absolute):
        return float("-inf")
    ungated_mean = float(z[absolute].mean())
    relative = -0.691 + 10.0 * np.log10(ungated_mean) - 10.0
    selected = absolute & (loudness > relative)
    if not np.any(selected):
        return float("-inf")
    return -0.691 + 10.0 * np.log10(float(z[selected].mean()))


def true_peak(samples: np.ndarray, oversample: int = 4) -> float:
    """Peak of the 4x oversampled signal; chunks overlap to avoid edges."""
    if len(samples) == 0:
        return 0.0
    chunk = 1 << 20
    overlap = 4096
    peak = 0.0
    for channel in range(2):
        x = samples[:, channel]
        for start in range(0, len(x), chunk):
            end = min(len(x), start + chunk)
            lo = max(0, start - overlap)
            hi = min(len(x), end + overlap)
            up = resample_poly(x[lo:hi], oversample, 1)
            # Ignore transition regions at the artificial chunk ends.
            a = (start - lo) * oversample
            b = (end - lo) * oversample
            peak = max(peak, float(np.max(np.abs(up[a:b]))))
    return peak


def measure(path: Path, ffmpeg: str | Path) -> dict:
    samples = decode(path, ffmpeg)
    lufs = integrated_loudness(samples)
    sample_peak = float(np.max(np.abs(samples))) if len(samples) else 0.0
    tp = true_peak(samples)
    return {
        "path": str(path),
        "frames": int(len(samples)),
        "durationSeconds": len(samples) / 48000.0,
        "integratedLUFS": lufs,
        "samplePeakDbFS": 20.0 * np.log10(sample_peak) if sample_peak > 0 else -np.inf,
        "truePeakDbTP": 20.0 * np.log10(tp) if tp > 0 else -np.inf,
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("ffmpeg")
    parser.add_argument("files", nargs="+", type=Path)
    args = parser.parse_args()
    results = [measure(path, args.ffmpeg) for path in args.files]
    for row in results:
        print(json.dumps(row, ensure_ascii=False))


if __name__ == "__main__":
    main()
