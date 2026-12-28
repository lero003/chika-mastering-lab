#pragma once
// Stage 5 validation helpers for the optional BS-RoFormer two-stem add-on.
// Inference and file conversion stay in Engine.mm; this header only checks
// the returned stems and describes the result without retaining audio.

#include "RestoreSpectral.hpp"
#include <algorithm>
#include <cmath>
#include <limits>
#include <optional>
#include <stdexcept>
#include <string>
#include <vector>

namespace chika {
namespace stemRepair {

inline constexpr const char *kModelId = "bs-roformer-ep368-q8_0.gguf";
inline constexpr const char *kModelVersion = "BS-RoFormer ep368 Q8_0";
inline constexpr const char *kModelSha256 =
    "c3d3fc0ebf20a21f6dec38df66f919c892efed680dd006de367ec462611200bc";
inline constexpr int64_t kModelBytes = 172533760;
inline constexpr const char *kRuntimeVersion = "audio.cpp-0.9.8-mr3-acemusic";
inline constexpr const char *kRuntimeId = "audiocpp_cli";
inline constexpr int kStemSampleRate = 44100;
inline constexpr int kMixSampleRate = 48000;
inline constexpr double kMaxStemPeak = 4.0;
inline constexpr double kMaxResidualDb = -35.0;
inline constexpr double kMinRemixCorrelation = 0.98;
inline constexpr double kMaxLeakCorrelation = 0.50;
inline constexpr double kMinInstrumentalRatio = 0.20;
inline constexpr double kMaxInstrumentalRatio = 1.30;
inline constexpr int kDelaySearchRange = 256;
inline constexpr int kDelayWindowFrames = 24000; // 0.5 s
inline constexpr double kDelayActivityFloor = 1.5893281608499815e-7; // -68 dBFS energy
inline constexpr double kDelayMinimumImprovement = 1e-5;

struct AdoptionRange {
    double startSeconds = 0;
    double endSeconds = 0;
    double influenceStartSeconds = 0;
    double influenceEndSeconds = 0;
};

struct Report {
    bool inferenceExecuted = false;
    bool applied = false;
    std::string reason = "not-run";
    std::string mode = "2stem";
    int inputFrames = 0;
    int vocalFrames = 0;
    int instrumentalFrames = 0;
    int alignedFrames = 0;
    bool inputFramesMeasured = false;
    bool vocalFramesMeasured = false;
    bool instrumentalFramesMeasured = false;
    bool alignedFramesMeasured = false;
    bool lengthAdjusted = false;
    double durationSeconds = 0;
    double residualRmsDb = 0;
    double remixCorrelation = 0;
    double invertedCorrelation = 0;
    double swappedCorrelation = 0;
    // nullopt means the delay could not be measured.  Do not report it as 0.
    std::optional<int> bestLagSamples;
    bool delayMeasured = false;
    int delaySearchRange = 256;
    int delayWindowCount = 0;
    int delaySegmentCount = 0;
    double delayLagCorrelation = 0;
    double delayZeroCorrelation = 0;
    double delayLagImprovement = 0;
    double vocalInstrumentalCorrelation = 0;
    double vocalRmsDb = -120;
    double instrumentalRmsDb = -120;
    double vocalPeak = 0;
    double instrumentalPeak = 0;
    double changedSeconds = 0;
    int changedFrames = 0;
    double maxSampleDelta = 0;
    double maxDeltaRmsDb = -120;
    // Where the instrumental (separation) path was actually adopted.  This is
    // separate from the dedicated instrumental tone report and from the final
    // changed span, which can also include the 2mix base-path corrections.
    int adoptionRangeCount = 0;
    double adoptionSeconds = 0;
    double adoptionInfluenceSeconds = 0;
    double stemDeltaSeconds = 0;
    double changedFromInputSeconds = 0;
    double changedFromBaseSeconds = 0;
    double adoptionFadeSeconds = 0.05;
    std::vector<AdoptionRange> adoptionRanges;
    bool instrumentalToneApplied = false;
    int instrumentalToneEligibleBlocks = 0;
    double instrumentalToneSeconds = 0;
    std::string modelId = kModelId;
    std::string modelVersion = kModelVersion;
    std::string modelSha256 = kModelSha256;
    std::string runtimeId = kRuntimeId;
    std::string runtimeVersion = kRuntimeVersion;
    std::string backend = "metal";
    int inputSampleRate = kMixSampleRate;
    int stemSampleRate = kStemSampleRate;
};

inline double rmsDb(const Audio& audio) {
    if (audio.empty()) return -120.0;
    double sum = 0;
    for (float value : audio) sum += double(value) * double(value);
    const double rms = std::sqrt(sum / double(audio.size()));
    return rms > 0 ? 20.0 * std::log10(rms) : -120.0;
}

inline double peak(const Audio& audio) {
    double result = 0;
    for (float value : audio) result = std::max(result, double(std::abs(value)));
    return result;
}

inline double correlation(const Audio& a, const Audio& b) {
    if (a.size() != b.size() || a.empty()) return 0;
    double dot = 0, ea = 0, eb = 0;
    for (size_t i = 0; i < a.size(); ++i) {
        const double av = a[i], bv = b[i];
        dot += av * bv;
        ea += av * av;
        eb += bv * bv;
    }
    if (ea <= 1e-30 || eb <= 1e-30) return 0;
    return dot / std::sqrt(ea * eb);
}

inline Audio swapped(const Audio& audio) {
    Audio result(audio.size());
    for (size_t i = 0; i + 1 < audio.size(); i += 2) {
        result[i] = audio[i + 1];
        result[i + 1] = audio[i];
    }
    return result;
}

struct DelayWindow {
    long long start = 0;
    long long count = 0;
    double energy = 0;
};

inline double stereoCorrelationAtLag(
    const Audio& mix,
    const Audio& sum,
    long long begin,
    long long count,
    int lag
) {
    double dot = 0, ex = 0, es = 0;
    for (long long i = 0; i < count; ++i) {
        const long long a = begin + i;
        const long long b = a + lag;
        if (a < 0 || b < 0 || size_t(2 * a + 1) >= mix.size()
            || size_t(2 * b + 1) >= sum.size()) continue;
        for (int c = 0; c < 2; ++c) {
            const double xv = mix[size_t(2 * a + c)];
            const double sv = sum[size_t(2 * b + c)];
            dot += xv * sv;
            ex += xv * xv;
            es += sv * sv;
        }
    }
    if (ex <= 1e-30 || es <= 1e-30) return 0;
    return dot / std::sqrt(ex * es);
}

// Align the two decoded stems to the 48 kHz mix.  The decoded lengths are
// recorded before resizing; `validate` must never overwrite them.  Stems are
// zero-filled when shorter and truncated when longer, within the sample slack
// already used by the engine.
inline bool alignStems(
    const Audio& mix,
    Audio& vocals,
    Audio& instrumental,
    size_t maxSlackSamples,
    Report& report
) {
    const size_t target = mix.size();
    report.inputFrames = int(target / 2);
    report.inputFramesMeasured = true;
    report.vocalFrames = int(vocals.size() / 2);
    report.vocalFramesMeasured = true;
    report.instrumentalFrames = int(instrumental.size() / 2);
    report.instrumentalFramesMeasured = true;
    const auto outside = [&](size_t length) {
        return length > target + maxSlackSamples
            || target > length + maxSlackSamples;
    };
    if (outside(vocals.size()) || outside(instrumental.size())) {
        report.alignedFrames = 0;
        report.alignedFramesMeasured = false;
        report.reason = "length-mismatch";
        return false;
    }
    bool adjusted = false;
    if (vocals.size() != target) {
        vocals.resize(target, 0.f);
        adjusted = true;
    }
    if (instrumental.size() != target) {
        instrumental.resize(target, 0.f);
        adjusted = true;
    }
    report.lengthAdjusted = adjusted;
    report.alignedFrames = int(target / 2);
    report.alignedFramesMeasured = true;
    return true;
}

inline double windowEnergy(
    const Audio& stereo,
    long long start,
    long long count
) {
    if (count <= 0) return 0;
    double energy = 0;
    for (long long i = 0; i < count; ++i) {
        const size_t a = size_t(2 * (start + i));
        if (a + 1 >= stereo.size()) break;
        const double l = stereo[a], r = stereo[a + 1];
        energy += l * l + r * r;
    }
    return energy / (2.0 * double(count));
}

inline std::vector<DelayWindow> activeDelayWindows(
    const Audio& mix,
    int& segments
) {
    const long long frames = (long long)(mix.size() / 2);
    if (frames <= 0) return {};
    const long long segment = frames / 3;
    if (segment <= 0) return {};
    const long long window = std::min<long long>(kDelayWindowFrames, segment);
    if (window < 480) return {};
    std::vector<DelayWindow> windows;
    for (int part = 0; part < 3; ++part) {
        const long long begin = part * segment;
        const long long end = part == 2 ? frames : (part + 1) * segment;
        const long long span = end - begin - window;
        if (span < 0) continue;
        const long long step = std::max<long long>(1, window / 8);
        DelayWindow best;
        best.count = window;
        for (long long start = begin; start <= begin + span; start += step) {
            const double energy = windowEnergy(mix, start, window);
            if (energy > best.energy) {
                best.start = start;
                best.energy = energy;
            }
        }
        if (best.energy >= kDelayActivityFloor) {
            windows.push_back(best);
            ++segments;
        }
    }
    return windows;
}

// Always measures the relative delay, even when the global correlation is
// already very high.  Work on the most energetic part of each third (start,
// middle, end) and search every integer lag, including odd offsets.
inline void measureDelay(
    const Audio& mix,
    const Audio& sum,
    Report& report
) {
    report.delayMeasured = false;
    report.bestLagSamples.reset();
    report.delayWindowCount = 0;
    report.delaySegmentCount = 0;
    report.delayLagCorrelation = 0;
    report.delayZeroCorrelation = 0;
    report.delayLagImprovement = 0;
    int segments = 0;
    const std::vector<DelayWindow> windows = activeDelayWindows(mix, segments);
    report.delaySegmentCount = segments;
    if (windows.empty()) return;
    report.delayWindowCount = int(windows.size());
    int bestLag = 0;
    double bestImprovement = 0;
    double bestCorrelation = 0;
    double bestZero = 0;
    bool any= false;
    for (const DelayWindow& window : windows) {
        // Use one common sample range for every lag so a loud transient at the
        // beginning or end cannot change which lag has the longest comparison.
        const long long totalMix = (long long)(mix.size() / 2);
        const long long totalSum = (long long)(sum.size() / 2);
        const long long lo = std::max(window.start,
            (long long)kDelaySearchRange);
        const long long hi = std::min({
            window.start + window.count,
            totalMix,
            totalSum - (long long)kDelaySearchRange,
        });
        if (hi - lo < 1000) continue;
        const long long count = hi - lo;
        const double zero = stereoCorrelationAtLag(mix, sum, lo, count, 0);
        double maximum = -2;
        int maximumLag = 0;
        std::vector<double> correlations(size_t(2 * kDelaySearchRange + 1), 0);
        for (int lag = -kDelaySearchRange; lag <= kDelaySearchRange; ++lag) {
            const double value = stereoCorrelationAtLag(
                mix, sum, lo, count, lag);
            correlations[size_t(lag + kDelaySearchRange)] = value;
            if (value > maximum) {
                maximum = value;
                maximumLag = lag;
            }
        }
        // A pure low-frequency sum repeats every 200 samples; +1 and -199 can
        // have the same correlation.  Start from the true maximum, then prefer
        // the smallest absolute lag among near-equal maxima so the reported
        // delay is the local one.
        int localBest = maximumLag;
        double localValue = maximum;
        for (int lag = -kDelaySearchRange; lag <= kDelaySearchRange; ++lag) {
            const double value = correlations[size_t(lag + kDelaySearchRange)];
            if (value > maximum - 1e-7
                && (std::abs(lag) < std::abs(localBest)
                     || (std::abs(lag) == std::abs(localBest) && lag > localBest))) {
                localBest = lag;
                localValue = value;
            }
        }
        const double improvement = localValue - zero;
        if (!any || improvement > bestImprovement) {
            any=true;
            bestLag = localBest;
            bestImprovement = improvement;
            bestCorrelation = localValue;
            bestZero = zero;
        }
    }
    if (!any) return;
    report.delayMeasured = true;
    report.bestLagSamples = bestLag;
    report.delayLagCorrelation = bestCorrelation;
    report.delayZeroCorrelation = bestZero;
    report.delayLagImprovement = bestImprovement;
}

inline void validate(
    const Audio& mix,
    const Audio& vocals,
    const Audio& instrumental,
    Report& report
) {
    if (!report.inputFramesMeasured) {
        report.inputFrames = int(mix.size() / 2);
        report.inputFramesMeasured = true;
    }
    if (!report.vocalFramesMeasured) {
        report.vocalFrames = int(vocals.size() / 2);
        report.vocalFramesMeasured = true;
    }
    if (!report.instrumentalFramesMeasured) {
        report.instrumentalFrames = int(instrumental.size() / 2);
        report.instrumentalFramesMeasured = true;
    }
    if (!report.alignedFramesMeasured
        && mix.size() == vocals.size()
        && mix.size() == instrumental.size()) {
        report.alignedFrames = int(mix.size() / 2);
        report.alignedFramesMeasured = true;
    }
    report.durationSeconds = double(report.inputFrames) / double(kMixSampleRate);
    report.vocalRmsDb = rmsDb(vocals);
    report.instrumentalRmsDb = rmsDb(instrumental);
    report.vocalPeak = peak(vocals);
    report.instrumentalPeak = peak(instrumental);
    if (mix.size() != vocals.size() || mix.size() != instrumental.size()) {
        report.reason = "length-mismatch";
        return;
    }
    if (mix.size() % 2 != 0 || mix.empty()) {
        report.reason = "invalid-audio";
        return;
    }
    for (float value : vocals)
        if (!std::isfinite(value)) {
            report.reason = "invalid-audio";
            return;
        }
    for (float value : instrumental)
        if (!std::isfinite(value)) {
            report.reason = "invalid-audio";
            return;
        }
    if (report.vocalPeak > kMaxStemPeak || report.instrumentalPeak > kMaxStemPeak) {
        report.reason = "abnormal-peak";
        return;
    }
    Audio sum(mix.size());
    double mixEnergy = 0, residualEnergy = 0, vocalEnergy = 0, instrumentalEnergy = 0;
    for (size_t i = 0; i < mix.size(); ++i) {
        const double v = vocals[i], inst = instrumental[i], m = mix[i];
        sum[i] = float(v + inst);
        const double residual = m - (v + inst);
        residualEnergy += residual * residual;
        mixEnergy += m * m;
        vocalEnergy += v * v;
        instrumentalEnergy += inst * inst;
    }
    report.residualRmsDb = mixEnergy > 0 && residualEnergy > 0
        ? 10.0 * std::log10(residualEnergy / mixEnergy) : -120.0;
    report.remixCorrelation = correlation(mix, sum);
    Audio inverted(sum.size());
    for (size_t i = 0; i < sum.size(); ++i) inverted[i] = -sum[i];
    report.invertedCorrelation = correlation(mix, inverted);
    Audio channelSwapped = swapped(sum);
    report.swappedCorrelation = correlation(mix, channelSwapped);
    if (report.invertedCorrelation > 0.98
        && report.invertedCorrelation > report.remixCorrelation + 1e-6) {
        report.reason = "polarity";
        return;
    }
    if (report.swappedCorrelation > 0.98
        && report.swappedCorrelation > report.remixCorrelation + 1e-6) {
        report.reason = "channel-swap";
        return;
    }
    measureDelay(mix, sum, report);
    if (!report.delayMeasured) {
        report.reason = "delay-unmeasurable";
        return;
    }
    if (report.bestLagSamples.value() != 0
        && report.delayLagImprovement > kDelayMinimumImprovement
        && report.delayLagCorrelation > kMinRemixCorrelation) {
        report.reason = "delay";
        return;
    }
    if (report.remixCorrelation < kMinRemixCorrelation) {
        report.reason = "remix-correlation";
        return;
    }
    if (report.residualRmsDb > kMaxResidualDb) {
        report.reason = "resynthesis-residual";
        return;
    }
    if (vocalEnergy > 0 && instrumentalEnergy > 0) {
        double dot = 0;
        for (size_t i = 0; i < mix.size(); ++i)
            dot += double(vocals[i]) * double(instrumental[i]);
        report.vocalInstrumentalCorrelation = dot / std::sqrt(vocalEnergy * instrumentalEnergy);
    }
    if (std::abs(report.vocalInstrumentalCorrelation) > kMaxLeakCorrelation) {
        report.reason = "separation-leak";
        return;
    }
    if (mixEnergy > 0) {
        const double ratio = std::sqrt(instrumentalEnergy / mixEnergy);
        if (ratio < kMinInstrumentalRatio || ratio > kMaxInstrumentalRatio) {
            report.reason = "level-balance";
            return;
        }
    }
    report.reason = "valid";
}

} // namespace stemRepair
} // namespace chika
