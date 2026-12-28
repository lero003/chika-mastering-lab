#pragma once
// Native Stage 2 "左右の滲みを抑える" processor.
//
// The detector mirrors analysis/hard-track-study/stage1/dsp.py:
//   * 48 kHz stereo, periodic Hann 2048, hop 512, blocks of 375 frames.
//   * A frame hits a band when its band power is at least -65 dBFS, Side/Mid
//     is at least -5 dB, and Side flatness is at least 0.36.
//   * A band is dense in a 4 s block when at least 188 of 375 frames hit.
//   * 2-4 kHz is detection-only.  A block is eligible when 2-4 kHz and at
//     least one of 4-8 or 8-12 kHz are dense.
//
// Only the eligible target bands receive a smooth 0..1 weight.  When both
// bands qualify, one continuous 4-12 kHz mask is used instead of a notch at
// 8 kHz.  The 500 Hz transitions remain inside the nominal bands, so weights
// are exactly zero below 4 kHz and at/above 12 kHz.
//
// Side is modified, never Mid:
//   M = (L + R) / 2, S = (L - R) / 2
//   L' = L + g * deltaS, R' = R - g * deltaS.
//
// The block-level 4 s energy check from the Python prototype was not enough
// for a channel that becomes silent halfway through a block.  A short-time
// channel-presence gate is therefore applied after time smoothing and after
// overlap-add.  It uses one shared coefficient for both channels, so Mid is
// still preserved exactly in exact arithmetic.  Silent or strongly imbalanced
// regions are faded before they begin (10 ms) and released after they end
// (100 ms), so the side delta cannot be added to a silent channel.
//
// The processing pass keeps only FFT arrays, a small overlap-add ring buffer,
// per-block decisions, and the protection intervals in memory.  There is no
// per-track spectrogram or test audio copy.

#include "DSP.hpp"
#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <functional>
#include <limits>
#include <stdexcept>
#include <string>
#include <vector>

