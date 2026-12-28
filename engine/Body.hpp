#pragma once
// Stage 3 "中低域の厚みを補う".
//
// The decision uses the whole programme, never a quiet passage or a single
// sparse bar: active STFT frames are merged into 4 s blocks, and the 150-350 Hz
// balance is required to be low both in integrated energy and in at least half
// of the active blocks.  When selected, a weak minimum-phase low shelf lifts
// the whole programme by at most +0.5 dB.  It is not a section processor.

#include "SideClarity.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <stdexcept>
#include <string>
#include <vector>

namespace chika {
namespace body {

struct Report {
    bool applied = false;
    std::string reason = "not-run";
    double gainDb = 0;
    double overallLowRatioDb = 0;
    double sustainedThinFraction = 0;
    int fullBlocks = 0;
    int activeBlocks = 0;
    double durationSeconds = 0;
    double changedStartSeconds = 0;
    double changedEndSeconds = 0;
    double peakBefore = 0;
    double peakAfter = 0;
};

inline constexpr double kMaxGainDb = 0.5;
inline constexpr double kThinThresholdDb = -2.0;
inline constexpr double kBlockThinDb = -1.5;
inline constexpr double kMinSustainedFraction = 0.5;
inline constexpr double kActivityFloor = 3.1622776601683795e-7;

inline Report process(
    Audio& audio,
    bool enabled,
    const sideClarity::CancelCheck& cancel = {},
    const sideClarity::Progress& progress = {}
) {
    using namespace sideClarity::detail;
    Report report;
    if (!enabled) {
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
    report.fullBlocks = int(totalFrames / kFramesPerBlock);
    report.durationSeconds = double(frames) / double(kRate);
    if (report.fullBlocks == 0) {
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
    const BandSpan low = bandSpan(150, 350);
    const BandSpan reference = bandSpan(350, 2000);
    std::vector<double> re(kFFT), im(kFFT);
    const size_t detectionFrames = size_t(report.fullBlocks) * kFramesPerBlock;
    std::vector<double> lowPower(detectionFrames, 0.0);
    std::vector<double> referencePower(detectionFrames, 0.0);
    std::vector<bool> active(detectionFrames, false);
    for (size_t f = 0; f < detectionFrames; ++f) {
        if ((f & 31u) == 0) {
            checkCancel(cancel);
            if (progress) progress(0.4 * double(f) / double(detectionFrames));
        }
        const size_t start = f * size_t(kHop);
        for (int j = 0; j < kFFT; ++j) {
            const size_t index = start + size_t(j);
            const double mid = 0.5 * (double(audio[2 * index]) + double(audio[2 * index + 1]));
            re[size_t(j)] = mid * window[size_t(j)];
            im[size_t(j)] = 0;
        }
        fft.forward(re.data(), im.data());
        double lowSum = 0, referenceSum = 0, total = 0;
        for (int k = 0; k < kHalf + 1; ++k) {
            const double power = re[size_t(k)] * re[size_t(k)] + im[size_t(k)] * im[size_t(k)];
            total += power;
            if (k >= low.lo && k < low.hi) lowSum += power;
            if (k >= reference.lo && k < reference.hi) referenceSum += power;
        }
        // The mean-square amplitude of the windowed Mid signal.
        active[f] = 2.0 * total / (double(kFFT) * windowEnergy) >= kActivityFloor;
        lowPower[f] = lowSum;
        referencePower[f] = referenceSum;
    }

    double allLow = 0, allReference = 0;
    for (size_t f = 0; f < detectionFrames; ++f) {
        if (!active[f]) continue;
        allLow += lowPower[f];
        allReference += referencePower[f];
    }
    if (allLow <= 0 || allReference <= 0) {
        report.reason = "not-thin";
        if (progress) progress(1.0);
        return report;
    }
    report.overallLowRatioDb = 10.0 * std::log10(allLow / allReference);
    int activeBlocks = 0, thinBlocks = 0;
    std::vector<double> ratios;
    ratios.reserve(kFramesPerBlock);
    for (int block = 0; block < report.fullBlocks; ++block) {
        ratios.clear();
        const size_t first = size_t(block) * kFramesPerBlock;
        int activeFrames = 0;
        for (int f = 0; f < kFramesPerBlock; ++f) {
            const size_t index = first + size_t(f);
            if (!active[index] || referencePower[index] <= 0) continue;
            ++activeFrames;
            ratios.push_back(lowPower[index] / referencePower[index]);
        }
        if (activeFrames < kFramesPerBlock / 3) continue;
        ++activeBlocks;
        std::sort(ratios.begin(), ratios.end());
        const double median = ratios[ratios.size() / 2];
        const double medianDb = median > 0 ? 10.0 * std::log10(median) : -120.0;
        if (medianDb <= kBlockThinDb) ++thinBlocks;
    }
    report.activeBlocks = activeBlocks;
    report.sustainedThinFraction = activeBlocks > 0
        ? double(thinBlocks) / double(activeBlocks) : 0;
    const bool thin = report.overallLowRatioDb <= kThinThresholdDb
        && report.sustainedThinFraction >= kMinSustainedFraction
        && activeBlocks >= 1;
    if (!thin) {
        report.reason = "not-thin";
        if (progress) progress(1.0);
        return report;
    }

    for (float value : audio) report.peakBefore = std::max(report.peakBefore, double(std::abs(value)));
    // Minimum-phase RBJ low shelf (+0.5 dB at most, f0=250 Hz, Q=0.707).
    const double A = std::pow(10.0, kMaxGainDb / 40.0);
    const double w0 = 2.0 * kPi * 250.0 / double(kRate);
    const double alpha = std::sin(w0) / (2.0 * 0.7071067811865476);
    const double cosw = std::cos(w0);
    const double sqrtA = std::sqrt(A);
    const double b0 = A * ((A + 1.0) - (A - 1.0) * cosw + 2.0 * sqrtA * alpha);
    const double b1 = 2.0 * A * ((A - 1.0) - (A + 1.0) * cosw);
    const double b2 = A * ((A + 1.0) - (A - 1.0) * cosw - 2.0 * sqrtA * alpha);
    const double a0 = (A + 1.0) + (A - 1.0) * cosw + 2.0 * sqrtA * alpha;
    const double a1 = -2.0 * ((A - 1.0) + (A + 1.0) * cosw);
    const double a2 = (A + 1.0) + (A - 1.0) * cosw - 2.0 * sqrtA * alpha;
    const double c0 = b0 / a0, c1 = b1 / a0, c2 = b2 / a0;
    const double d1 = a1 / a0, d2 = a2 / a0;
    double x1[2] = {0, 0}, x2[2] = {0, 0}, y1[2] = {0, 0}, y2[2] = {0, 0};
    const size_t total = audio.size() / 2;
    for (size_t i = 0; i < total; ++i) {
        if ((i & 262143u) == 0) checkCancel(cancel);
        for (int channel = 0; channel < 2; ++channel) {
            const double x = audio[2 * i + size_t(channel)];
            const double y = c0 * x + c1 * x1[channel] + c2 * x2[channel]
                           - d1 * y1[channel] - d2 * y2[channel];
            x2[channel] = x1[channel];
            x1[channel] = x;
            y2[channel] = y1[channel];
            y1[channel] = y;
            audio[2 * i + size_t(channel)] = float(y);
        }
    }
    for (float value : audio) report.peakAfter = std::max(report.peakAfter, double(std::abs(value)));
    report.applied = true;
    report.reason = "applied";
    report.gainDb = kMaxGainDb;
    report.changedStartSeconds = 0;
    report.changedEndSeconds = report.durationSeconds;
    if (progress) progress(1.0);
    return report;
}

} // namespace body
} // namespace chika
