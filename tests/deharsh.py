"""Native De-Harsh contract tests: safety, bypass, effect, phase, stereo, latency, speed."""
from pathlib import Path
import os
import re
import subprocess
import sys
import tempfile
import time

import numpy as np
from scipy.signal import butter, correlate, sosfilt

ROOT = Path(__file__).resolve().parents[1]
RATE, N, H = 48_000, 2048, 512
MODES = {"off": 0, "weak": 1, "medium": 2, "strong": 3}

SOURCE = r"""
#include "DeHarsh.hpp"
#include <cstdio>
#include <cstdlib>
int main(int argc,char**argv){
    using namespace chika;
    if(argc<2) return 2;
    int mode=std::atoi(argv[1]);
    FILE* in=stdin; FILE* out=stdout;
    if(argc==4){
        in=fopen(argv[2],"rb"); out=fopen(argv[3],"wb");
        if(!in||!out) return 3;
    }
    Audio x; std::vector<float> block(1<<16); size_t n;
    while((n=fread(block.data(),sizeof(float),block.size(),in))>0)
        x.insert(x.end(),block.data(),block.data()+n);
    Audio y=deHarsh(x,mode);
    fwrite(y.data(),sizeof(float),y.size(),out);
    if(argc==4){ fclose(in); fclose(out); }
    return 0;
}
"""


def compile_harness(tmp):
    source = tmp / "deharsh_harness.cpp"
    binary = tmp / "deharsh"
    source.write_text(SOURCE)
    subprocess.run(
        ["xcrun", "clang++", "-std=c++17", "-O3", "-I", str(ROOT / "engine"),
         "-framework", "Accelerate", str(source), "-o", str(binary)],
        check=True,
    )
    return binary


def process(binary, mode, audio, env=None):
    audio = np.ascontiguousarray(audio, dtype="<f4")
    raw = subprocess.check_output([str(binary), str(mode)], input=audio.tobytes(), env=env)
    output = np.frombuffer(raw, dtype="<f4").reshape(audio.shape).copy()
    return output


def band_energy(audio, low, high, start=None, end=None):
    if start is None:
        start = RATE * 2
    if end is None:
        end = -RATE
    mono = audio[start:end, 0].astype(np.float64)
    spectrum = np.fft.rfft(mono * np.hanning(len(mono)))
    frequency = np.fft.rfftfreq(len(mono), 1 / RATE)
    return float(np.sum(np.abs(spectrum[(frequency >= low) & (frequency <= high)]) ** 2))


def band_change(before, after, low, high):
    return 10 * np.log10(
        max(band_energy(after, low, high), 1e-30)
        / max(band_energy(before, low, high), 1e-30)
    )


def harsh_fixture():
    rng = np.random.default_rng(1)
    n = RATE * 6
    t = np.arange(n) / RATE
    x = np.zeros((n, 2), dtype="f")
    for frequency, amplitude in [(200, .06), (800, .05), (1800, .04), (8000, .06),
                                 (8150, .04), (10000, .04), (12000, .03)]:
        x[:, 0] += amplitude * np.sin(2 * np.pi * frequency * t + .3)
        x[:, 1] += amplitude * np.sin(2 * np.pi * frequency * t + .6)
    x += rng.normal(0, .004, (n, 2)).astype("f")
    air = butter(2, 4000, btype="highpass", fs=RATE, output="sos")
    x += sosfilt(air, rng.normal(0, .004, (n, 2)), axis=0).astype("f")
    x *= np.float32(.6)
    return x


def bandpass(audio, low, high):
    sos = butter(4, [low, high], btype="bandpass", fs=RATE, output="sos")
    return sosfilt(sos, audio, axis=0)


def resonant_noise(noise, q, boost_db=12, centre=7000):
    spectrum = np.fft.rfft(noise)
    frequency = np.fft.rfftfreq(len(noise), 1 / RATE)
    ratio = np.zeros_like(frequency)
    live = frequency > 0
    ratio[live] = q * (frequency[live] / centre - centre / frequency[live])
    gain = 1 + (10 ** (boost_db / 20) - 1) / (1 + ratio ** 2)
    return np.fft.irfft(spectrum * gain, n=len(noise)).astype("f")