namespace chika {
namespace sideClarity {

using CancelCheck = std::function<void()>;
using Progress = std::function<void(double)>;

struct Options {
    bool enabled = false;
};

struct BlockReport {
    int index = 0;
    int targetMask = 0; // 1 = 4-8 kHz, 2 = 8-12 kHz
    bool eligible = false;
    bool applied = false;
    std::array<int, 4> active{{0, 0, 0, 0}};
    std::array<int, 4> hits{{0, 0, 0, 0}};
    std::array<bool, 4> dense{{false, false, false, false}};
};

struct Range {
    int firstBlock = 0;
    int lastBlock = 0;
    double coreStartSeconds = 0;
    double coreEndSeconds = 0;
    double influenceStartSeconds = 0;
    double influenceEndSeconds = 0;
    bool target48 = false;
    bool target812 = false;
};

struct Report {
    bool applied = false;
    std::string reason = "not-run";
    int fullBlocks = 0;
    int eligibleBlocks = 0;
    int appliedBlocks = 0;
    double appliedSeconds = 0;
    double influenceSeconds = 0;
    double changedSeconds = 0;
    double changedStartSeconds = 0;
    double changedEndSeconds = 0;
    double maxWeight = 0;
    double observedMaxReductionDb = 0;
    double maxMidDelta = 0;
    int protectionIntervals = 0;
    double protectedSeconds = 0;
    std::vector<BlockReport> blocks;
    std::vector<Range> ranges;
    struct CombinedReport {
        bool valid = false;
        bool applied = false;
        double changedSeconds = 0;
        double changedStartSeconds = 0;
        double changedEndSeconds = 0;
        double influenceSeconds = 0;
        double maxMidDelta = 0;
        long long changedFrames = 0;
    } combined;
};

namespace detail {

constexpr int kRate = 48000;
constexpr int kFFT = 2048;
constexpr int kHop = 512;
constexpr int kHalf = kFFT / 2;
constexpr int kFramesPerBlock = 375;
constexpr int kBlockFrames = kFramesPerBlock * kHop; // 192000
constexpr int kWindow = 2048;
constexpr int kLog2FFT = 11;
constexpr int kSmoothedSamples = 4800; // 100 ms
constexpr int kBoxLeft = 2399;
constexpr int kBoxRight = 2400;
constexpr int kSmoothLeft = 4798;
constexpr int kSmoothRight = 4800;
constexpr int kSupportMargin = 12000; // 250 ms
constexpr double kMaxReductionDb = 1.5;
constexpr double kFlatness = 0.36;
constexpr double kActivityFloorValue = 3.1622776601683795e-7; // 10^(-65/10)
constexpr double kSideMidRatio = 0.31622776601683794; // 10^(-5/10)
constexpr double kStftNorm = 1.5;

// Per-frame protection gate.  A 20 ms window is centered on every input
// sample.  A region is protected when either channel's short-time energy is
// below -65 dBFS, or when the quieter channel has less than -12 dB of the
// louder channel's energy (an energy ratio of 0.0630957).
constexpr int kProtectionWindow = 960;
constexpr int kProtectionHalf = kProtectionWindow / 2;
constexpr double kProtectionFloorEnergy = 3.1622776601683795e-7; // -65 dBFS RMS
constexpr double kProtectionRatio = 0.06309573444801933; // 10^(-12/10) energy
constexpr int kProtectionFadeDown = 480;  // 10 ms before protected region
constexpr int kProtectionFadeUp = 4800;   // 100 ms after protected region
constexpr double kPi = 3.14159265358979323846;

struct FFT {
    FFTSetupD setup = nullptr;
    FFT() {
        setup = vDSP_create_fftsetupD(kLog2FFT, kFFTRadix2);
        if (!setup) throw std::bad_alloc();
    }
    FFT(const FFT&) = delete;
    FFT& operator=(const FFT&) = delete;
    ~FFT() {
        if (setup) vDSP_destroy_fftsetupD(setup);
    }
    void forward(double* re, double* im) {
        DSPDoubleSplitComplex z{re, im};
        vDSP_fft_zipD(setup, &z, 1, kLog2FFT, FFT_FORWARD);
    }
    void inverse(double* re, double* im) {
        DSPDoubleSplitComplex z{re, im};
        vDSP_fft_zipD(setup, &z, 1, kLog2FFT, FFT_INVERSE);
    }
};

inline void checkCancel(const CancelCheck& cancel) {
    if (cancel) cancel();
}

inline double clamp01(double value) {
    return std::max(0.0, std::min(1.0, value));
}

inline double smoothStep(double value) {
    value = clamp01(value);
    return 0.5 - 0.5 * std::cos(kPi * value);
}

struct BandSpan {
    int lo = 0;
    int hi = 0; // exclusive
};

inline BandSpan bandSpan(double loHz, double hiHz) {
    const double lo = loHz * double(kFFT) / double(kRate);
    const double hi = hiHz * double(kFFT) / double(kRate);
    BandSpan span;
    span.lo = int(std::ceil(lo));
    span.hi = int(std::ceil(hi));
    if (span.hi <= span.lo) span.hi = span.lo + 1;
    return span;
}

inline int floorDiv(long long value, int divisor) {
    long long q = value / divisor;
    long long r = value % divisor;
    if (r != 0 && value < 0) --q;
    return int(q);
}

// The exact impulse response of two scipy.ndimage.uniform_filter1d passes
// (size 4800, origin 0, constant zero boundaries).  Each pass covers
// [i - 2399, i + 2400].  The double pass has support [-4798, +4800].
struct SmoothingKernel {
    std::vector<double> weight;
    std::vector<double> prefix;
    SmoothingKernel() {
        constexpr int length = 20000;
        constexpr int center = 8000;
        std::vector<double> a(length, 0), b(length, 0), sum(length + 1, 0);
        a[center] = 1.0;
        for (int pass = 0; pass < 2; ++pass) {
            sum[0] = 0;
            for (int i = 0; i < length; ++i) sum[i + 1] = sum[i] + a[i];
            for (int i = 0; i < length; ++i) {
                int lo = std::max(0, i - kBoxLeft);
                int hi = std::min(length - 1, i + kBoxRight);
                b[i] = (sum[hi + 1] - sum[lo]) / double(kSmoothedSamples);
            }
            a.swap(b);
        }
        weight.resize(kSmoothLeft + kSmoothRight + 1);
        prefix.resize(weight.size() + 1, 0);
        for (int d = -kSmoothLeft; d <= kSmoothRight; ++d)
            weight[size_t(d + kSmoothLeft)] = a[size_t(center + d)];
        for (size_t i = 0; i < weight.size(); ++i)
            prefix[i + 1] = prefix[i] + weight[i];
    }
};

inline const SmoothingKernel& smoothingKernel() {
    static const SmoothingKernel kernel;
    return kernel;
}

// Smoothed 0/1 target for one target bit at time `center`.  Raw is one only
// inside eligible full blocks whose target mask contains `bit`, zero outside.
inline double smoothTargetAt(
    long long center,
    unsigned char bit,
    const std::vector<unsigned char>& masks,
    int fullBlocks
) {
    if (fullBlocks <= 0) return 0;
    const SmoothingKernel& kernel = smoothingKernel();
    const long long low = center - kSmoothLeft;
    const long long high = center + kSmoothRight;
    const int firstBlock = std::max(0, floorDiv(low, kBlockFrames));
    const int lastBlock = std::min(fullBlocks - 1, floorDiv(high, kBlockFrames));
    double total = 0;
    for (int b = firstBlock; b <= lastBlock; ++b) {
        if (!(masks[b] & bit)) continue;
        const long long blockStart = (long long)b * kBlockFrames;
        const long long blockEnd = std::min(blockStart + kBlockFrames,
                                            (long long)fullBlocks * kBlockFrames) - 1;
        const long long lo = std::max(low, blockStart);
        const long long hi = std::min(high, blockEnd);
        if (lo > hi) continue;
        const int indexLo = int(lo - center + kSmoothLeft);
        const int indexHi = int(hi - center + kSmoothLeft);
        total += kernel.prefix[size_t(indexHi + 1)] - kernel.prefix[size_t(indexLo)];
    }
    return clamp01(total);
}

struct Run {
    int firstBlock = 0;
    int lastBlock = 0;
    long long coreStart = 0;
    long long coreEnd = 0;
    long long supportStart = 0;
    long long supportEnd = 0;
};

inline double supportAt(long long center, const Run& run) {
    if (center < run.supportStart || center >= run.supportEnd) return 0;
    if (center >= run.coreStart && center < run.coreEnd) return 1;
    if (center < run.coreStart) {
        const long long length = run.coreStart - run.supportStart;
        if (length <= 0) return 0;
        const double u = (double(center) - double(run.supportStart) + 0.5) / double(length);
        return smoothStep(u);
    }
    const long long length = run.supportEnd - run.coreEnd;
    if (length <= 0) return 0;
    const double u = 1.0 - (double(center) - double(run.coreEnd) + 0.5) / double(length);
    return smoothStep(u);
}

struct Interval {
    long long start = 0;
    long long end = 0;
};

inline std::vector<Interval> protectionIntervals(
    const Audio& audio,
    size_t frames,
    const CancelCheck& cancel,
    const std::function<void(double)>& progress
) {
    std::vector<Interval> intervals;
    if (frames == 0) return intervals;
    auto addInterval = [&](long long start, long long end) {
        start = std::max<long long>(0, start);
        end = std::min<long long>((long long)frames, end);
        if (start >= end) return;
        if (!intervals.empty() && start <= intervals.back().end) {
            intervals.back().end = std::max(intervals.back().end, end);
        } else {
            intervals.push_back({start, end});
        }
    };
    double energyL = 0, energyR = 0;
    const int initial = int(std::min<size_t>(kProtectionHalf, frames));
    for (int i = 0; i < initial; ++i) {
        const double l = audio[size_t(2 * i)], r = audio[size_t(2 * i + 1)];
        energyL += l * l;
        energyR += r * r;
    }
    const double denominator = double(kProtectionWindow);
    const double floorEnergy = kProtectionFloorEnergy;
    const double ratio = kProtectionRatio;
    for (size_t t = 0; t < frames; ++t) {
        if ((t & 65535u) == 0) {
            checkCancel(cancel);
            if (progress) progress(0.4 + 0.08 * double(t) / double(frames));
        }
        const double left = energyL / denominator;
        const double right = energyR / denominator;
        const double low = std::min(left, right);
        const double high = std::max(left, right);
        const bool unsafe = low < floorEnergy || (high > 0 && low < ratio * high);
        if (unsafe)
            addInterval((long long)t - kProtectionHalf, (long long)t + kProtectionHalf);

        const long long leaving = (long long)t - kProtectionHalf;
        if (leaving >= 0) {
            const double l = audio[size_t(2 * leaving)], r = audio[size_t(2 * leaving + 1)];
            energyL -= l * l;
            energyR -= r * r;
        }
        const long long entering = (long long)t + kProtectionHalf;
        if (entering < (long long)frames) {
            const double l = audio[size_t(2 * entering)], r = audio[size_t(2 * entering + 1)];
            energyL += l * l;
            energyR += r * r;
        }
        // Guard against tiny negative sums from repeated double subtraction.
        if (energyL < 0) energyL = 0;
        if (energyR < 0) energyR = 0;
    }
    return intervals;
}

inline double protectionGate(
    long long sample,
    const std::vector<Interval>& intervals
) {
    if (intervals.empty()) return 1;
    auto it = std::upper_bound(
        intervals.begin(), intervals.end(), sample,
        [](long long value, const Interval& interval) { return value < interval.start; }
    );
    double gate = 1;
    if (it != intervals.begin()) {
        const Interval& previous = *(it - 1);
        if (sample < previous.end) return 0;
        if (sample < previous.end + kProtectionFadeUp) {
            const double u = double(sample - previous.end) / double(kProtectionFadeUp);
            gate = std::min(gate, 0.5 - 0.5 * std::cos(kPi * clamp01(u)));
        }
    }
    if (it != intervals.end()) {
        const Interval& next = *it;
        if (sample >= next.start) return 0;
        if (sample > next.start - kProtectionFadeDown) {
            const double u = double(sample - (next.start - kProtectionFadeDown))
                           / double(kProtectionFadeDown);
            gate = std::min(gate, 0.5 + 0.5 * std::cos(kPi * clamp01(u)));
        }
    }
    return clamp01(gate);
}

inline bool isFiniteAudio(const Audio& audio) {
    for (float value : audio)
        if (!std::isfinite(value)) return false;
    return true;
}

} // namespace detail

// Processes `audio` in place.  When no block qualifies, or when protection
// suppresses every would-be modification, `audio` is not touched at all.
inline Report process(
    Audio& audio,
    const Options& options,
    const CancelCheck& cancel = {},
    const Progress& progress = {}
) {
    using namespace detail;
    Report report;
    if (!options.enabled) {
        report.reason = "off";
        return report;
    }
    if (audio.size() % 2 != 0) throw std::runtime_error("音声のステレオ形式が不正です");
    const size_t frames = audio.size() / 2;
    if (frames == 0) {
        report.reason = "empty";
        return report;
    }
    if (!isFiniteAudio(audio)) throw std::runtime_error("音声に非有限値があります");
    const size_t totalFrames = frames >= size_t(kFFT) ? 1 + (frames - kFFT) / kHop : 0;
    const int fullBlocks = int(totalFrames / kFramesPerBlock);
    report.fullBlocks = fullBlocks;
    if (fullBlocks == 0) {
        report.reason = "no-full-block";
        return report;
    }
    checkCancel(cancel);
    if (progress) progress(0.0);

    FFT fft;
    std::array<double, kFFT> window{};
    double windowEnergy = 0;
    for (int j = 0; j < kFFT; ++j) {
        window[size_t(j)] = 0.5 - 0.5 * std::cos(2.0 * kPi * double(j) / double(kFFT));
        windowEnergy += window[size_t(j)] * window[size_t(j)];
    }
    const std::array<BandSpan, 4> spans{{
        bandSpan(2000, 4000),
        bandSpan(4000, 8000),
        bandSpan(8000, 12000),
        bandSpan(12000, 16000),
    }};

    std::vector<double> lRe(kFFT), lIm(kFFT), rRe(kFFT), rIm(kFFT);
    std::vector<unsigned char> masks(size_t(fullBlocks), 0);
    report.blocks.reserve(size_t(fullBlocks));
    std::array<int, 4> active{};
    std::array<int, 4> hits{};
    active.fill(0);
    hits.fill(0);

    const size_t detectionFrames = size_t(fullBlocks) * kFramesPerBlock;
    size_t nextProgressFrame = 0;
    for (size_t f = 0; f < detectionFrames; ++f) {
        if ((f & 31u) == 0) {
            checkCancel(cancel);
            if (progress && f >= nextProgressFrame) {
                progress(0.4 * double(f) / double(detectionFrames));
                nextProgressFrame = f + std::max<size_t>(1, detectionFrames / 24);
            }
        }
        const size_t start = f * size_t(kHop);
        for (int j = 0; j < kFFT; ++j) {
            const size_t index = start + size_t(j);
            const double w = window[size_t(j)];
            lRe[size_t(j)] = double(audio[2 * index]) * w;
            lIm[size_t(j)] = 0;
            rRe[size_t(j)] = double(audio[2 * index + 1]) * w;
            rIm[size_t(j)] = 0;
        }
        fft.forward(lRe.data(), lIm.data());
        fft.forward(rRe.data(), rIm.data());
        for (int band = 0; band < 4; ++band) {
            const BandSpan span = spans[size_t(band)];
            double midPower = 0, sidePower = 0, logSide = 0;
            for (int k = span.lo; k < span.hi; ++k) {
                const double mr = 0.5 * (lRe[size_t(k)] + rRe[size_t(k)]);
                const double mi = 0.5 * (lIm[size_t(k)] + rIm[size_t(k)]);
                const double sr = 0.5 * (lRe[size_t(k)] - rRe[size_t(k)]);
                const double si = 0.5 * (lIm[size_t(k)] - rIm[size_t(k)]);
                const double mp = mr * mr + mi * mi;
                const double sp = sr * sr + si * si;
                midPower += mp;
                sidePower += sp;
                logSide += std::log(std::max(sp, 1e-24));
            }
            const int bins = std::max(1, span.hi - span.lo);
            const double total = 2.0 * (sidePower + midPower)
                               / (double(kFFT) * windowEnergy);
            const bool isActive = total >= kActivityFloorValue;
            const double meanSide = sidePower / double(bins);
            const double flatness = meanSide > 0
                ? std::exp(logSide / double(bins)) / meanSide
                : 0;
            if (isActive) {
                active[size_t(band)]++;
                if (sidePower >= midPower * kSideMidRatio && flatness >= kFlatness)
                    hits[size_t(band)]++;
            }
        }
        if ((f + 1) % kFramesPerBlock == 0) {
            BlockReport block;
            block.index = int(f / kFramesPerBlock);
            block.active = active;
            block.hits = hits;
            for (int band = 0; band < 4; ++band) {
                block.dense[size_t(band)] = hits[size_t(band)] * 2 >= kFramesPerBlock;
            }
            block.eligible = block.dense[0] && (block.dense[1] || block.dense[2]);
            if (block.eligible) {
                block.targetMask = (block.dense[1] ? 1 : 0) | (block.dense[2] ? 2 : 0);
                masks[size_t(block.index)] = (unsigned char)block.targetMask;
                report.eligibleBlocks++;
            }
            report.blocks.push_back(block);
            active.fill(0);
            hits.fill(0);
        }
    }
    if (report.eligibleBlocks == 0) {
        report.reason = "no-multiband-block";
        if (progress) progress(1.0);
        return report;
    }
    checkCancel(cancel);
    if (progress) progress(0.4);

    const std::vector<Interval> protection = protectionIntervals(audio, frames, cancel, progress);
    report.protectionIntervals = int(protection.size());
    for (const Interval& interval : protection)
        report.protectedSeconds += double(interval.end - interval.start) / double(kRate);
    if (progress) progress(0.5);

    std::vector<Run> runs;
    for (int block = 0; block < fullBlocks; ++block) {
        if (!masks[size_t(block)]) continue;
        int last = block;
        while (last + 1 < fullBlocks && masks[size_t(last + 1)]) ++last;
        Run run;
        run.firstBlock = block;
        run.lastBlock = last;
        run.coreStart = (long long)block * kBlockFrames;
        run.coreEnd = (long long)(last + 1) * kBlockFrames;
        run.supportStart = std::max<long long>(0, run.coreStart - kSupportMargin);
        run.supportEnd = std::min<long long>((long long)frames, run.coreEnd + kSupportMargin);
        runs.push_back(run);
        block = last;
    }

    std::vector<bool> appliedBlocks(size_t(fullBlocks), false);
    long long firstChanged = std::numeric_limits<long long>::max();
    long long lastChanged = -1;
    size_t changedCount = 0;
    double maxMidDelta = 0;
    double maxWeight = 0;
    const double gainReduction = std::pow(10.0, -kMaxReductionDb / 20.0);
    std::vector<double> frameRe(kFFT), frameIm(kFFT);
    constexpr size_t ringSize = 4096;
    constexpr size_t ringMask = ringSize - 1;

    for (const Run& run : runs) {
        checkCancel(cancel);
        const long long firstPotential = run.coreStart - kSmoothLeft;
        const long long lastPotential = run.coreEnd + kSmoothRight;
        long long firstCenter = (std::max<long long>(0, firstPotential) / kHop) * kHop;
        long long lastCenter = std::min<long long>((long long)frames - 1, lastPotential + kHop);
        lastCenter = (lastCenter / kHop) * kHop;
        if (firstCenter > lastCenter) continue;

        std::vector<double> ring(ringSize, 0.0);
        long long nextFinalize = std::max<long long>(0, firstCenter - kHalf);
        const long long maxFinalize = std::min<long long>((long long)frames, lastCenter + kHalf);
        auto finalizeUntil = [&](long long limit) {
            limit = std::min(limit, maxFinalize);
            while (nextFinalize < limit) {
                const long long sample = nextFinalize++;
                const size_t slot = size_t(sample) & ringMask;
                const double rawDelta = ring[slot];
                ring[slot] = 0.0;
                if (rawDelta == 0.0 || sample < run.supportStart || sample >= run.supportEnd)
                    continue;
                const double delta = rawDelta / kStftNorm;
                const double gate = protectionGate(sample, protection);
                if (gate <= 0.0) continue;
                const double adjustment = delta * gate;
                const size_t base = size_t(sample) * 2;
                const float oldL = audio[base], oldR = audio[base + 1];
                const float newL = float(double(oldL) + adjustment);
                const float newR = float(double(oldR) - adjustment);
                if (newL == oldL && newR == oldR) continue;
                audio[base] = newL;
                audio[base + 1] = newR;
                ++changedCount;
                firstChanged = std::min(firstChanged, sample);
                lastChanged = std::max(lastChanged, sample);
                const double beforeMid = 0.5 * (double(oldL) + double(oldR));
                const double afterMid = 0.5 * (double(newL) + double(newR));
                maxMidDelta = std::max(maxMidDelta, std::abs(afterMid - beforeMid));
                const int block = int(sample / kBlockFrames);
                if (block >= 0 && block < fullBlocks && masks[size_t(block)])
                    appliedBlocks[size_t(block)] = true;
            }
        };

        for (long long center = firstCenter; center <= lastCenter; center += kHop) {
            if ((center / kHop) % 32 == 0) checkCancel(cancel);
            const double support = supportAt(center, run);
            double time48 = 0, time812 = 0;
            if (support > 0) {
                time48 = clamp01(smoothTargetAt(center, 1, masks, fullBlocks) * support);
                time812 = clamp01(smoothTargetAt(center, 2, masks, fullBlocks) * support);
                if (time48 < 1e-7) time48 = 0;
                if (time812 < 1e-7) time812 = 0;
            }
            if (time48 > 0 || time812 > 0) {
                const long long start = center - kHalf;
                for (int j = 0; j < kFFT; ++j) {
                    const long long index = start + j;
                    double side = 0;
                    if (index >= 0 && index < (long long)frames)
                        side = 0.5 * (double(audio[size_t(2 * index)])
                                    - double(audio[size_t(2 * index + 1)]));
                    frameRe[size_t(j)] = side * window[size_t(j)];
                    frameIm[size_t(j)] = 0;
                }
                fft.forward(frameRe.data(), frameIm.data());
                const double common = std::min(time48, time812);
                for (int k = 0; k <= kHalf; ++k) {
                    const double f = double(k) * double(kRate) / double(kFFT);
                    const double low = smoothStep((f - 4000.0) / 500.0);
                    const double high48 = 1.0 - smoothStep((f - 7500.0) / 500.0);
                    const double low812 = smoothStep((f - 8000.0) / 500.0);
                    const double high812 = 1.0 - smoothStep((f - 11500.0) / 500.0);
                    const double both = low * high812;
                    const double only48 = low * high48;
                    const double only812 = low812 * high812;
                    const double weight = std::min(1.0, common * both
                        + (time48 - common) * only48
                        + (time812 - common) * only812);
                    maxWeight = std::max(maxWeight, weight);
                    const double gain = std::pow(gainReduction, weight) - 1.0;
                    const int mirror = (k == 0 || k == kHalf) ? k : kFFT - k;
                    frameRe[size_t(k)] *= gain;
                    frameIm[size_t(k)] *= gain;
                    if (mirror != k) {
                        // The input is real, so the mirrored bin is the conjugate
                        // and has the same real gain.
                        frameRe[size_t(mirror)] = frameRe[size_t(k)];
                        frameIm[size_t(mirror)] = -frameIm[size_t(k)];
                    }
                }
                fft.inverse(frameRe.data(), frameIm.data());
                for (int j = 0; j < kFFT; ++j) {
                    const long long index = start + j;
                    if (index < 0 || index >= (long long)frames) continue;
                    ring[size_t(index) & ringMask] += frameRe[size_t(j)] / double(kFFT)
                                                    * window[size_t(j)];
                }
            }
            finalizeUntil(center - kHalf + kHop); // all samples whose last covering center is < center + hop
        }
        finalizeUntil(maxFinalize);
    }

    if (changedCount == 0) {
        report.reason = "protected";
        if (progress) progress(1.0);
        return report;
    }
    report.applied = true;
    report.reason = "applied";
    report.maxWeight = maxWeight;
    report.observedMaxReductionDb = maxWeight > 0
        ? -20.0 * std::log10(std::pow(gainReduction, maxWeight)) : 0;
    report.maxMidDelta = maxMidDelta;
    report.changedSeconds = double(changedCount) / double(kRate);
    report.changedStartSeconds = double(firstChanged) / double(kRate);
    report.changedEndSeconds = double(lastChanged + 1) / double(kRate);
    int appliedBlockCount = 0;
    for (bool applied : appliedBlocks) if (applied) ++appliedBlockCount;
    for (int block = 0; block < fullBlocks; ++block)
        report.blocks[size_t(block)].applied = appliedBlocks[size_t(block)];
    for (int block = 0; block < fullBlocks; ++block) {
        if (!appliedBlocks[size_t(block)]) continue;
        int last = block;
        while (last + 1 < fullBlocks && appliedBlocks[size_t(last + 1)]) ++last;
        Range range;
        range.firstBlock = block;
        range.lastBlock = last;
        range.coreStartSeconds = double(block) * kBlockFrames / kRate;
        range.coreEndSeconds = double(last + 1) * kBlockFrames / kRate;
        range.influenceStartSeconds = std::max(0.0, range.coreStartSeconds - 0.25);
        range.influenceEndSeconds = std::min(double(frames) / kRate, range.coreEndSeconds + 0.25);
        for (int b = block; b <= last; ++b) {
            if (masks[size_t(b)] & 1) range.target48 = true;
            if (masks[size_t(b)] & 2) range.target812 = true;
        }
        report.influenceSeconds += range.influenceEndSeconds - range.influenceStartSeconds;
        report.ranges.push_back(range);
        block = last;
    }
    report.appliedBlocks = appliedBlockCount;
    report.appliedSeconds = double(appliedBlockCount) * double(kBlockFrames) / double(kRate);
    if (progress) progress(1.0);
    return report;
}

} // namespace sideClarity
} // namespace chika
