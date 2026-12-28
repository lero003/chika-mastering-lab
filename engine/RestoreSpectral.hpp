#pragma once
// Additional Stage 3 spectral options.
//
// Both processors reuse the Stage 2 analysis grid and protection semantics:
// periodic Hann 2048 / hop 512, 4 s blocks, Side-only changes, a 20 ms
// one-sided-energy gate, and a 250 ms support margin.  The shared helpers are
// deliberately used from SideClarity.hpp so all three Side processors measure
// time and protection in exactly the same way.

#include "SideClarity.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <stdexcept>
#include <string>
#include <vector>

namespace chika {

using CancelCheck = sideClarity::CancelCheck;
using Progress = sideClarity::Progress;

struct SpectralBlock {
    int index = 0;
    bool eligible = false;
    bool applied = false;
    int active = 0;
    int hits = 0;
};

struct SpectralRange {
    int firstBlock = 0;
    int lastBlock = 0;
    double coreStartSeconds = 0;
    double coreEndSeconds = 0;
    double influenceStartSeconds = 0;
    double influenceEndSeconds = 0;
    std::vector<std::string> bands;
};

struct SpectralReport {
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
    std::vector<SpectralBlock> blocks;
    std::vector<SpectralRange> ranges;
    std::vector<std::string> bands;
    sideClarity::Report::CombinedReport combined;
};

namespace spectral {

using namespace sideClarity::detail;

inline SpectralReport baseReport(
    const Audio& audio,
    size_t frames,
    Audio&,
    bool enabled
) {
    SpectralReport report;
    if (!enabled) {
        report.reason = "off";
        return report;
    }
    if (frames == 0) {
        report.reason = "empty";
        return report;
    }
    if (!isFiniteAudio(audio)) throw std::runtime_error("音声に非有限値があります");
    const size_t totalFrames = frames >= size_t(kFFT) ? 1 + (frames - kFFT) / kHop : 0;
    report.fullBlocks = int(totalFrames / kFramesPerBlock);
    if (report.fullBlocks == 0) report.reason = "no-full-block";
    return report;
}

inline void applySideMask(
    Audio& audio,
    const std::vector<unsigned char>& masks,
    const SpectralReport& report,
    Audio& output,
    int fullBlocks,
    double maxReductionDb,
    double lowStart,
    double lowEnd,
    double highStart,
    double highEnd,
    bool restrictBelow4000,
    SpectralReport& result,
    const CancelCheck& cancel,
    const Progress& progress
) {
    (void)report;
    const size_t frames = audio.size() / 2;
    FFT fft;
    std::array<double, kFFT> window{};
    double windowEnergy = 0;
    for (int j = 0; j < kFFT; ++j) {
        window[size_t(j)] = 0.5 - 0.5 * std::cos(2.0 * kPi * double(j) / double(kFFT));
        windowEnergy += window[size_t(j)] * window[size_t(j)];
    }
    (void)windowEnergy;
    const std::vector<Interval> protection =
        protectionIntervals(audio, frames, cancel, progress);
    result.protectionIntervals = int(protection.size());
    for (const Interval& interval : protection)
        result.protectedSeconds += double(interval.end - interval.start) / double(kRate);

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
    const double maxGain = std::pow(10.0, -maxReductionDb / 20.0);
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
            const double timeWeight = support > 0
                ? clamp01(smoothTargetAt(center, 1, masks, fullBlocks) * support)
                : 0.0;
            if (timeWeight >= 1e-7) {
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
                for (int k = 0; k <= kHalf; ++k) {
                    const double f = double(k) * double(kRate) / double(kFFT);
                    const double low = smoothStep((f - lowStart) / (lowEnd - lowStart));
                    const double high = 1.0 - smoothStep((f - highStart) / (highEnd - highStart));
                    double base = low * high;
                    if (restrictBelow4000 && f >= 4000.0) base = 0;
                    const double weight = clamp01(timeWeight * base);
                    maxWeight = std::max(maxWeight, weight);
                    const int mirror = (k == 0 || k == kHalf) ? k : kFFT - k;
                    const double gain = std::pow(maxGain, weight) - 1.0;
                    frameRe[size_t(k)] *= gain;
                    frameIm[size_t(k)] *= gain;
                    if (mirror != k) {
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
            finalizeUntil(center - kHalf + kHop);
        }
        finalizeUntil(maxFinalize);
    }

    if (changedCount == 0) {
        result.reason = "protected";
        if (progress) progress(1.0);
        return;
    }
    result.applied = true;
    result.reason = "applied";
    result.maxWeight = maxWeight;
    result.observedMaxReductionDb = maxReductionDb * maxWeight;
    result.maxMidDelta = maxMidDelta;
    result.changedSeconds = double(changedCount) / double(kRate);
    result.changedStartSeconds = double(firstChanged) / double(kRate);
    result.changedEndSeconds = double(lastChanged + 1) / double(kRate);
    int appliedBlockCount = 0;
    for (bool applied : appliedBlocks) if (applied) ++appliedBlockCount;
    for (int block = 0; block < fullBlocks; ++block)
        result.blocks[size_t(block)].applied = appliedBlocks[size_t(block)];
    for (int block = 0; block < fullBlocks; ++block) {
        if (!appliedBlocks[size_t(block)]) continue;
        int last = block;
        while (last + 1 < fullBlocks && appliedBlocks[size_t(last + 1)]) ++last;
        SpectralRange range;
        range.firstBlock = block;
        range.lastBlock = last;
        range.coreStartSeconds = double(block) * kBlockFrames / kRate;
        range.coreEndSeconds = double(last + 1) * kBlockFrames / kRate;
        range.influenceStartSeconds = std::max(0.0, range.coreStartSeconds - 0.25);
        range.influenceEndSeconds = std::min(double(frames) / kRate, range.coreEndSeconds + 0.25);
        range.bands = result.bands;
        result.influenceSeconds += range.influenceEndSeconds - range.influenceStartSeconds;
        result.ranges.push_back(range);
        block = last;
    }
    result.appliedBlocks = appliedBlockCount;
    result.appliedSeconds = double(appliedBlockCount) * double(kBlockFrames) / double(kRate);
    if (progress) progress(1.0);
    (void)output;
}

} // namespace spectral

namespace upperSide {

inline constexpr double kMaxReductionDb = 1.0;
inline constexpr double kMaxCorrelation = 0.20;
inline constexpr double kMinFlatness = 0.36;
inline constexpr double kActivityFloor = 3.1622776601683795e-7; // -65 dBFS

inline SpectralReport process(
    Audio& audio,
    bool enabled,
    const CancelCheck& cancel = {},
    const Progress& progress = {}
) {
    using namespace sideClarity::detail;
    const size_t frames = audio.size() / 2;
    SpectralReport report = spectral::baseReport(audio, frames, audio, enabled);
    if (!enabled || report.fullBlocks <= 0) {
        if (progress) progress(1.0);
        return report;
    }
    const int fullBlocks = report.fullBlocks;
    FFT fft;
    std::array<double, kFFT> window{};
    double windowEnergy = 0;
    for (int j = 0; j < kFFT; ++j) {
        window[size_t(j)] = 0.5 - 0.5 * std::cos(2.0 * kPi * double(j) / double(kFFT));
        windowEnergy += window[size_t(j)] * window[size_t(j)];
    }
    std::vector<double> lRe(kFFT), lIm(kFFT), rRe(kFFT), rIm(kFFT);
    const BandSpan span = bandSpan(12000, 20000);
    std::vector<unsigned char> masks(size_t(fullBlocks), 0);
    report.blocks.reserve(size_t(fullBlocks));
    const size_t detectionFrames = size_t(fullBlocks) * kFramesPerBlock;
    int active = 0, hits = 0;
    for (size_t f = 0; f < detectionFrames; ++f) {
        if ((f & 31u) == 0) {
            checkCancel(cancel);
            if (progress) progress(0.4 * double(f) / double(detectionFrames));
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
        double sidePower = 0, midPower = 0, logSide = 0;
        double leftPower = 0, rightPower = 0, cross = 0;
        for (int k = span.lo; k < span.hi; ++k) {
            const double lr = lRe[size_t(k)], li = lIm[size_t(k)];
            const double rr = rRe[size_t(k)], ri = rIm[size_t(k)];
            const double mr = 0.5 * (lr + rr), mi = 0.5 * (li + ri);
            const double sr = 0.5 * (lr - rr), si = 0.5 * (li - ri);
            const double sp = sr * sr + si * si;
            sidePower += sp;
            midPower += mr * mr + mi * mi;
            logSide += std::log(std::max(sp, 1e-24));
            leftPower += lr * lr + li * li;
            rightPower += rr * rr + ri * ri;
            cross += lr * rr + li * ri;
        }
        const int bins = std::max(1, span.hi - span.lo);
        const double total = 2.0 * (sidePower + midPower)
                           / (double(kFFT) * windowEnergy);
        const double meanSide = sidePower / double(bins);
        const double flatness = meanSide > 0
            ? std::exp(logSide / double(bins)) / meanSide : 0;
        const double correlation = leftPower > 1e-24 && rightPower > 1e-24
            ? cross / std::sqrt(leftPower * rightPower) : 1.0;
        const bool isActive = total >= kActivityFloor;
        if (isActive) {
            ++active;
            if (correlation <= kMaxCorrelation && flatness >= kMinFlatness) ++hits;
        }
        if ((f + 1) % kFramesPerBlock == 0) {
            SpectralBlock block;
            block.index = int(f / kFramesPerBlock);
            block.active = active;
            block.hits = hits;
            block.eligible = hits * 2 >= kFramesPerBlock;
            if (block.eligible) {
                masks[size_t(block.index)] = 1;
                ++report.eligibleBlocks;
            }
            report.blocks.push_back(block);
            active = 0;
            hits = 0;
        }
    }
    report.bands = {"12-20"};
    if (report.eligibleBlocks == 0) {
        report.reason = "no-eligible-block";
        if (progress) progress(1.0);
        return report;
    }
    checkCancel(cancel);
    if (progress) progress(0.4);
    spectral::applySideMask(
        audio, masks, report, audio, fullBlocks, kMaxReductionDb,
        12000.0, 12500.0, 19500.0, 20000.0, false, report, cancel, progress);
    return report;
}

} // namespace upperSide

namespace presence {

inline constexpr double kMaxReductionDb = 1.0;
inline constexpr double kMinProminenceDb = 3.0;
inline constexpr double kMinFlatness = 0.40;
inline constexpr double kActivityFloor = 3.1622776601683795e-7; // -65 dBFS

struct Detection {
    int fullBlocks = 0;
    int eligibleBlocks = 0;
    std::vector<SpectralBlock> blocks;
    std::vector<unsigned char> masks;
};

// Shared by the processing path and the separation pre-check.  With
// stopAtFirst the detector returns as soon as one full block qualifies, so it
// never copies the programme, runs an inverse FFT or re-synthesises audio.
inline Detection detect(
    const Audio& audio,
    bool stopAtFirst,
    const CancelCheck& cancel = {},
    const Progress& progress = {}
) {
    using namespace sideClarity::detail;
    Detection result;
    if (audio.size() % 2 != 0) throw std::runtime_error("音声のステレオ形式が不正です");
    const size_t frames = audio.size() / 2;
    if (frames == 0) return result;
    if (!isFiniteAudio(audio)) throw std::runtime_error("音声に非有限値があります");
    const size_t totalFrames = frames >= size_t(kFFT) ? 1 + (frames - kFFT) / kHop : 0;
    result.fullBlocks = int(totalFrames / kFramesPerBlock);
    if (result.fullBlocks <= 0) return result;
    const int fullBlocks = result.fullBlocks;
    result.masks.assign(size_t(fullBlocks), 0);
    result.blocks.reserve(size_t(fullBlocks));
    FFT fft;
    std::array<double, kFFT> window{};
    double windowEnergy = 0;
    for (int j = 0; j < kFFT; ++j) {
        window[size_t(j)] = 0.5 - 0.5 * std::cos(2.0 * kPi * double(j) / double(kFFT));
        windowEnergy += window[size_t(j)] * window[size_t(j)];
    }
    std::vector<double> lRe(kFFT), lIm(kFFT), rRe(kFFT), rIm(kFFT);
    const BandSpan band = bandSpan(2000, 4500);
    const BandSpan lowReference = bandSpan(1000, 2000);
    const BandSpan highReference = bandSpan(4500, 9000);
    const size_t detectionFrames = size_t(fullBlocks) * kFramesPerBlock;
    int active = 0, hits = 0;
    for (size_t f = 0; f < detectionFrames; ++f) {
        if ((f & 31u) == 0) {
            checkCancel(cancel);
            if (progress) progress(0.4 * double(f) / double(detectionFrames));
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
        double bandPower = 0, logSide = 0, lowReferencePower = 0, highReferencePower = 0;
        for (int k = band.lo; k < band.hi; ++k) {
            const double sr = 0.5 * (lRe[size_t(k)] - rRe[size_t(k)]);
            const double si = 0.5 * (lIm[size_t(k)] - rIm[size_t(k)]);
            const double sp = sr * sr + si * si;
            bandPower += sp;
            logSide += std::log(std::max(sp, 1e-24));
        }
        for (int k = lowReference.lo; k < lowReference.hi; ++k) {
            const double sr = 0.5 * (lRe[size_t(k)] - rRe[size_t(k)]);
            const double si = 0.5 * (lIm[size_t(k)] - rIm[size_t(k)]);
            lowReferencePower += sr * sr + si * si;
        }
        for (int k = highReference.lo; k < highReference.hi; ++k) {
            const double sr = 0.5 * (lRe[size_t(k)] - rRe[size_t(k)]);
            const double si = 0.5 * (lIm[size_t(k)] - rIm[size_t(k)]);
            highReferencePower += sr * sr + si * si;
        }
        const int bins = std::max(1, band.hi - band.lo);
        const double meanBand = bandPower / double(bins);
        const double flatness = meanBand > 0
            ? std::exp(logSide / double(bins)) / meanBand : 0;
        const double reference = 0.5 * (
            lowReferencePower / double(std::max(1, lowReference.hi - lowReference.lo))
            + highReferencePower / double(std::max(1, highReference.hi - highReference.lo)));
        const double prominence = 10.0 * std::log10((meanBand + 1e-24) / (reference + 1e-24));
        const double sideEnergy = 2.0 * bandPower / (double(kFFT) * windowEnergy);
        const bool isActive = sideEnergy >= kActivityFloor;
        if (isActive) {
            ++active;
            if (prominence >= kMinProminenceDb && flatness >= kMinFlatness) ++hits;
        }
        if ((f + 1) % kFramesPerBlock == 0) {
            SpectralBlock block;
            block.index = int(f / kFramesPerBlock);
            block.active = active;
            block.hits = hits;
            block.eligible = hits * 2 >= kFramesPerBlock;
            if (block.eligible) {
                result.masks[size_t(block.index)] = 1;
                ++result.eligibleBlocks;
            }
            result.blocks.push_back(block);
            active = 0;
            hits = 0;
            if (stopAtFirst && block.eligible) return result;
        }
    }
    return result;
}

inline SpectralReport process(
    Audio& audio,
    bool enabled,
    bool avoidSideClarityOverlap = false,
    const CancelCheck& cancel = {},
    const Progress& progress = {}
) {
    (void)avoidSideClarityOverlap; // kept for source compatibility only
    using namespace sideClarity::detail;
    const size_t frames = audio.size() / 2;
    SpectralReport report = spectral::baseReport(audio, frames, audio, enabled);
    report.bands = {"2-4.5"};
    if (!enabled || report.fullBlocks <= 0) {
        if (progress) progress(1.0);
        return report;
    }
    Detection detection = detect(audio, false, cancel, progress);
    report.fullBlocks = detection.fullBlocks;
    report.eligibleBlocks = detection.eligibleBlocks;
    report.blocks = std::move(detection.blocks);
    if (report.eligibleBlocks == 0) {
        report.reason = "no-eligible-block";
        if (progress) progress(1.0);
        return report;
    }
    checkCancel(cancel);
    if (progress) progress(0.4);
    const double lowTransition = 500.0;
    spectral::applySideMask(
        audio, detection.masks, report, audio, report.fullBlocks, kMaxReductionDb,
        2000.0, 2000.0 + lowTransition,
        4000.0, 4500.0,
        false, report, cancel, progress);
    return report;
}

inline bool hasEligibleBlocks(
    const Audio& audio,
    const CancelCheck& cancel = {}
) {
    // Detection only: no full-track copy, inverse FFT or re-synthesis.
    Detection detection = detect(audio, true, cancel, {});
    return detection.eligibleBlocks > 0;
}

} // namespace presence

} // namespace chika
