#pragma once
// Stage 4 "Apolloを欠けた高域に限定".
//
// Apollo is still executed by the caller.  b is the exact 48 kHz signal just
// before Apollo (including existing noise reduction), and a is Apollo's output
// for that same input.  The optional correction is
//
//     b + gate * w * H(a - b)
//
// where H is zero outside the missing 8-20 kHz sub-bands and the gate fades
// over +/-250 ms.  The correction is never applied to the whole track.
//
// Fixes after the first listening-free evaluation:
//   * activity is a normalised, per-channel windowed time-domain mean square
//     (L/R average) in dBFS, not an unnormalised FFT power sum;
//   * silent/quiet windows are excluded from both the baseline and the
//     correction, and are never re-included by joining runs;
//   * a deficit needs more than a low high/mid ratio: it also needs a change
//     in high-band tilt, a deep loss, sustained duration and a local contrast
//     against the surrounding active programme;
//   * L, R, Mid and Side narrow-band prominence is inspected for every
//     candidate.  The check is repeated with weight 0.5, and candidates that
//     still fail, or that do not improve the deficit, are returned to b;
//   * H is band-limited on both ends, so 7 kHz and 21 kHz are not modified.
//
// This stage intentionally has no track-number or fixed-time rules.

#include "RestoreSpectral.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <limits>
#include <optional>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