def check_noise_and_q(binary):
    rng = np.random.default_rng(7)
    n = RATE * 6
    flat = rng.normal(0, .1, n).astype("f")
    mono = np.column_stack((flat, flat))
    flat_change = {}
    for mode in (1, 2, 3, 4):
        y = process(binary, mode, mono)
        flat_change[mode] = band_change(mono, y, 6500, 7500)
        assert flat_change[mode] > (-1.0 if mode == 4 else -.6), (mode, flat_change[mode])
    print("PASS flat-noise rejection", {k: round(v, 2) for k, v in flat_change.items()})

    for q in (50, 20, 10, 6, 4, 2.5):
        resonance = resonant_noise(flat, q)
        stereo = np.column_stack((resonance, resonance))
        extra = {}
        for mode in (1, 2, 3, 4):
            y = process(binary, mode, stereo)
            extra[mode] = band_change(stereo, y, 6500, 7500) - flat_change[mode]
        if q >= 10:
            assert extra[1] < -1.0 and extra[2] < -2.0 and extra[3] < -3.0, (q, extra)
        elif q == 6:
            assert extra[1] < -.5 and extra[2] < -1.2 and extra[3] < -4.0, (q, extra)
        elif q == 4:
            assert extra[1] < -.15 and extra[2] < -.5 and extra[3] < -2.5, (q, extra)
        else:
            assert extra[3] < -1.2, (q, extra)
        assert extra[4] < extra[3] < extra[2] < extra[1], (q, extra)
        print("PASS Q", q, "extra reduction", {k: round(v, 2) for k, v in extra.items()})

    t = np.arange(n) / RATE
    centre_bin = 341
    center, between = centre_bin * RATE / N, (centre_bin + .5) * RATE / N
    values = []
    for frequency in (center, between):
        tone = (.1 * np.sin(2 * np.pi * frequency * t)).astype("f")
        stereo = np.column_stack((tone, tone))
        values.append([band_change(stereo, process(binary, mode, stereo), 7900, 8250)
                       for mode in (1, 2, 3, 4)])
    differences = [abs(a - b) for a, b in zip(values[0], values[1])]
    assert max(differences) < 1.5, values
    print("PASS bin-centre versus inter-bin tone difference",
          [round(float(value), 2) for value in differences])


def check_onset_guard(binary):
    onset, length = RATE, RATE // 5
    u = np.arange(length) / RATE
    burst = (.45 * np.sin(2 * np.pi * 8000 * u) + .25 * np.sin(2 * np.pi * 10000 * u)).astype("f")
    for floor in (0, 1e-4, 1e-2):
        rng = np.random.default_rng(11)
        base = rng.normal(0, floor, RATE * 2).astype("f")
        with_burst = base.copy()
        with_burst[onset:onset + length] += burst
        without_y = process(binary, 3, np.column_stack((base, base)))
        with_y = process(binary, 3, np.column_stack((with_burst, with_burst)))
        causal_difference = float(np.max(np.abs(with_y[onset - 512:onset] - without_y[onset - 512:onset])))
        assert causal_difference < 1e-5, (floor, causal_difference)
        print("PASS causal pre-window floor", floor, "future-burst influence", causal_difference)

    for gap in (.1, .3):
        first = np.zeros(RATE * 2, "f")
        first[onset:onset + length] += burst
        second = onset + length + int(gap * RATE)
        both = first.copy()
        both[second:second + length] += burst
        first_y = process(binary, 3, np.column_stack((first, first)))
        both_y = process(binary, 3, np.column_stack((both, both)))
        assert np.max(np.abs(both_y[second - 512:second] - first_y[second - 512:second])) < 1e-5
    print("PASS repeated bursts do not change their own pre-window")

    # A smooth +2 dB swell 30 ms after t=1 s must not change the already
    # emitted pre-swell audio (no reverse pumping from future lookahead).
    t = np.arange(RATE * 2) / RATE
    steady = (.1 * np.sin(2 * np.pi * 8000 * t)).astype("f")
    swell = steady.copy()
    start, ramp_length = RATE, int(.03 * RATE)
    gain = 10 ** (2 / 20)
    swell[start:start + ramp_length] *= np.linspace(1, gain, ramp_length, dtype="f")
    swell[start + ramp_length:] *= gain
    pre = slice(start - 512, start)
    without_y = process(binary, 3, np.column_stack((steady, steady)))
    with_y = process(binary, 3, np.column_stack((swell, swell)))
    assert np.max(np.abs(with_y[pre] - without_y[pre])) < 1e-5
    print("PASS future swell leaves the preceding 512 samples unchanged")


