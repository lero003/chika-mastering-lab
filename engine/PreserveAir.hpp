#pragma once
// Stage 3 "高域の抜けを保つ".
//
// PreserveAir only moves the fixed DeHarsh low-pass cutoff upward.  The
// dynamic de-harsh suppression always stays on its existing path.
//
// The darkness measurement uses the summed power of the left and right
// channels (never Mid, which cancels anti-phase high content), and compares
// 8-20 kHz with the 1-4 kHz reference.  A low-frequency-only gain change
// therefore cannot masquerade as a loss or restoration of air.  Frames below
// the activity floor and frames without a measurable reference band are not
// evidence.  With no evidence no cutoff change is requested.
//
// The Apollo increment is measured from the exact 48 kHz input immediately
// before Apollo and the Apollo (including localized Apollo) output
// immediately after it.  The caller captures both values at that moment.
// The HPF, spectral options, body shelf and DeHarsh are never part of that
// increment.  The darkness decision itself is still made from the signal
// immediately before DeHarsh.

#include "DeHarsh.hpp"
#include "SideClarity.hpp"
#include <algorithm>
#include <array>
#include <cmath>

namespace chika {
namespace preserveAir {

struct Report {
    bool applied = false;
    std::string reason = "not-run";
    double cutoffBeforeHz = 0;
    double cutoffAfterHz = 0;
    double cutoffCandidateHz = 0;
    double highShareDb = -120;
    double preApolloHighShareDb = -120;
    double postApolloHighShareDb = -120;
    double apolloHighGainDb = 0;
    bool highBandMeasured = false;
    int activeFrames = 0;
    bool dark = false;
    bool apolloRestored = false;
    double darkThresholdDb = -15.0;
};

inline constexpr double kDarkShareDb = -15.0;
inline constexpr double kRestorationGainDb = 0.5;
inline constexpr double kActivityEnergy = 3.1622776601683795e-7; // -65 dBFS RMS
inline constexpr double kHighStartHz = 8000.0;
inline constexpr double kHighEndHz = 20000.0;
inline constexpr double kReferenceStartHz = 1000.0;
inline constexpr double kReferenceEndHz = 4000.0;
inline constexpr int kMaxCutoffHz = 19000;

// Returns the stereo high-band share relative to the 1-4 kHz reference.  The
// return value is -120 when no active frame or no reference-band power is
// available; `measured` is false in that case.  The separate activity floor
// keeps silence, fades and very low-level noise from being called dark.
inline double highBandShareDb(
    const Audio& audio,
    bool* measured = nullptr,
    int* activeFrames = nullptr
) {
    using namespace sideClarity::detail;
    if (measured) *measured = false;
    if (activeFrames) *activeFrames = 0;
    if (audio.size() % 2 != 0) throw std::runtime_error("音声のステレオ形式が不正です");
    const size_t frames = audio.size() / 2;
    if (frames < size_t(kFFT)) return -120.0;
    if (!isFiniteAudio(audio)) throw std::runtime_error("音声に非有限値があります");
    FFT fft;
    std::array<double, kFFT> window{};
    double windowEnergy = 0;
    for (int j = 0; j < kFFT; ++j) {
        window[size_t(j)] = 0.5 - 0.5 * std::cos(2.0 * kPi * double(j) / double(kFFT));
        windowEnergy += window[size_t(j)] * window[size_t(j)];
    }
    std::vector<double> leftRe(kFFT), leftIm(kFFT), rightRe(kFFT), rightIm(kFFT);
    double high = 0, reference = 0;
    int activeCount = 0;
    const size_t count = 1 + (frames - kFFT) / kHop;
    for (size_t f = 0; f < count; ++f) {
        const size_t start = f * size_t(kHop);
        for (int j = 0; j < kFFT; ++j) {
            const size_t index = start + size_t(j);
            const double w = window[size_t(j)];
            leftRe[size_t(j)] = double(audio[2 * index]) * w;
            leftIm[size_t(j)] = 0;
            rightRe[size_t(j)] = double(audio[2 * index + 1]) * w;
            rightIm[size_t(j)] = 0;
        }
        fft.forward(leftRe.data(), leftIm.data());
        fft.forward(rightRe.data(), rightIm.data());
        double frameHigh = 0, frameReference = 0, frameTotal = 0;
        for (int k = 0; k <= kHalf; ++k) {
            const double hz = double(k) * double(kRate) / double(kFFT);
            const double lp = leftRe[size_t(k)] * leftRe[size_t(k)]
                            + leftIm[size_t(k)] * leftIm[size_t(k)];
            const double rp = rightRe[size_t(k)] * rightRe[size_t(k)]
                            + rightIm[size_t(k)] * rightIm[size_t(k)];
            const double mult = (k == 0 || k == kHalf) ? 1.0 : 2.0;
            const double power = mult * (lp + rp);
            frameTotal += power;
            if (hz >= kHighStartHz && hz < kHighEndHz) frameHigh += power;
            if (hz >= kReferenceStartHz && hz < kReferenceEndHz) frameReference += power;
        }
        // Stereo mean-square of this window, averaged over both channels.
        const double energy = frameTotal / (2.0 * double(kFFT) * windowEnergy);
        if (!std::isfinite(energy) || energy < kActivityEnergy) continue;
        if (!(frameReference > 1e-30)) continue;
        ++activeCount;
        high += frameHigh;
        reference += frameReference;
    }
    if (activeFrames) *activeFrames = activeCount;
    if (activeCount == 0 || !(reference > 1e-30)) return -120.0;
    if (measured) *measured = true;
    return 10.0 * std::log10(std::max(high, 1e-30) / reference);
}

inline Report evaluate(
    const Audio& audio,
    int preset,
    bool apolloApplied,
    bool havePreApolloMeasurement,
    double preApolloHighShareDb,
    bool havePostApolloMeasurement = false,
    double postApolloHighShareDb = -120.0
) {
    Report report;
    if (preset <= 0) {
        report.reason = "deharsh-off";
        return report;
    }
    preset = std::min(preset, deHarshModeCount - 1);
    report.cutoffBeforeHz = deHarshSettings[preset].cutoffHz;
    report.cutoffAfterHz = report.cutoffBeforeHz;
    report.cutoffCandidateHz = std::min(double(kMaxCutoffHz),
                                        report.cutoffBeforeHz + 2500.0);
    report.highShareDb = highBandShareDb(
        audio, &report.highBandMeasured, &report.activeFrames);
    report.preApolloHighShareDb = havePreApolloMeasurement
        ? preApolloHighShareDb : report.highShareDb;
    report.postApolloHighShareDb = havePostApolloMeasurement
        ? postApolloHighShareDb : report.highShareDb;
    report.apolloHighGainDb = havePreApolloMeasurement && havePostApolloMeasurement
        ? report.postApolloHighShareDb - report.preApolloHighShareDb : 0.0;
    if (!report.highBandMeasured) {
        report.reason = "not-measurable";
        return report;
    }
    report.dark = report.highShareDb <= kDarkShareDb;
    report.apolloRestored = apolloApplied
        && havePreApolloMeasurement && havePostApolloMeasurement
        && report.preApolloHighShareDb > -119.0
        && report.postApolloHighShareDb > -119.0
        && report.apolloHighGainDb >= kRestorationGainDb;
    if (!report.dark && !report.apolloRestored) {
        report.reason = "high-band-not-deficient";
        return report;
    }
    report.applied = true;
    report.cutoffAfterHz = report.cutoffCandidateHz;
    if (report.dark && report.apolloRestored)
        report.reason = "applied-dark-and-apollo-restored";
    else if (report.dark)
        report.reason = "applied-dark-high-band";
    else
        report.reason = "applied-apollo-restored-high-band";
    return report;
}

} // namespace preserveAir
} // namespace chika