namespace chika {
namespace localizedApollo {

struct Candidate {
    SpectralRange range;
    bool accepted = false;
    std::string reason = "candidate";
    double weight = 0;
    double peakAtFullDb = 0;
    double peakAtHalfDb = 0;
    double improvementAtFullDb = 0;
    double improvementAtHalfDb = 0;
    double boundaryContrastDb = -120;
    int targetMask = 0; // bit 0: 8-12, bit 1: 12-14, bit 2: 14-20
};

struct Report {
    bool applied = false;
    bool inferenceExecuted = false;
    bool peakControl = false;
    std::string reason = "not-run";
    int windowCount = 0;
    int candidateWindowCount = 0;
    int selectedWindowCount = 0;
    int candidateRangeCount = 0;
    int selectedRangeCount = 0;
    int rejectedRangeCount = 0;
    int acceptedReducedRangeCount = 0;
    double baselineDb = 0;
    double maxDropDb = 0;
    double maxUsableDropTotalDb = 0;
    double maxUsableDropSlopeDb = 0;
    double maxUsableBandDropDb = 0;
    double maxUsableBandSpreadDb = 0;
    double candidateSeconds = 0;
    double mixedSeconds = 0;
    double influenceSeconds = 0;
    double changedSeconds = 0;
    double maxSampleDelta = 0;
    double maxDeltaRmsDb = -120;
    double mixWeight = 0;
    double narrowPeakIncreaseDb = 0;
    double remainingPeakIncreaseDb = 0;
    double activityFloorDb = -50.0;
    double fadeSeconds = 0.25;
    double transitionHz = 500.0;
    double outerTransitionHz = 200.0;
    int protectionIntervals = 0;
    double protectedSeconds = 0;
    std::vector<SpectralRange> ranges; // accepted ranges only
    std::vector<Candidate> candidates;
    std::string modelId = "apollo-orig.gguf";
    std::string modelVersion = "audio.cpp-0.9.8-mr3-acemusic";
    std::string modelSha256 = "41ee9eb6c5c265f126c1baaa3aca94d506dd604f4750f6da46d3cec00310df00";
};

namespace detail {

using namespace sideClarity::detail;

inline constexpr double kDefaultActivityFloorDb = -50.0;
inline constexpr int kWindowFrames = 47; // 0.5 s at 512 hop / 48 kHz
inline constexpr double kSlopeDropDb = 5.0;
inline constexpr double kTotalDropDb = 3.0;
inline constexpr double kBandDropDb = 6.0;
inline constexpr double kDeepTotalDropDb = 12.0;
inline constexpr double kDeepBandDropDb = 8.0;
inline constexpr double kBandIncludeDb = 5.0;
inline constexpr double kBoundaryContrastDb = 7.0;
inline constexpr double kPeakToleranceDb = 4.0;
inline constexpr double kMinimumImprovementDb = 0.5;
inline constexpr double kOuterTransitionHz = 200.0;

struct Metrics {
    bool usable = false;
    bool candidate = false;
    double total = -120;
    double a = -120; // 8-12 kHz
    double b = -120; // 12-14 kHz
    double c = -120; // 14-20 kHz
    double slope = -120; // 14-20 vs 8-12
    double dropTotal = 0;
    double dropA = 0;
    double dropB = 0;
    double dropC = 0;
    double dropSlope = 0;
};

inline double percentile(std::vector<double> values, double q) {
    if (values.empty()) return -120.0;
    std::sort(values.begin(), values.end());
    const double position = q * double(values.size() - 1);
    const size_t low = size_t(std::floor(position));
    const size_t high = std::min(values.size() - 1, low + 1);
    const double fraction = position - double(low);
    return values[low] * (1.0 - fraction) + values[high] * fraction;
}

inline double gateAtSample(
    long long sample,
    long long start,
    long long end,
    long long fade
) {
    if (sample < start - fade || sample >= end + fade) return 0;
    if (sample >= start && sample < end) return 1;
    if (sample < start) {
        const double u = double(sample - (start - fade)) / double(fade);
        return smoothStep(u);
    }
    const double u = 1.0 - double(sample - end) / double(fade);
    return smoothStep(u);
}

// Short-time protection for the final mix.  The 0.5 s activity windows used
// for detection are deliberately long; a 20 ms window catches short rests,
// fade tails and quiet material inside an otherwise active range.  One shared
// gate is applied to both channels, and the gate ramps down before a protected
// interval and back up after it so the boundary stays continuous.
inline std::vector<Interval> activityProtectionIntervals(
    const Audio& audio,
    size_t frames,
    double floorEnergy,
    const CancelCheck& cancel,
    const Progress& progress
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
        const double l = audio[size_t(2 * i)];
        const double r = audio[size_t(2 * i + 1)];
        energyL += l * l;
        energyR += r * r;
    }
    const double denominator = double(kProtectionWindow);
    for (size_t t = 0; t < frames; ++t) {
        if ((t & 65535u) == 0) {
            checkCancel(cancel);
            if (progress) progress(0.35 + 0.05 * double(t) / double(frames));
        }
        const double left = energyL / denominator;
        const double right = energyR / denominator;
        const double low = std::min(left, right);
        const double high = std::max(left, right);
        const bool unsafe = low < floorEnergy
            || (high > 0 && low < kProtectionRatio * high);
        if (unsafe)
            addInterval((long long)t - kProtectionHalf,
                        (long long)t + kProtectionHalf);

        const long long leaving = (long long)t - kProtectionHalf;
        if (leaving >= 0) {
            const double l = audio[size_t(2 * leaving)];
            const double r = audio[size_t(2 * leaving + 1)];
            energyL -= l * l;
            energyR -= r * r;
        }
        const long long entering = (long long)t + kProtectionHalf;
        if (entering < (long long)frames) {
            const double l = audio[size_t(2 * entering)];
            const double r = audio[size_t(2 * entering + 1)];
            energyL += l * l;
            energyR += r * r;
        }
        if (energyL < 0) energyL = 0;
        if (energyR < 0) energyR = 0;
    }
    return intervals;
}

inline double midBandPower(
    const double* lre,
    const double* lim,
    const double* rre,
    const double* rim,
    int lowHz,
    int highHz,
    const std::vector<double>* mask = nullptr
) {
    double power = 0;
    for (int k = 3; k <= kHalf; ++k) {
        const double hz = double(k) * double(kRate) / double(kFFT);
        if (hz < lowHz || hz >= highHz) continue;
        const double re = 0.5 * (lre[k] + rre[k]);
        const double im = 0.5 * (lim[k] + rim[k]);
        double p = re * re + im * im;
        if (mask) p *= (*mask)[size_t(k)] * (*mask)[size_t(k)];
        power += p;
    }
    return power;
}

inline double maskedPower(
    const double* lre,
    const double* lim,
    const double* rre,
    const double* rim,
    const double* hre,
    const double* him,
    const double* hreRight,
    const double* himRight,
    double weight,
    const std::vector<double>& mask
) {
    double power = 0;
    for (int k = 3; k <= kHalf; ++k) {
        if (mask[size_t(k)] <= 0) continue;
        const double re = 0.5 * (lre[k] + weight * hre[k]
                               + rre[k] + weight * hreRight[k]);
        const double im = 0.5 * (lim[k] + weight * him[k]
                               + rim[k] + weight * himRight[k]);
        power += (re * re + im * im) * mask[size_t(k)] * mask[size_t(k)];
    }
    return power;
}

inline double maximumRollingMean(
    const std::vector<double>& values,
    int window,
    int minimumActive
) {
    int active = 0;
    for (double value : values) if (std::isfinite(value)) ++active;
    if (active == 0) return 0;
    if (int(values.size()) < window) {
        double sum = 0;
        int count = 0;
        for (double value : values) if (std::isfinite(value)) {
            sum += value;
            ++count;
        }
        return count >= minimumActive ? sum / double(count) : 0;
    }
    double best = -std::numeric_limits<double>::infinity();
    for (size_t begin = 0; begin + size_t(window) <= values.size(); ++begin) {
        double sum = 0;
        int count = 0;
        for (int i = 0; i < window; ++i) {
            const double value = values[begin + size_t(i)];
            if (std::isfinite(value)) {
                sum += value;
                ++count;
            }
        }
        if (count >= minimumActive) best = std::max(best, sum / double(count));
    }
    if (!std::isfinite(best)) {
        double sum = 0;
        int count = 0;
        for (double value : values) if (std::isfinite(value)) {
            sum += value;
            ++count;
        }
        return count > 0 ? sum / double(count) : 0;
    }
    return best;
}

inline constexpr double kPeakMinHz = 8000.0;
inline constexpr double kPeakMaxHz = 20000.0;

inline double midMaskPower(
    const double* lre,
    const double* lim,
    const double* rre,
    const double* rim,
    const std::vector<double>& mask
) {
    double power = 0;
    for (int k = 3; k <= kHalf; ++k) {
        if (mask[size_t(k)] <= 0) continue;
        const double re = 0.5 * (lre[k] + rre[k]);
        const double im = 0.5 * (lim[k] + rim[k]);
        power += (re * re + im * im) * mask[size_t(k)] * mask[size_t(k)];
    }
    return power;
}

inline double orientationProminence(
    const double* lre,
    const double* lim,
    const double* rre,
    const double* rim,
    int orientation,
    std::vector<double>& scratch
) {
    scratch.clear();
    for (int k = 0; k <= kHalf; ++k) {
        const double hz = double(k) * double(kRate) / double(kFFT);
        if (hz < kPeakMinHz || hz > kPeakMaxHz) continue;
        double re = 0, im = 0;
        if (orientation == 0) {
            re = lre[k];
            im = lim[k];
        } else if (orientation == 1) {
            re = rre[k];
            im = rim[k];
        } else if (orientation == 2) {
            re = 0.5 * (lre[k] + rre[k]);
            im = 0.5 * (lim[k] + rim[k]);
        } else {
            re = 0.5 * (lre[k] - rre[k]);
            im = 0.5 * (lim[k] - rim[k]);
        }
        scratch.push_back(re * re + im * im);
    }
    if (scratch.empty()) return 0.0;
    const double maximum = *std::max_element(scratch.begin(), scratch.end());
    const double median = percentile(scratch, 0.5);
    if (median <= 1e-30 || maximum <= 0) return 0.0;
    return 10.0 * std::log10(maximum / median);
}

// Render one candidate's correction into a support-local float buffer.  The
// mask, overlap-add, shared fade and short-time protection are the same ones
// used by the final mix; this is reused for evaluation and for the final sum.
inline Audio renderUnitDelta(
    const Audio& a,
    const Audio& b,
    const std::vector<double>& mask,
    long long frames,
    long long cStart,
    long long cEnd,
    long long sStart,
    long long sEnd,
    long long fade,
    const std::vector<Interval>& protection,
    const std::array<double, kFFT>& window,
    FFT& fft,
    const CancelCheck& cancel = {}
) {
    const size_t length = size_t(std::max<long long>(0, sEnd - sStart));
    Audio delta(length * 2, 0.f);
    if (length == 0) return delta;
    constexpr size_t ringSize = 4096;
    constexpr size_t ringMask = ringSize - 1;
    std::vector<double> ringL(ringSize, 0.0), ringR(ringSize, 0.0);
    std::vector<double> re(kFFT), im(kFFT);
    long long nextFinalize = sStart;
    auto finalizeUntil = [&](long long limit) {
        limit = std::min(limit, sEnd);
        while (nextFinalize < limit) {
            const long long sample = nextFinalize++;
            const size_t slot = size_t(sample) & ringMask;
            const double rawL = ringL[slot];
            const double rawR = ringR[slot];
            ringL[slot] = 0.0;
            ringR[slot] = 0.0;
            const double gate = gateAtSample(sample, cStart, cEnd, fade)
                              * protectionGate(sample, protection);
            if (!(gate > 0)) continue;
            const double hL = rawL / kStftNorm;
            const double hR = rawR / kStftNorm;
            if (!std::isfinite(hL) || !std::isfinite(hR))
                throw std::runtime_error("高域の抽出結果に非有限値があります");
            const size_t base = size_t(sample - sStart) * 2;
            delta[base] = float(gate * hL);
            delta[base + 1] = float(gate * hR);
        }
    };
    long long firstFrame = floorDiv(sStart - kFFT + 1, kHop) * kHop;
    firstFrame = std::max<long long>(-3 * kHop, firstFrame);
    const long long endFrame = std::min<long long>(frames, sEnd);
    for (long long start = firstFrame; start < endFrame; start += kHop) {
        if (((start - firstFrame) / kHop) % 64 == 0) checkCancel(cancel);
        if (start + kFFT <= sStart) continue;
        for (int channel = 0; channel < 2; ++channel) {
            for (int j = 0; j < kFFT; ++j) {
                const long long index = start + j;
                double difference = 0;
                if (index >= 0 && index < frames) {
                    const size_t base = size_t(index) * 2;
                    difference = double(a[base + size_t(channel)])
                               - double(b[base + size_t(channel)]);
                }
                re[size_t(j)] = difference * window[size_t(j)];
                im[size_t(j)] = 0;
            }
            fft.forward(re.data(), im.data());
            for (int k = 0; k <= kHalf; ++k) {
                const double m = mask[size_t(k)];
                const int mirror = (k == 0 || k == kHalf) ? k : kFFT - k;
                re[size_t(k)] *= m;
                im[size_t(k)] *= m;
                if (mirror != k) {
                    re[size_t(mirror)] = re[size_t(k)];
                    im[size_t(mirror)] = -im[size_t(k)];
                }
            }
            fft.inverse(re.data(), im.data());
            std::vector<double>& ring = channel == 0 ? ringL : ringR;
            for (int j = 0; j < kFFT; ++j) {
                const long long index = start + j;
                if (index < 0 || index >= frames) continue;
                ring[size_t(index) & ringMask] += re[size_t(j)] / double(kFFT)
                                                 * window[size_t(j)];
            }
        }
        finalizeUntil(start + kHop);
    }
    finalizeUntil(sEnd);
    return delta;
}

template <typename OutputGetter>
inline double evaluatePeakIncrease(
    const Audio& b,
    long long frames,
    long long sStart,
    long long sEnd,
    OutputGetter output,
    const std::array<double, kFFT>& window,
    FFT& fft,
    const CancelCheck& cancel = {},
    double progressBase = 0,
    double progressSpan = 0,
    double progressTotal = 0
) {
    if (sEnd <= sStart) return 0;
    const long long totalFrames = 1 + (frames - kFFT) / kHop;
    const long long firstFrame = std::max<long long>(
        0, (long long)floorDiv(sStart - kFFT + 1, kHop) - kWindowFrames);
    const long long lastFrame = std::min<long long>(
        totalFrames - 1, (long long)floorDiv(sEnd, kHop) + kWindowFrames);
    if (firstFrame > lastFrame) return 0;
    std::vector<double> peaks(size_t(lastFrame - firstFrame + 1), 0.0);
    std::vector<double> bLre(kFFT), bLim(kFFT), bRre(kFFT), bRim(kFFT);
    std::vector<double> oLre(kFFT), oLim(kFFT), oRre(kFFT), oRim(kFFT);
    std::vector<double> scratch;
    scratch.reserve(size_t(kHalf + 1));
    for (long long f = firstFrame; f <= lastFrame; ++f) {
        if (((f - firstFrame) & 63) == 0) {
            checkCancel(cancel);
            if (progressSpan > 0 && progressTotal > 0) {
                // Progress is optional for these internal evaluations.
            }
        }
        const long long start = f * kHop;
        for (int j = 0; j < kFFT; ++j) {
            const long long index = start + j;
            const double w = window[size_t(j)];
            bLre[size_t(j)] = double(b[size_t(2 * index)]) * w;
            bLim[size_t(j)] = 0;
            bRre[size_t(j)] = double(b[size_t(2 * index + 1)]) * w;
            bRim[size_t(j)] = 0;
            oLre[size_t(j)] = output(index, 0) * w;
            oLim[size_t(j)] = 0;
            oRre[size_t(j)] = output(index, 1) * w;
            oRim[size_t(j)] = 0;
        }
        fft.forward(bLre.data(), bLim.data());
        fft.forward(bRre.data(), bRim.data());
        fft.forward(oLre.data(), oLim.data());
        fft.forward(oRre.data(), oRim.data());
        double maxIncrease = 0;
        for (int orientation = 0; orientation < 4; ++orientation) {
            const double bprom = orientationProminence(
                bLre.data(), bLim.data(), bRre.data(), bRim.data(),
                orientation, scratch);
            const double oprom = orientationProminence(
                oLre.data(), oLim.data(), oRre.data(), oRim.data(),
                orientation, scratch);
            maxIncrease = std::max(maxIncrease, oprom - bprom);
        }
        peaks[size_t(f - firstFrame)] = maxIncrease;
    }
    (void)progressBase;
    return maximumRollingMean(peaks, kWindowFrames, 16);
}

template <typename OutputGetter>
inline double evaluateImprovement(
    const Audio& b,
    const std::vector<unsigned char>& frameActive,
    long long frames,
    const std::vector<double>& mask,
    long long cStart,
    long long cEnd,
    OutputGetter output,
    const std::array<double, kFFT>& window,
    FFT& fft,
    const CancelCheck& cancel = {}
) {
    const long long totalFrames = 1 + (frames - kFFT) / kHop;
    const long long firstFrame = std::max<long long>(
        0, (long long)std::llround((double(cStart) - double(kHalf)) / double(kHop)));
    const long long lastFrame = std::min<long long>(
        totalFrames - 1,
        (long long)std::llround((double(cEnd) - double(kHalf)) / double(kHop)));
    if (firstFrame > lastFrame) return 0;
    std::vector<double> bLre(kFFT), bLim(kFFT), bRre(kFFT), bRim(kFFT);
    std::vector<double> oLre(kFFT), oLim(kFFT), oRre(kFFT), oRim(kFFT);
    double beforeTarget = 0, afterTarget = 0, beforeRef = 0, afterRef = 0;
    int activeFrames = 0;
    for (long long f = firstFrame; f <= lastFrame; ++f) {
        if ((f & 63) == 0) checkCancel(cancel);
        if (!frameActive[size_t(f)]) continue;
        const long long start = f * kHop;
        for (int j = 0; j < kFFT; ++j) {
            const long long index = start + j;
            const double w = window[size_t(j)];
            bLre[size_t(j)] = double(b[size_t(2 * index)]) * w;
            bLim[size_t(j)] = 0;
            bRre[size_t(j)] = double(b[size_t(2 * index + 1)]) * w;
            bRim[size_t(j)] = 0;
            oLre[size_t(j)] = output(index, 0) * w;
            oLim[size_t(j)] = 0;
            oRre[size_t(j)] = output(index, 1) * w;
            oRim[size_t(j)] = 0;
        }
        fft.forward(bLre.data(), bLim.data());
        fft.forward(bRre.data(), bRim.data());
        fft.forward(oLre.data(), oLim.data());
        fft.forward(oRre.data(), oRim.data());
        const double refBefore = midBandPower(
            bLre.data(), bLim.data(), bRre.data(), bRim.data(), 200, 4000);
        const double refAfter = midBandPower(
            oLre.data(), oLim.data(), oRre.data(), oRim.data(), 200, 4000);
        if (!(refBefore > 0) || !(refAfter > 0)) continue;
        beforeRef += refBefore;
        afterRef += refAfter;
        beforeTarget += midMaskPower(
            bLre.data(), bLim.data(), bRre.data(), bRim.data(), mask);
        afterTarget += midMaskPower(
            oLre.data(), oLim.data(), oRre.data(), oRim.data(), mask);
        ++activeFrames;
    }
    if (activeFrames == 0 || !(beforeRef > 0) || !(afterRef > 0)
        || !(beforeTarget > 0) || !(afterTarget > 0)) return 0.0;
    return 10.0 * std::log10(afterTarget / afterRef)
         - 10.0 * std::log10(beforeTarget / beforeRef);
}

inline std::vector<double> makeTargetMask(int bits) {
    std::vector<double> mask(size_t(kHalf + 1), 0.0);
    struct Span { bool on; double lo; double hi; };
    const std::array<Span, 3> spans{{
        {bool(bits & 1), 8000.0, 12000.0},
        {bool(bits & 2), 12000.0, 14000.0},
        {bool(bits & 4), 14000.0, 20000.0},
    }};
    for (int k = 0; k <= kHalf; ++k) {
        const double hz = double(k) * double(kRate) / double(kFFT);
        double value = 0;
        int i = 0;
        while (i < 3) {
            if (!spans[size_t(i)].on) { ++i; continue; }
            int j = i;
            while (j + 1 < 3 && spans[size_t(j + 1)].on) ++j;
            const double lo = spans[size_t(i)].lo;
            const double hi = spans[size_t(j)].hi;
            // Keep the outer 8 kHz and 20 kHz transitions inside the target
            // band.  The inner transitions stay centred and continuous, while
            // 7.9 kHz / 20.1 kHz cannot receive an out-of-band correction.
            const double lowEdge = lo <= 8000.0
                ? smoothStep((hz - lo) / kOuterTransitionHz)
                : smoothStep((hz - (lo - 250.0)) / 500.0);
            const double highEdge = hi >= 20000.0
                ? 1.0 - smoothStep((hz - (hi - kOuterTransitionHz)) / kOuterTransitionHz)
                : 1.0 - smoothStep((hz - (hi - 250.0)) / 500.0);
            value = std::max(value, lowEdge * highEdge);
            i = j + 1;
        }
        mask[size_t(k)] = clamp01(value);
    }
    return mask;
}

inline std::vector<std::string> targetBandNames(int bits) {
    std::vector<std::string> names;
    if (bits & 1) names.push_back("8-12");
    if (bits & 2) names.push_back("12-14");
    if (bits & 4) names.push_back("14-20");
    return names;
}

} // namespace detail

inline Report process(
    Audio& a,
    const Audio& b,
    bool enabled,
    bool inferenceExecuted,
    const CancelCheck& cancel = {},
    const Progress& progress = {},
    double activityFloorDb = detail::kDefaultActivityFloorDb
) {
    using namespace sideClarity::detail;
    using namespace detail;
    Report report;
    report.inferenceExecuted = inferenceExecuted;
    report.activityFloorDb = activityFloorDb;
    if (!enabled) {
        report.reason = "off";
        return report;
    }
    if (!inferenceExecuted) {
        report.reason = "inference-not-run";
        return report;
    }
    if (a.size() != b.size()) throw std::runtime_error("Apolloの比較音声の長さが一致しません");
    if (a.empty() || a.size() % 2 != 0) throw std::runtime_error("音声のステレオ形式が不正です");
    if (!isFiniteAudio(a) || !isFiniteAudio(b)) throw std::runtime_error("音声に非有限値があります");
    const long long frames = (long long)(a.size() / 2);
    if (frames < kFFT) {
        a = b;
        report.reason = "short";
        return report;
    }
    if (!(activityFloorDb > -140.0 && activityFloorDb < 0.0))
        throw std::runtime_error("Apollo限定の有音判定値が不正です");
    checkCancel(cancel);
    if (progress) progress(0.0);

    FFT fft;
    std::array<double, kFFT> window{};
    double windowEnergy = 0;
    for (int j = 0; j < kFFT; ++j) {
        window[size_t(j)] = 0.5 - 0.5 * std::cos(2.0 * kPi * double(j) / double(kFFT));
        windowEnergy += window[size_t(j)] * window[size_t(j)];
    }
    std::vector<double> re(kFFT), im(kFFT);
    const double activityPower = std::pow(10.0, activityFloorDb / 10.0);
    const int windowFrames = kWindowFrames;
    const long long totalFrames = 1 + (frames - kFFT) / kHop;
    const int windowCount = int(totalFrames / windowFrames);
    if (windowCount < 3) {
        a = b;
        report.reason = "short";
        return report;
    }
    std::vector<double> frameMid(size_t(totalFrames), 0);
    std::vector<double> frameA(size_t(totalFrames), 0);
    std::vector<double> frameB(size_t(totalFrames), 0);
    std::vector<double> frameC(size_t(totalFrames), 0);
    std::vector<double> frameTotal(size_t(totalFrames), 0);
    std::vector<unsigned char> frameActive(size_t(totalFrames), 0);
    for (long long f = 0; f < totalFrames; ++f) {
        if ((f & 127) == 0) {
            checkCancel(cancel);
            if (progress) progress(0.3 * double(f) / double(totalFrames));
        }
        const long long start = f * kHop;
        double energyL = 0, energyR = 0;
        for (int j = 0; j < kFFT; ++j) {
            const long long index = start + j;
            const double l = double(b[size_t(2 * index)]);
            const double r = double(b[size_t(2 * index + 1)]);
            const double w = window[size_t(j)];
            energyL += w * w * l * l;
            energyR += w * w * r * r;
            re[size_t(j)] = 0.5 * (l + r) * w;
            im[size_t(j)] = 0;
        }
        const double energy = 0.5 * (energyL + energyR) / windowEnergy;
        frameActive[size_t(f)] = std::isfinite(energy) && energy >= activityPower;
        fft.forward(re.data(), im.data());
        for (int k = 0; k <= kHalf; ++k) {
            const double hz = double(k) * double(kRate) / double(kFFT);
            const double power = re[size_t(k)] * re[size_t(k)]
                               + im[size_t(k)] * im[size_t(k)];
            if (hz >= 200.0 && hz < 4000.0) frameMid[size_t(f)] += power;
            if (hz >= 8000.0 && hz < 12000.0) frameA[size_t(f)] += power;
            if (hz >= 12000.0 && hz < 14000.0) frameB[size_t(f)] += power;
            if (hz >= 14000.0 && hz < 20000.0) frameC[size_t(f)] += power;
            if (hz >= 8000.0 && hz < 20000.0) frameTotal[size_t(f)] += power;
        }
    }
    std::vector<double> windowTotal(size_t(windowCount), -120);
    std::vector<double> windowA(size_t(windowCount), -120);
    std::vector<double> windowB(size_t(windowCount), -120);
    std::vector<double> windowC(size_t(windowCount), -120);
    std::vector<double> windowSlope(size_t(windowCount), -120);
    std::vector<unsigned char> usable(size_t(windowCount), 0);
    std::vector<double> usableTotal, usableA, usableB, usableC, usableSlope;
    for (int w = 0; w < windowCount; ++w) {
        const long long first = (long long)w * windowFrames;
        double mid = 0, aPower = 0, bPower = 0, cPower = 0, total = 0;
        int active = 0;
        for (int k = 0; k < windowFrames; ++k) {
            const long long f = first + k;
            if (!frameActive[size_t(f)]) continue;
            ++active;
            mid += frameMid[size_t(f)];
            aPower += frameA[size_t(f)];
            bPower += frameB[size_t(f)];
            cPower += frameC[size_t(f)];
            total += frameTotal[size_t(f)];
        }
        if (active < windowFrames / 3 || !(mid > 0)) continue;
        auto db = [](double numerator, double denominator) {
            if (!(denominator > 0)) return -120.0;
            if (!(numerator > 1e-30)) return -120.0;
            return 10.0 * std::log10(numerator / denominator);
        };
        windowTotal[size_t(w)] = db(total, mid);
        windowA[size_t(w)] = db(aPower, mid);
        windowB[size_t(w)] = db(bPower, mid);
        windowC[size_t(w)] = db(cPower, mid);
        windowSlope[size_t(w)] = db(cPower, aPower);
        usable[size_t(w)] = 1;
        usableTotal.push_back(windowTotal[size_t(w)]);
        usableA.push_back(windowA[size_t(w)]);
        usableB.push_back(windowB[size_t(w)]);
        usableC.push_back(windowC[size_t(w)]);
        usableSlope.push_back(windowSlope[size_t(w)]);
        ++report.windowCount;
    }
    if (usableTotal.size() < 3) {
        a = b;
        report.reason = "short";
        return report;
    }
    const double baseTotal = percentile(usableTotal, 0.75);
    const double baseA = percentile(usableA, 0.75);
    const double baseB = percentile(usableB, 0.75);
    const double baseC = percentile(usableC, 0.75);
    const double baseSlope = percentile(usableSlope, 0.75);
    report.baselineDb = baseTotal;
    if (baseTotal < -45.0) {
        a = b;
        report.reason = "no-baseline-high-band";
        return report;
    }
    std::vector<Metrics> metrics(static_cast<size_t>(windowCount));
    std::vector<unsigned char> candidateWindows(size_t(windowCount), 0);
    for (int w = 0; w < windowCount; ++w) {
        Metrics& m = metrics[size_t(w)];
        m.usable = usable[size_t(w)] != 0;
        m.total = windowTotal[size_t(w)];
        m.a = windowA[size_t(w)];
        m.b = windowB[size_t(w)];
        m.c = windowC[size_t(w)];
        m.slope = windowSlope[size_t(w)];
        if (!m.usable) continue;
        m.dropTotal = baseTotal - m.total;
        m.dropA = baseA - m.a;
        m.dropB = baseB - m.b;
        m.dropC = baseC - m.c;
        m.dropSlope = baseSlope - m.slope;
        report.maxUsableDropTotalDb = std::max(report.maxUsableDropTotalDb, m.dropTotal);
        report.maxUsableDropSlopeDb = std::max(report.maxUsableDropSlopeDb, m.dropSlope);
        report.maxUsableBandDropDb = std::max(report.maxUsableBandDropDb, m.dropA);
        report.maxUsableBandDropDb = std::max(report.maxUsableBandDropDb, m.dropB);
        report.maxUsableBandDropDb = std::max(report.maxUsableBandDropDb, m.dropC);
        report.maxUsableBandSpreadDb = std::max(report.maxUsableBandSpreadDb,
            std::max({m.dropA, m.dropB, m.dropC}) - std::min({m.dropA, m.dropB, m.dropC}));
        const double maxBand = std::max({m.dropA, m.dropB, m.dropC});
        const double minBand = std::min({m.dropA, m.dropB, m.dropC});
        // A broad gain-only change of the whole high band leaves all three
        // sub-band ratios equally shifted and is not treated as a missing
        // band.  A real band limit changes the shape across 8-12, 12-14 and
        // 14-20 kHz.  A cut below 8 kHz removes every high sub-band, which
        // makes the upper/lower slope fall to the floor and is caught by the
        // tilt test as well.
        const bool tilted = m.dropTotal >= kTotalDropDb
            && m.dropSlope >= kSlopeDropDb && maxBand >= kBandDropDb;
        const bool reshaped = m.dropTotal >= kTotalDropDb
            && maxBand >= kBandDropDb && (maxBand - minBand) >= 5.0;
        m.candidate = tilted || reshaped;
        if (m.candidate) {
            candidateWindows[size_t(w)] = 1;
            report.maxDropDb = std::max(report.maxDropDb, m.dropTotal);
            ++report.candidateWindowCount;
        }
    }

    // Build runs from actually contiguous candidate windows.  Short gaps are
    // not joined: two brief deficits separated by normal high-band material
    // must not pass the sustained-duration condition as one long range.
    struct Run { int first = 0; int last = 0; int selected = 0; };
    std::vector<Run> runs;
    for (int w = 0; w < windowCount; ) {
        if (!candidateWindows[size_t(w)]) { ++w; continue; }
        int last = w;
        while (last + 1 < windowCount && candidateWindows[size_t(last + 1)]) ++last;
        const int selected = last - w + 1;
        if (selected >= 3) runs.push_back({w, last, selected});
        w = last + 1;
    }
    if (runs.empty()) {
        a = b;
        report.reason = "no-sustained-high-band-drop";
        return report;
    }

    const long long fade = std::max<long long>(1, static_cast<long long>(std::llround(report.fadeSeconds * kRate)));
    std::vector<Candidate> candidates;
    std::vector<std::vector<double>> candidateMasks;
    candidates.reserve(runs.size());
    candidateMasks.reserve(runs.size());
    for (const Run& run : runs) {
        Candidate c;
        const long long firstFrame = (long long)run.first * windowFrames;
        const long long lastFrame = (long long)run.last * windowFrames + windowFrames - 1;
        c.range.firstBlock = int(firstFrame * kHop / (kFramesPerBlock * kHop));
        c.range.lastBlock = int(lastFrame * kHop / (kFramesPerBlock * kHop));
        long long start = firstFrame * kHop + kHalf;
        long long end = lastFrame * kHop + kHalf;
        start = std::max<long long>(0, start);
        end = std::min<long long>(frames, end);
        c.range.coreStartSeconds = double(start) / kRate;
        c.range.coreEndSeconds = double(end) / kRate;
        c.range.influenceStartSeconds = std::max(0.0, c.range.coreStartSeconds
                                                 - double(fade) / kRate);
        c.range.influenceEndSeconds = std::min(double(frames) / kRate,
                                               c.range.coreEndSeconds
                                               + double(fade) / kRate);
        // Choose the missing sub-bands from the mean drops over the run.
        double meanA = 0, meanB = 0, meanC = 0;
        int count = 0;
        for (int w = run.first; w <= run.last; ++w) {
            const Metrics& m = metrics[size_t(w)];
            if (!m.usable) continue;
            meanA += m.dropA;
            meanB += m.dropB;
            meanC += m.dropC;
            ++count;
        }
        if (count) { meanA /= count; meanB /= count; meanC /= count; }
        if (meanA >= kBandIncludeDb) c.targetMask |= 1;
        if (meanB >= kBandIncludeDb) c.targetMask |= 2;
        if (meanC >= kBandIncludeDb) c.targetMask |= 4;
        if (c.targetMask == 0) {
            if (meanA >= meanB && meanA >= meanC) c.targetMask = 1;
            else if (meanB >= meanA && meanB >= meanC) c.targetMask = 2;
            else c.targetMask = 4;
        }
        c.range.bands = targetBandNames(c.targetMask);

        // A local contrast against nearby active programme is required on at
        // least one side.  A gradual fades-in/out does not provide this.
        auto averageTotal = [&](int from, int to) {
            double sum = 0;
            int n = 0;
            for (int w = from; w <= to; ++w) {
                if (!usable[size_t(w)]) continue;
                sum += windowTotal[size_t(w)];
                ++n;
            }
            return n ? sum / n : -120.0;
        };
        int before = std::min(2, run.first);
        double contrast = -120;
        if (before > 0)
            contrast = std::max(contrast,
                averageTotal(run.first - before, run.first - 1)
                - averageTotal(run.first, std::min(run.last, run.first + 1)));
        int after = std::min(2, windowCount - 1 - run.last);
        if (after > 0)
            contrast = std::max(contrast,
                averageTotal(run.last + 1, run.last + after)
                - averageTotal(std::max(run.first, run.last - 1), run.last));
        c.boundaryContrastDb = contrast;
        bool context = contrast >= kBoundaryContrastDb;
        c.reason = context ? "inspection" : "no-active-context";
        candidates.push_back(c);
        candidateMasks.push_back(makeTargetMask(c.targetMask));
    }
    report.candidateRangeCount = int(candidates.size());
    for (const Candidate& c : candidates)
        report.candidateSeconds += c.range.coreEndSeconds - c.range.coreStartSeconds;

    const std::vector<Interval> protection =
        activityProtectionIntervals(b, frames, activityPower, cancel, progress);
    report.protectionIntervals = int(protection.size());
    for (const Interval& interval : protection)
        report.protectedSeconds += double(interval.end - interval.start) / double(kRate);

    // Evaluate the actual per-range candidate PCM (mask, overlap-add, shared
    // fade and protection) at full and half weight.  Peak prominence and
    // improvement are measured from that rendered candidate, not from the raw
    // Apollo difference.
    std::vector<Audio> candidateDeltas(candidates.size());
    std::vector<long long> candidateSupportStart(candidates.size(), 0);
    std::vector<long long> candidateSupportEnd(candidates.size(), 0);
    for (size_t ci = 0; ci < candidates.size(); ++ci) {
        Candidate& candidate = candidates[ci];
        if (candidate.reason == "no-active-context") continue;
        const std::vector<double>& mask = candidateMasks[ci];
        const long long cStart = std::llround(candidate.range.coreStartSeconds * kRate);
        const long long cEnd = std::llround(candidate.range.coreEndSeconds * kRate);
        const long long sStart = std::max<long long>(0, cStart - fade);
        const long long sEnd = std::min<long long>(frames, cEnd + fade);
        const int coreFirst = int(std::llround((double(cStart) - double(kHalf)) / double(kHop)));
        const int coreLast = int(std::llround((double(cEnd) - double(kHalf)) / double(kHop)));
        if (coreLast < coreFirst || sEnd <= sStart) {
            candidate.reason = "no-active-context";
            continue;
        }
        candidateSupportStart[ci] = sStart;
        candidateSupportEnd[ci] = sEnd;
        Audio delta = renderUnitDelta(
            a, b, mask, frames, cStart, cEnd, sStart, sEnd, fade, protection, window, fft, cancel);
        auto outputAt = [&](double weight) {
            return [&, weight](long long sample, int channel) -> double {
                if (sample < 0 || sample >= frames) return 0.0;
                const size_t base = size_t(sample) * 2;
                double value = double(b[base + size_t(channel)]);
                if (sample >= sStart && sample < sEnd) {
                    const size_t di = size_t(sample - sStart) * 2 + size_t(channel);
                    value += weight * double(delta[di]);
                }
                return value;
            };
        };
        candidate.peakAtFullDb = evaluatePeakIncrease(
            b, frames, sStart, sEnd, outputAt(1.0), window, fft, cancel);
        candidate.peakAtHalfDb = evaluatePeakIncrease(
            b, frames, sStart, sEnd, outputAt(0.5), window, fft, cancel);
        candidate.improvementAtFullDb = evaluateImprovement(
            b, frameActive, frames, mask, cStart, cEnd, outputAt(1.0), window, fft, cancel);
        candidate.improvementAtHalfDb = evaluateImprovement(
            b, frameActive, frames, mask, cStart, cEnd, outputAt(0.5), window, fft, cancel);
        report.narrowPeakIncreaseDb = std::max(report.narrowPeakIncreaseDb,
                                               candidate.peakAtFullDb);
        if (candidate.peakAtFullDb > kPeakToleranceDb) report.peakControl = true;
        if (candidate.peakAtFullDb <= kPeakToleranceDb
            && candidate.improvementAtFullDb >= kMinimumImprovementDb) {
            candidate.accepted = true;
            candidate.weight = 1.0;
            candidate.reason = "applied";
        } else if (candidate.peakAtHalfDb <= kPeakToleranceDb
                   && candidate.improvementAtHalfDb >= kMinimumImprovementDb) {
            candidate.accepted = true;
            candidate.weight = 0.5;
            candidate.reason = "applied-reduced-mix";
            report.peakControl = true;
        } else {
            candidate.accepted = false;
            candidate.weight = 0.0;
            if (candidate.peakAtFullDb > kPeakToleranceDb
                && candidate.peakAtHalfDb > kPeakToleranceDb)
                candidate.reason = "narrowband-peak";
            else
                candidate.reason = "no-deficit-improvement";
        }
        if (candidate.accepted) {
            candidateDeltas[ci] = std::move(delta);
        }
    }
    auto rebuildResult = [&]() {
        Audio result = b;
        for (size_t ci = 0; ci < candidates.size(); ++ci) {
            const Candidate& c = candidates[ci];
            if (!c.accepted) continue;
            const Audio& delta = candidateDeltas[ci];
            if (delta.empty()) continue;
            const long long sStart = candidateSupportStart[ci];
            const long long count = std::min<long long>(
                candidateSupportEnd[ci] - sStart, (long long)delta.size() / 2);
            for (long long i = 0; i < count; ++i) {
                const size_t base = size_t(sStart + i) * 2;
                result[base] = float(double(result[base])
                    + c.weight * double(delta[size_t(i) * 2]));
                result[base + 1] = float(double(result[base + 1])
                    + c.weight * double(delta[size_t(i) * 2 + 1]));
            }
        }
        return result;
    };
    auto combinedPeakAt = [&](const Audio& current, size_t ci) {
        auto get = [&](long long sample, int channel) -> double {
            if (sample < 0 || sample >= frames) return 0.0;
            return double(current[size_t(sample) * 2 + size_t(channel)]);
        };
        return evaluatePeakIncrease(
            b, frames, candidateSupportStart[ci], candidateSupportEnd[ci],
            get, window, fft, cancel);
    };
    Audio result = rebuildResult();
    auto computeCombinedPeaks = [&](const Audio& current) {
        std::vector<double> peaks(candidates.size(), 0.0);
        for (size_t ci = 0; ci < candidates.size(); ++ci) {
            if (!candidates[ci].accepted) continue;
            peaks[ci] = combinedPeakAt(current, ci);
        }
        return peaks;
    };
    std::vector<double> combinedPeaks = computeCombinedPeaks(result);
    auto combinedMax = [&](const std::vector<double>& peaks) {
        double value = 0;
        for (size_t ci = 0; ci < peaks.size(); ++ci)
            if (candidates[ci].accepted) value = std::max(value, peaks[ci]);
        return value;
    };
    double maxCombinedPeak = combinedMax(combinedPeaks);
    report.narrowPeakIncreaseDb = std::max(report.narrowPeakIncreaseDb, maxCombinedPeak);
    while (maxCombinedPeak > kPeakToleranceDb) {
        std::vector<size_t> violating;
        for (size_t ci = 0; ci < candidates.size(); ++ci)
            if (candidates[ci].accepted && combinedPeaks[ci] > kPeakToleranceDb)
                violating.push_back(ci);
        if (violating.empty()) break;
        std::vector<size_t> group;
        for (size_t ci = 0; ci < candidates.size(); ++ci) {
            if (!candidates[ci].accepted) continue;
            bool overlaps = false;
            for (size_t vi : violating) {
                if (ci == vi) { overlaps = true; break; }
                const long long aStart = candidateSupportStart[ci] - kFFT;
                const long long aEnd = candidateSupportEnd[ci] + kFFT;
                const long long bStart = candidateSupportStart[vi];
                const long long bEnd = candidateSupportEnd[vi];
                if (aStart < bEnd && bStart < aEnd) { overlaps = true; break; }
            }
            if (overlaps) group.push_back(ci);
        }
        if (group.empty()) {
            for (size_t ci = 0; ci < candidates.size(); ++ci)
                if (candidates[ci].accepted) group.push_back(ci);
        }
        bool downgraded = false;
        for (size_t ci : group) {
            Candidate& c = candidates[ci];
            if (c.weight > 0.5) {
                c.weight = 0.5;
                c.reason = "applied-reduced-mix";
                report.peakControl = true;
                downgraded = true;
            }
        }
        if (!downgraded) {
            size_t pick = group.front();
            double lowest = std::numeric_limits<double>::infinity();
            for (size_t ci : group) {
                const Candidate& c = candidates[ci];
                const double score = c.weight == 1.0
                    ? c.improvementAtFullDb : c.improvementAtHalfDb;
                if (score < lowest) { lowest = score; pick = ci; }
            }
            candidates[pick].accepted = false;
            candidates[pick].weight = 0.0;
            candidates[pick].reason = "narrowband-peak";
            report.peakControl = true;
        }
        result = rebuildResult();
        combinedPeaks = computeCombinedPeaks(result);
        maxCombinedPeak = combinedMax(combinedPeaks);
        report.narrowPeakIncreaseDb = std::max(report.narrowPeakIncreaseDb, maxCombinedPeak);
        bool anyAccepted = false;
        for (const Candidate& c : candidates) if (c.accepted) anyAccepted = true;
        if (!anyAccepted) break;
    }
    report.remainingPeakIncreaseDb = maxCombinedPeak;
    report.rejectedRangeCount = 0;
    report.selectedWindowCount = 0;
    report.acceptedReducedRangeCount = 0;
    report.mixedSeconds = 0;
    report.influenceSeconds = 0;
    report.mixWeight = 0;
    std::vector<SpectralRange> acceptedRanges;
    for (const Candidate& c : candidates) {
        if (!c.accepted) { ++report.rejectedRangeCount; continue; }
        acceptedRanges.push_back(c.range);
        if (c.weight < 1.0) ++report.acceptedReducedRangeCount;
        report.mixedSeconds += c.range.coreEndSeconds - c.range.coreStartSeconds;
        report.influenceSeconds += c.range.influenceEndSeconds - c.range.influenceStartSeconds;
        report.mixWeight = std::max(report.mixWeight, c.weight);
        const long long s = std::llround(c.range.coreStartSeconds * kRate);
        const long long e = std::llround(c.range.coreEndSeconds * kRate);
        for (int w = 0; w < windowCount; ++w) {
            const long long center = ((long long)w * windowFrames
                + windowFrames / 2) * kHop + kHalf;
            if (center >= s && center < e) ++report.selectedWindowCount;
        }
        if (c.weight < 1.0) report.peakControl = true;
    }
    report.selectedRangeCount = int(acceptedRanges.size());
    report.candidates = candidates;
    report.ranges = acceptedRanges;
    if (acceptedRanges.empty()) {
        a = b;
        bool anyPeak = false, anyImprove = false, anyContext = false;
        for (const Candidate& c : candidates) {
            if (c.reason == "no-active-context") anyContext = true;
            else if (c.reason == "narrowband-peak") anyPeak = true;
            else anyImprove = true;
        }
        report.reason = anyPeak ? "narrowband-peak"
            : anyImprove ? "no-deficit-improvement"
            : anyContext ? "no-active-context"
            : "no-sustained-high-band-drop";
        report.mixWeight = 0;
        report.mixedSeconds = 0;
        report.influenceSeconds = 0;
        report.changedSeconds = 0;
        report.ranges.clear();
        if (progress) progress(1.0);
        return report;
    }
    a.swap(result);
    long long changedSamples = 0;
    double maxSampleDelta = 0, deltaEnergy = 0, baseEnergy = 0;
    for (long long sample = 0; sample < frames; ++sample) {
        const size_t base = size_t(sample) * 2;
        const double dL = double(a[base]) - double(b[base]);
        const double dR = double(a[base + 1]) - double(b[base + 1]);
        if (dL != 0 || dR != 0) ++changedSamples;
        maxSampleDelta = std::max(maxSampleDelta, std::max(std::abs(dL), std::abs(dR)));
        deltaEnergy += dL * dL + dR * dR;
        baseEnergy += double(b[base]) * double(b[base])
                    + double(b[base + 1]) * double(b[base + 1]);
    }
    report.maxSampleDelta = maxSampleDelta;
    report.maxDeltaRmsDb = baseEnergy > 0 && deltaEnergy > 0
        ? 10.0 * std::log10(deltaEnergy / baseEnergy) : -120.0;
    if (changedSamples == 0) {
        a = b;
        for (Candidate& c : candidates) {
            c.accepted = false;
            c.weight = 0.0;
            c.reason = "no-change";
        }
        report.candidates = candidates;
        report.applied = false;
        report.reason = "no-change";
        report.acceptedReducedRangeCount = 0;
        report.remainingPeakIncreaseDb = 0;
        report.mixWeight = 0;
        report.mixedSeconds = 0;
        report.influenceSeconds = 0;
        report.changedSeconds = 0;
        report.ranges.clear();
        report.selectedRangeCount = 0;
        report.rejectedRangeCount = int(candidates.size());
    } else {
        report.applied = true;
        report.reason = report.acceptedReducedRangeCount > 0
            ? "applied-reduced-mix" : "applied";
        report.changedSeconds = double(changedSamples) / double(kRate);
    }
    if (progress) progress(1.0);
    return report;
}

} // namespace localizedApollo
} // namespace chika