def check_rhythm_stability(binary):
    n = RATE * 6
    t = np.arange(n) / RATE
    pilot = (.04 * np.sin(2 * np.pi * 7410 * t) + .03 * np.sin(2 * np.pi * 7525 * t)).astype("f")
    rng = np.random.default_rng(7)
    hat_sos = butter(2, [8000, 14000], btype="bandpass", fs=RATE, output="sos")
    hat = sosfilt(hat_sos, rng.normal(0, .08, n)).astype("f")
    measure_sos = butter(4, [7200, 7800], btype="bandpass", fs=RATE, output="sos")

    def envelope_db(audio):
        filtered = sosfilt(measure_sos, audio[:, 0]).astype("float64")
        width = int(.01 * RATE)
        rms = np.sqrt(np.convolve(filtered * filtered, np.ones(width) / width, "same") + 1e-20)
        return 20 * np.log10(rms)

    steady = np.column_stack((pilot, pilot))
    steady_gain = float(np.median((envelope_db(process(binary, 3, steady)) - envelope_db(steady))[2 * RATE:-RATE]))
    for interval in (.125, .107):
        gate = np.zeros(n, "f")
        width = int(.025 * RATE)
        for start in range(RATE // 2, n - width, int(interval * RATE)):
            gate[start:start + width] = np.linspace(1, 0, width, dtype="f") ** 2
        rhythm = (pilot + hat * gate * .5).astype("f")
        stereo = np.column_stack((rhythm, rhythm))
        y = process(binary, 3, stereo)
        gain = envelope_db(y) - envelope_db(stereo)
        middle = gain[2 * RATE:-RATE]
        median = float(np.median(middle))
        spread = float(np.percentile(middle, 95) - np.percentile(middle, 5))
        assert abs(median - steady_gain) < 2.0, (interval, steady_gain, median)
        assert spread < 4.0, (interval, spread)
        print("PASS rhythmic HF stability", interval, "median gain", round(median, 2),
              "vs steady", round(steady_gain, 2), "p5-p95", round(spread, 2))


def check_asan_boundaries(tmp):
    source = tmp / "deharsh_harness.cpp"
    source.write_text(SOURCE)
    binary = tmp / "deharsh-asan"
    subprocess.run(
        ["xcrun", "clang++", "-std=c++17", "-O1", "-g", "-fsanitize=address",
         "-fno-omit-frame-pointer", "-I", str(ROOT / "engine"), "-framework", "Accelerate",
         str(source), "-o", str(binary)],
        check=True,
    )
    environment = dict(os.environ)
    environment["ASAN_OPTIONS"] = "detect_leaks=0:abort_on_error=1"
    for frames in (1, 128, 2047, 2048, 2049, 2559, 2560, RATE):
        signal = np.random.default_rng(frames).normal(0, .1, (frames, 2)).astype("f")
        y = process(binary, 3, signal, env=environment)
        assert y.shape == signal.shape and np.isfinite(y).all()
    print("PASS ASan boundary lengths through 2048..2560 samples")


def check_safety(binary):
    silence = np.zeros((RATE, 2), "f")
    for mode in (1, 2, 3, 4):
        y = process(binary, mode, silence)
        assert y.shape == silence.shape and np.isfinite(y).all() and not y.any(), mode

    t = np.arange(RATE) / RATE
    full = np.column_stack((np.sin(2 * np.pi * 8000 * t), np.sin(2 * np.pi * 8000 * t + .4))).astype("f")
    alternating = np.tile(np.array([1., -1.], dtype="f"), (RATE // 2, 2))
    noise = np.random.default_rng(9).uniform(-1, 1, (RATE, 2)).astype("f")
    dc = np.ones((RATE, 2), dtype="f")
    for name, signal in [("full-scale-8k", full), ("nyquist", alternating), ("hf-noise", noise), ("dc", dc)]:
        for mode in (1, 2, 3, 4):
            y = process(binary, mode, signal)
            assert np.isfinite(y).all() and y.shape == signal.shape, (name, mode)
            assert np.max(np.abs(y)) < 3, (name, mode, float(np.max(np.abs(y))))

    # A gated resonance in silence must not create a visible pre-ring or click.
    n = RATE * 2
    burst = np.zeros((n, 2), "f")
    onset, length = RATE, RATE // 5
    u = np.arange(length) / RATE
    tail = (.45 * np.sin(2 * np.pi * 8000 * u) + .25 * np.sin(2 * np.pi * 10000 * u)).astype("f")
    burst[onset:onset + length] = np.column_stack((tail, tail))
    y = process(binary, 3, burst)
    pre = y[onset - RATE // 20:onset]
    assert np.max(np.abs(pre)) < 1e-4, float(np.max(np.abs(pre)))
    assert np.max(np.abs(np.diff(y[:, 0]))) < 2.0
    assert np.isfinite(y).all()
    print("PASS De-Harsh numerical safety (silence, full scale, HF noise, gated burst)")


def check_bypass(binary):
    rng = np.random.default_rng(23)
    signal = rng.normal(0, .2, (RATE * 3, 2)).astype("f")
    signal[1000] = .999
    y = process(binary, 0, signal)
    assert y.tobytes() == signal.tobytes()
    print("PASS De-Harsh OFF is byte-for-byte unchanged")


def check_effect_and_alignment(binary):
    x = harsh_fixture()
    results = {mode: process(binary, mode, x) for mode in (0, 1, 2, 3, 4)}
    assert results[0].tobytes() == x.tobytes()
    peak, upper, middle = {}, {}, {}
    for mode in (1, 2, 3, 4):
        y = results[mode]
        assert y.shape == x.shape and np.isfinite(y).all()
        peak[mode] = band_change(x, y, 7900, 8250)
        upper[mode] = band_change(x, y, 16_000, 20_000)
        middle[mode] = band_change(x, y, 150, 2200)
        assert middle[mode] > -.08, (mode, middle[mode])
    assert peak[1] < -.8 and peak[2] < -1.5 and peak[3] < -2.5, peak
    assert peak[4] < peak[3] < peak[2] < peak[1], peak
    assert upper[4] < upper[3] < upper[2] < upper[1] < -2.5, upper
    print("PASS peak reduction", {k: round(v, 2) for k, v in peak.items()})
    print("PASS rolloff monotonic", {k: round(v, 2) for k, v in upper.items()})
    print("PASS midrange energy", {k: round(v, 3) for k, v in middle.items()})

    for mode in (1, 2, 3, 4):
        for low, high, minimum, allowed_lag in [(200, 800, .999, 1), (200, 2000, .997, 1)]:
            if mode == 4:
                minimum -= .002 if high == 2000 else .001
            a = bandpass(x[RATE:5 * RATE, 0], low, high)
            b = bandpass(results[mode][RATE:5 * RATE, 0], low, high)
            correlation = float(np.corrcoef(a, b)[0, 1])
            cross = correlate(b, a, mode="full", method="fft")
            lag = int(np.argmax(cross) - (len(a) - 1))
            # A causal 2nd-order rolloff adds at most one sample of
            # group delay in the lower-midrange; the STFT frame offset is 0.
            assert correlation > minimum and abs(lag) <= allowed_lag, (mode, low, correlation, lag)
        assert results[mode].shape == x.shape
    print("PASS latency <= 1 sample (21 us) and midrange waveform correlation thresholds")


def check_stereo_link(binary):
    n = RATE * 4
    t = np.arange(n) / RATE
    base = (.04 * np.sin(2 * np.pi * 200 * t) + .04 * np.sin(2 * np.pi * 1000 * t)).astype("f")
    # Common, quiet pilot tones reveal which gain was applied to each side.
    # A strong 8 kHz peak is left-only and a strong 10 kHz peak is right-only.
    common = .012 * np.sin(2 * np.pi * 8000 * t + .1) + .012 * np.sin(2 * np.pi * 10000 * t + .2)
    left = base + common + .07 * np.sin(2 * np.pi * 8000 * t)
    right = base + common + .07 * np.sin(2 * np.pi * 10000 * t)
    x = np.column_stack((left, right)).astype("f") * np.float32(.7)
    y = process(binary, 3, x)
    reductions = {}
    for channel, frequency in [(0, (7900, 8250)), (1, (7900, 8250)),
                               (0, (9800, 10500)), (1, (9800, 10500))]:
        a = x[:, channel:channel + 1]
        b = y[:, channel:channel + 1]
        reductions[(channel, frequency[0])] = band_change(a, b, *frequency)
    assert reductions[(0, 7900)] < -2.0 and reductions[(1, 7900)] < -2.0, reductions
    assert reductions[(0, 9800)] < -2.0 and reductions[(1, 9800)] < -2.0, reductions
    # The other channel's peak sets the common gain at the same bin.
    assert abs(reductions[(0, 7900)] - reductions[(1, 7900)]) < .1, reductions
    assert abs(reductions[(0, 9800)] - reductions[(1, 9800)]) < .1, reductions
    print("PASS stereo-linked gain", {str(k): round(v, 2) for k, v in reductions.items()})


def check_speed(binary, tmp):
    source, output = tmp / "three-minutes.f32", tmp / "three-minutes-out.f32"
    rng = np.random.default_rng(314)
    with source.open("wb") as handle:
        for second in range(0, 180, 5):
            t = (np.arange(RATE * 5) + second * RATE) / RATE
            envelope = .55 + .35 * np.sin(2 * np.pi * .08 * t) ** 2
            left = (.035 * np.sin(2 * np.pi * 220 * t)
                    + .02 * np.sin(2 * np.pi * 8000 * t)
                    + .012 * np.sin(2 * np.pi * 10000 * t)
                    + rng.normal(0, .012, len(t))) * envelope
            right = (.033 * np.sin(2 * np.pi * 330 * t)
                     + .018 * np.sin(2 * np.pi * 8150 * t)
                     + .011 * np.sin(2 * np.pi * 12000 * t)
                     + rng.normal(0, .012, len(t))) * envelope
            handle.write(np.column_stack((left, right)).astype("<f4").tobytes())
    started = time.perf_counter()
    timed = subprocess.run(
        ["/usr/bin/time", "-l", str(binary), "3", str(source), str(output)],
        capture_output=True, text=True, check=True,
    )
    elapsed = time.perf_counter() - started
    match = re.search(r"(\d+)\s+maximum resident set size", timed.stderr)
    assert match, timed.stderr
    rss = int(match.group(1))
    assert source.stat().st_size == output.stat().st_size == 180 * RATE * 2 * 4
    samples = np.memmap(output, dtype="<f4", mode="r", shape=(180 * RATE, 2))
    assert np.isfinite(samples[::1000]).all()
    print(f"PERF De-Harsh 3:00 stereo: {elapsed:.2f} s wall, {rss / 1024 / 1024:.1f} MiB peak RSS "
          f"({180 / elapsed:.1f}x realtime)")


def main():
    with tempfile.TemporaryDirectory(prefix="chika-deharsh-") as directory:
        tmp = Path(directory)
        binary = compile_harness(tmp)
        check_bypass(binary)
        check_safety(binary)
        check_onset_guard(binary)
        check_rhythm_stability(binary)
        check_effect_and_alignment(binary)
        check_stereo_link(binary)
        check_noise_and_q(binary)
        check_asan_boundaries(tmp)
        check_speed(binary, tmp)
    print("PASS De-Harsh native contract suite")


if __name__ == "__main__":
    main()
