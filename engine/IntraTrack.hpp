#pragma once
// Export-only reduction of abrupt level increases inside one track.
//
// The detector works on the uncorrected signal.  It remembers the stable
// loudness before a rise, keeps that reference while the elevated state
// continues, and only reacts to a short, sustained step.  Repeated climbs,
// gradual builds, quiet introductions, and large changes in spectrum or density
// are left alone.  Gain is linked across channels, never exceeds 3 dB, and
// changes only over short ramps at the edges of an affected region.
#include "DSP.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <limits>
#include <stdexcept>
#include <string>
#include <vector>

namespace chika {
namespace intra {

constexpr double hopSeconds = 0.1;
constexpr double shortTermSeconds = 3.0;
constexpr double maxReductionDb = 3.0;
constexpr double onsetThresholdLu = 3.0;
constexpr double derivativeThresholdLu = 1.5;
constexpr double minStableSeconds = 6.0;
constexpr double stableSpreadLu = 2.0;
constexpr double releaseRampSeconds = 1.5;
constexpr double attackRampSeconds = 1.0;
constexpr double quietIntroLevel = -26.0;

struct Segment {
    double startSeconds = 0.0;
    double endSeconds = 0.0;
    double reductionDb = 0.0;
    double riseLu = 0.0;
    bool heldToEnd = false;
    std::string kind = "step";
};

struct Summary {
    bool applied = false;
    std::vector<Segment> segments;
    double maxReductionDb = 0.0;
    std::string reason;     // Stable code for export.json, empty when applied.
    std::string reasonText; // Short Japanese explanation, empty when applied.
    // Internal Layer 2 envelope (dB reduction on the 100 ms centre-time grid).
    // It is deliberately not serialized; segments carry the public record.
    std::vector<float> sustainedEnvelope;
};

namespace detail {

constexpr std::size_t shortTermSamples = 30;   // 3 s at the 100 ms ebur128 grid
constexpr std::size_t stableSamples = 60;      // 6 s before an abrupt rise
constexpr std::size_t highPlateauSamples = 24; // 2.4 s of settled high level
constexpr std::size_t valleySamples = 15;      // 1.5 s settled lower level
constexpr std::size_t highReturnSamples = 15;
constexpr std::size_t baselineConfirmSamples = 10;
constexpr std::size_t derivativeHalfSamples = 15;
constexpr std::size_t derivativeGapSamples = 4;
constexpr std::size_t preLookbackSamples = 250;
constexpr std::size_t valleyLookaheadSamples = 120;
constexpr std::size_t npos = std::numeric_limits<std::size_t>::max();

inline double timeAt(std::size_t index) {
    return double(index + 1) * hopSeconds;
}

inline bool validLevel(double value) {
    return std::isfinite(value) && value > -70.0;
}

inline double energy(double levelDb) {
    return std::pow(10.0, levelDb / 10.0);
}

inline double levelFromEnergy(double value) {
    return 10.0 * std::log10(std::max(value, 1e-30));
}

// The 3-second short-term value uses a trailing energy average.  Linear
// energy, not the dB midpoint, places the middle of a step at window-center
// half-way; this is what lets timing stay independent of the step depth.
inline double energyMidpointDb(double firstDb, double secondDb) {
    return levelFromEnergy(0.5 * (energy(firstDb) + energy(secondDb)));
}

inline double quantile(std::vector<double> values, double p) {
    if (values.empty()) return std::numeric_limits<double>::quiet_NaN();
    std::sort(values.begin(), values.end());
    const double position = (values.size() - 1) * p;
    const auto lo = static_cast<std::size_t>(position);
    const auto hi = std::min(values.size() - 1, lo + 1);
    return values[lo] + (position - double(lo)) * (values[hi] - values[lo]);
}

inline double median(const std::vector<double>& values) {
    return quantile(values, 0.5);
}

inline double spread(const std::vector<double>& values) {
    return quantile(values, 0.8) - quantile(values, 0.2);
}

inline std::vector<double> valuesInRange(const std::vector<double>& levels, double from, double to) {
    std::vector<double> result;
    if (to < from || levels.empty()) return result;
    const long long first = std::max(0LL, static_cast<long long>(std::ceil(from / hopSeconds - 1e-6)) - 1);
    const long long last = std::min(static_cast<long long>(levels.size()) - 1,
                                    static_cast<long long>(std::floor(to / hopSeconds + 1e-6)) - 1);
    for (long long i = first; i <= last; i++)
        if (validLevel(levels[static_cast<std::size_t>(i)])) result.push_back(levels[static_cast<std::size_t>(i)]);
    return result;
}

inline double roundedTenths(double value) {
    return std::round(value * 10.0) / 10.0;
}

struct StableWindow {
    bool found = false;
    std::size_t start = 0;
    std::size_t end = 0;
    double median = 0.0;
    double spread = 0.0;
};

inline bool windowStats(const std::vector<double>& levels, std::size_t start, std::size_t length,
                        double& center, double& deviation) {
    if (length == 0 || start >= levels.size() || levels.size() - start < length) return false;
    std::vector<double> values;
    values.reserve(length);
    for (std::size_t i = start; i < start + length; i++) {
        if (!validLevel(levels[i])) return false;
        values.push_back(levels[i]);
    }
    center = median(values);
    deviation = spread(values);
    return true;
}

// Search forward from a 100 ms index.  optionalLastStart bounds the window's
// first sample so callers can require that the whole plateau ends before a
// detected fall transition.
inline StableWindow findStableForward(const std::vector<double>& levels, std::size_t from,
                                      std::size_t length, double maxSpread,
                                      std::size_t optionalLastStart = npos) {
    if (levels.size() < length) return {};
    const std::size_t lastPossible = levels.size() - length;
    const std::size_t lastStart = optionalLastStart == npos ? lastPossible
                                                            : std::min(lastPossible, optionalLastStart);
    if (from > lastStart) return {};
    for (std::size_t start = from; start <= lastStart; start++) {
        double center = 0.0, deviation = 0.0;
        if (windowStats(levels, start, length, center, deviation) && deviation <= maxSpread)
            return {true, start, start + length - 1, center, deviation};
    }
    return {};
}

inline StableWindow findStableBackward(const std::vector<double>& levels, std::size_t through,
                                       std::size_t length, double maxSpread, std::size_t maxLookBack) {
    if (levels.size() < length || through >= levels.size() || through + 1 < length) return {};
    const std::size_t first = through - (length - 1);
    const std::size_t lowest = first > maxLookBack ? first - maxLookBack : 0;
    for (std::size_t offset = 0; offset <= first - lowest; offset++) {
        const std::size_t start = first - offset;
        double center = 0.0, deviation = 0.0;
        if (windowStats(levels, start, length, center, deviation) && deviation <= maxSpread)
            return {true, start, start + length - 1, center, deviation};
    }
    return {};
}

// Positive change of the trailing 3-second level.  One contiguous transition
// is one candidate; overlapping groups cannot stack the same rise twice.
inline std::vector<std::pair<std::size_t, std::size_t>> derivativeGroups(
    const std::vector<double>& levels, bool rising) {
    std::vector<std::pair<std::size_t, std::size_t>> groups;
    std::size_t start = 0, end = 0;
    bool active = false;
    for (std::size_t i = derivativeHalfSamples; i + derivativeHalfSamples < levels.size(); i++) {
        const double before = levels[i - derivativeHalfSamples];
        const double center = levels[i];
        const double after = levels[i + derivativeHalfSamples];
        const bool valid = validLevel(center) && validLevel(before) && validLevel(after);
        const double change = after - before;
        const bool hit = valid && (rising ? change >= derivativeThresholdLu
                                          : change <= -derivativeThresholdLu);
        if (hit) {
            if (!active) {
                start = i;
                active = true;
            }
            end = i;
        } else if (active && i > end + derivativeGapSamples) {
            groups.emplace_back(start, end);
            active = false;
        }
    }
    if (active) groups.emplace_back(start, end);
    return groups;
}

// Interpolate a crossing in linear energy.  For a trailing 3-second window the
// linear-energy midpoint of a hard step occurs exactly 1.5 s after the step.
inline double crossingTime(const std::vector<double>& levels, double targetDb, bool rising,
                           std::size_t from, std::size_t to) {
    if (levels.empty() || from >= levels.size()) return std::numeric_limits<double>::quiet_NaN();
    to = std::min(to, levels.size() - 1);
    if (from >= to) return std::numeric_limits<double>::quiet_NaN();
    const double target = energy(targetDb);
    for (std::size_t i = from; i < to; i++) {
        if (!validLevel(levels[i]) || !validLevel(levels[i + 1])) continue;
        const double a = energy(levels[i]), b = energy(levels[i + 1]);
        if (a == b) continue;
        if (rising && a <= target && target <= b) {
            const double fraction = (target - a) / (b - a);
            return timeAt(i) + fraction * hopSeconds;
        }
        if (!rising && a >= target && target >= b) {
            const double fraction = (a - target) / (a - b);
            return timeAt(i) + fraction * hopSeconds;
        }
    }
    return std::numeric_limits<double>::quiet_NaN();
}

inline double lastDownwardCrossing(const std::vector<double>& levels, double targetDb,
                                   std::size_t from, std::size_t to) {
    if (levels.empty() || from >= levels.size()) return std::numeric_limits<double>::quiet_NaN();
    to = std::min(to, levels.size() - 1);
    const double target = energy(targetDb);
    double result = std::numeric_limits<double>::quiet_NaN();
    for (std::size_t i = from; i < to; i++) {
        if (!validLevel(levels[i]) || !validLevel(levels[i + 1])) continue;
        const double a = energy(levels[i]), b = energy(levels[i + 1]);
        if (a <= b) continue;
        if (a >= target && target >= b) {
            const double fraction = (a - target) / (a - b);
            result = timeAt(i) + fraction * hopSeconds;
        }
    }
    return result;
}

// Energy-weighted 10% to 90% span over the complete transition.  Searching
// only from a derivative peak clipped the first part of a slow ramp and made
// a six-second crescendo look abrupt.  The range now starts in the settled low
// window and ends inside the settled high window.
inline bool transitionSpan(const std::vector<double>& levels, double low, double high,
                           std::size_t from, std::size_t to, double& span) {
    const double lowEnergy = energy(low), highEnergy = energy(high);
    const double q10 = levelFromEnergy(lowEnergy + 0.10 * (highEnergy - lowEnergy));
    const double q90 = levelFromEnergy(lowEnergy + 0.90 * (highEnergy - lowEnergy));
    const double first = crossingTime(levels, q10, true, from, to);
    const double second = crossingTime(levels, q90, true, from, to);
    if (!std::isfinite(first) || !std::isfinite(second)) return false;
    span = second - first;
    return true;
}

struct Texture {
    double crestDb = 0.0;
    std::array<double, 4> bands{};
};

inline bool texture(const Audio& audio, Filter& fft, double from, double to, Texture& result) {
    const auto frames = audio.size() / 2;
    const auto first = static_cast<std::size_t>(std::clamp(std::floor(from * rate), 0.0, double(frames)));
    const auto last = static_cast<std::size_t>(std::clamp(std::floor(to * rate), 0.0, double(frames)));
    if (last <= first || last - first < static_cast<std::size_t>(rate * 2) ||
        double(last - first) / rate < 1.8 || frames < N) return false;
    float meanSquare = 0.0f, peak = 0.0f;
    vDSP_measqv(audio.data() + 2 * first, 1, &meanSquare, 2 * (last - first));
    vDSP_maxmgv(audio.data() + 2 * first, 1, &peak, 2 * (last - first));
    if (!(meanSquare > 1e-20f) || !(peak > 0.0f)) return false;
    result.crestDb = 20.0 * std::log10(double(peak)) - 10.0 * std::log10(double(meanSquare));

    std::array<double, 4> energyByBand{};
    double total = 0.0;
    int used = 0;
    const std::size_t step = 4800;
    for (std::size_t frame = first; frame + N <= last; frame += step) {
        for (int channel = 0; channel < 2; channel++) {
            fft.transform(audio, int(frame), channel);
            for (int bin = 1; bin < bins; bin++) {
                const double power = double(fft.re[bin]) * fft.re[bin] + double(fft.im[bin]) * fft.im[bin];
                total += power;
                if (bin <= 10) energyByBand[0] += power;          // below about 250 Hz
                else if (bin <= 85) energyByBand[1] += power;     // 250 Hz to 2 kHz
                else if (bin <= 341) energyByBand[2] += power;    // 2 to 8 kHz
                else energyByBand[3] += power;                    // above 8 kHz
            }
        }
        used++;
    }
    if (!used || !(total > 1e-20)) return false;
    for (std::size_t i = 0; i < result.bands.size(); i++)
        result.bands[i] = 10.0 * std::log10(std::max(1e-20, energyByBand[i] / total));
    return true;
}

inline bool sameContent(const Audio& audio, Filter& fft, double onset, double duration,
                        std::string& reason) {
    const double preFrom = std::max(0.0, onset - 5.0);
    const double preTo = onset - 0.5;
    const double postFrom = onset + 3.4;
    const double postTo = std::min(duration, onset + 6.0);
    Texture pre, post;
    if (preTo - preFrom < 1.8 || postTo - postFrom < 1.8 ||
        !texture(audio, fft, preFrom, preTo, pre) || !texture(audio, fft, postFrom, postTo, post)) {
        reason = "判定に使える音質区間を確保できません";
        return false;
    }
    for (std::size_t band = 0; band < pre.bands.size(); band++) {
        // A change in an effectively empty band (for example, the numerical
        // and quantisation floor around a pure synthetic tone) is not meaningful.
        if (pre.bands[band] < -65.0 && post.bands[band] < -65.0) continue;
        if (std::abs(post.bands[band] - pre.bands[band]) > 3.0) {
            reason = "前後で帯域バランスが大きく変わっています";
            return false;
        }
    }
    if (std::abs(post.crestDb - pre.crestDb) > 3.0) {
        reason = "前後で音の密度が大きく変わっています";
        return false;
    }
    return true;
}

inline bool earlierComparableHigh(const std::vector<double>& levels, double occurrence, double high) {
    // Six-second stable windows before the occurrence.  If the track already
    // reached this level, a later independent return is treated as deliberate
    // dynamics.  Continuations after a temporary dip inside an accepted rise
    // do not go through this function.
    const long long latestEnd = static_cast<long long>(
        std::floor((occurrence - minStableSeconds - 0.2) / hopSeconds + 1e-6)) - 1;
    const long long earliestEnd = static_cast<long long>(shortTermSamples - 1 + stableSamples - 1);
    for (long long end = earliestEnd; end <= latestEnd; end += 5) {
        const auto start = static_cast<std::size_t>(end - static_cast<long long>(stableSamples) + 1);
        double center = 0.0, deviation = 0.0;
        if (!windowStats(levels, start, stableSamples, center, deviation)) continue;
        if (deviation <= stableSpreadLu && std::abs(center - high) <= 1.2) return true;
    }
    return false;
}

struct FallTiming {
    bool hasLower = false;
    bool hasEnd = false;
    StableWindow lower;
    double highEnd = std::numeric_limits<double>::quiet_NaN();
};

struct GradualFallTiming {
    bool hasEnd = false;
    double highEnd = std::numeric_limits<double>::quiet_NaN();
};

inline double medianOfRange(const std::vector<double>& levels, std::size_t from, std::size_t to) {
    std::vector<double> values;
    for (std::size_t i = from; i <= to && i < levels.size(); i++)
        if (validLevel(levels[i])) values.push_back(levels[i]);
    return values.empty() ? std::numeric_limits<double>::quiet_NaN() : median(values);
}

// Fallback for a fade/silence where no settled lower plateau exists.  The
// search still uses 100 ms indices and never treats an empty range beyond the
// last sample as evidence that the high state ended.
inline bool fallbackHighEnd(const std::vector<double>& levels, std::size_t highStart,
                            double high, double rise, double& highEnd) {
    if (levels.empty()) return false;
    highStart = std::min(highStart, levels.size() - 1);
    const double releaseThreshold = std::clamp(std::abs(rise) * 0.35, 2.0, 3.0);
    for (std::size_t i = highStart; i < levels.size(); i++) {
        const auto future = medianOfRange(levels, i, std::min(levels.size() - 1, i + stableSamples - 1));
        const bool fell = !std::isfinite(future) || future <= high - releaseThreshold;
        if (!fell) continue;
        std::size_t crossing = i;
        for (std::size_t probe = i; probe <= std::min(levels.size() - 1, i + 70); probe++) {
            const bool stillHigh = validLevel(levels[probe]) && levels[probe] > high - releaseThreshold;
            if (stillHigh) continue;
            const auto after = medianOfRange(levels, probe,
                                             std::min(levels.size() - 1, probe + stableSamples - 1));
            if (!std::isfinite(after) || after <= high - releaseThreshold) {
                crossing = probe;
                break;
            }
        }
        const std::size_t backLimit = std::max(highStart, crossing > 150 ? crossing - 150 : 0);
        for (std::size_t back = crossing + 1; back-- > backLimit;) {
            if (validLevel(levels[back]) && levels[back] >= high - 0.5) {
                highEnd = timeAt(back);
                return true;
            }
        }
        highEnd = timeAt(crossing) - shortTermSeconds / 2.0;
        return true;
    }
    return false;
}

inline FallTiming fallTiming(const std::vector<double>& levels,
                             const std::pair<std::size_t, std::size_t>& fallGroup,
                             std::size_t highStart, double high, double rise) {
    FallTiming timing;
    if (levels.size() >= valleySamples) {
        const std::size_t from = fallGroup.second + 1;
        if (from < levels.size()) {
            const std::size_t lastStart = std::min(levels.size() - valleySamples,
                                                   from + valleyLookaheadSamples);
            const auto lower = findStableForward(levels, from, valleySamples, stableSpreadLu, lastStart);
            if (lower.found && lower.median < high - 0.25) {
                const double target = energyMidpointDb(high, lower.median);
                const std::size_t searchFrom = std::max(
                    highStart, fallGroup.first > derivativeHalfSamples
                                   ? fallGroup.first - derivativeHalfSamples * 2 : 0);
                const double fallMid = crossingTime(levels, target, false, searchFrom, lower.end);
                if (std::isfinite(fallMid)) {
                    timing.hasLower = true;
                    timing.hasEnd = true;
                    timing.lower = lower;
                    timing.highEnd = fallMid - shortTermSeconds / 2.0;
                    return timing;
                }
            }
        }
    }
    double end = 0.0;
    if (fallbackHighEnd(levels, highStart, high, rise, end)) {
        timing.hasEnd = true;
        timing.highEnd = end;
    }
    return timing;
}

// A slow ramp down can fall below the abrupt derivative threshold while still
// returning fully to the pre-rise baseline.  This fallback is used only after
// all abrupt falls are processed (or when none exist), and requires the level
// to stay near the baseline instead of merely dipping partway and recovering.
inline GradualFallTiming gradualFallTiming(const std::vector<double>& levels, std::size_t highStart,
                                           double low, double high, double rise) {
    GradualFallTiming timing;
    const double returnMargin = std::clamp(std::abs(rise) * 0.25, 1.0, 2.0);
    const double baselineThreshold = low + returnMargin;
    for (std::size_t i = highStart; i < levels.size(); i++) {
        if (validLevel(levels[i]) && levels[i] > baselineThreshold) continue;
        // Require a full 1.0 s confirmation window inside the array.  A short
        // fractional snippet or silence at the very end must not look like a
        // sustained return to the baseline.
        if (i + baselineConfirmSamples > levels.size()) continue;
        bool sustained = true;
        for (std::size_t j = 1; j < baselineConfirmSamples; j++) {
            if (validLevel(levels[i + j]) && levels[i + j] > baselineThreshold) {
                sustained = false;
                break;
            }
        }
        if (!sustained) continue;
        const double fallMid = lastDownwardCrossing(
            levels, energyMidpointDb(high, low), highStart, i + 1);
        if (!std::isfinite(fallMid)) continue;
        timing.hasEnd = true;
        timing.highEnd = fallMid - shortTermSeconds / 2.0;
        return timing;
    }
    return timing;
}

// Keep the accepted baseline through a dip that did not return near it, but
// only when the track later reaches the elevated level again.  A real drop
// chorus or fade reaches the lower threshold first and releases the correction.
inline bool returnToHighBeforeBaseline(const std::vector<double>& levels, std::size_t from,
                                       double high, double baselineThreshold, double rise,
                                       StableWindow& returned) {
    const double highThreshold = high - std::clamp(std::abs(rise) * 0.20, 0.8, 1.2);
    for (std::size_t i = from; i < levels.size(); i++) {
        double center = 0.0, deviation = 0.0;
        if (windowStats(levels, i, baselineConfirmSamples, center, deviation) &&
            deviation <= stableSpreadLu && center <= baselineThreshold) return false;
        if (windowStats(levels, i, highReturnSamples, center, deviation) &&
            deviation <= stableSpreadLu && center >= highThreshold) {
            returned = {true, i, i + highReturnSamples - 1, center, deviation};
            return true;
        }
    }
    return false;
}

// Walk the uncorrected signal from the accepted high plateau.  Partial dips
// stay inside the same corrected region; the segment ends only at a confirmed
// return near the pre-rise baseline, a fade, or the end of the track.
inline bool resolveRelease(const std::vector<double>& levels,
                           const std::vector<std::pair<std::size_t, std::size_t>>& fallGroups,
                           std::size_t firstFall, std::size_t highStart,
                           double low, double high, double rise, double& endSeconds) {
    std::size_t groupIndex = firstFall;
    std::size_t plateauStart = highStart;
    while (groupIndex < fallGroups.size()) {
        const auto timing = fallTiming(levels, fallGroups[groupIndex], plateauStart, high, rise);
        if (!timing.hasEnd) break;
        if (!timing.hasLower) {
            endSeconds = timing.highEnd - 0.25;
            return true;
        }
        const double returnMargin = std::clamp(std::abs(rise) * 0.25, 1.0, 2.0);
        const double baselineThreshold = low + returnMargin;
        if (timing.lower.median <= baselineThreshold) {
            endSeconds = timing.highEnd - 0.25;
            return true;
        }
        StableWindow returned;
        if (returnToHighBeforeBaseline(levels, timing.lower.start, high, baselineThreshold, rise, returned)) {
            plateauStart = returned.start;
            const auto next = std::upper_bound(
                fallGroups.begin(), fallGroups.end(), returned.start,
                [](std::size_t value, const std::pair<std::size_t, std::size_t>& group) {
                    return value < group.first;
                });
            groupIndex = static_cast<std::size_t>(next - fallGroups.begin());
            continue;
        }
        endSeconds = timing.highEnd - 0.25;
        return true;
    }
    const auto gradual = gradualFallTiming(levels, plateauStart, low, high, rise);
    if (gradual.hasEnd) {
        endSeconds = gradual.highEnd - 0.25;
        return true;
    }
    return false;
}

struct Candidate {
    double onset = 0.0;
    double low = 0.0;
    double high = 0.0;
    double rise = 0.0;
    std::size_t highWindowStart = 0;
    std::size_t firstFall = npos;
    bool repeated = false;
    std::string skipCode;
    std::string skipText;
};

} // namespace detail

// levels[i] is the 3-second short-term loudness at (i + 1) * 0.1 s.  Invalid
// samples (the first 3 s, silence, and non-finite output) are stored as NaN.
inline Summary analyzeSteps(const Audio& audio, const std::vector<double>& levels) {
    using namespace detail;
    Summary summary;
    if (audio.empty() || audio.size() % 2 != 0 || levels.empty())
        throw std::runtime_error("曲内音量補正を解析できません");
    const double duration = double(audio.size() / 2) / rate;
    if (duration < 2 * minStableSeconds + 0.2) {
        summary.reason = "too-short";
        summary.reasonText = "短すぎる曲";
        return summary;
    }

    const auto riseGroups = derivativeGroups(levels, true);
    const auto fallGroups = derivativeGroups(levels, false);
    std::vector<Candidate> candidates;
    std::string skipped;
    std::string skippedText;
    auto rememberSkip = [&](const std::string& code, const std::string& text) {
        if (skipped.empty()) {
            skipped = code;
            skippedText = text;
        }
    };

    for (const auto& riseGroup : riseGroups) {
        const auto before = findStableBackward(levels, riseGroup.first, stableSamples,
                                               stableSpreadLu, preLookbackSamples);
        if (!before.found) {
            rememberSkip("not-sustained", "変化の前後に比較できる区間がない");
            continue;
        }
        const auto fallIt = std::lower_bound(
            fallGroups.begin(), fallGroups.end(), riseGroup.second,
            [](const std::pair<std::size_t, std::size_t>& group, std::size_t value) {
                return group.first < value;
            });
        const std::size_t firstFall = static_cast<std::size_t>(fallIt - fallGroups.begin());
        std::size_t lastPostStart = npos;
        if (firstFall < fallGroups.size()) {
            if (fallGroups[firstFall].first < highPlateauSamples - 1) continue;
            lastPostStart = fallGroups[firstFall].first - (highPlateauSamples - 1);
        }
        const auto after = findStableForward(levels, riseGroup.second, highPlateauSamples,
                                             stableSpreadLu, lastPostStart);
        if (!after.found) {
            rememberSkip("not-sustained", "上がった状態が6秒以上続く区間として確認できない");
            continue;
        }
        const double low = before.median, high = after.median, rise = high - low;
        if (!(rise > onsetThresholdLu)) {
            rememberSkip("no-candidate", "該当箇所なし");
            continue;
        }
        double span = 0.0;
        if (!transitionSpan(levels, low, high, before.start, after.end, span) || span > 4.5) {
            rememberSkip("gradual", "ゆっくりした盛り上がりとして見送り");
            continue;
        }
        const double riseMid = crossingTime(levels, energyMidpointDb(low, high), true,
                                            before.end, after.end);
        if (!std::isfinite(riseMid)) {
            rememberSkip("not-sustained", "変化の開始時刻を確認できない");
            continue;
        }
        const double onset = riseMid - shortTermSeconds / 2.0;
        if (low < quietIntroLevel) {
            const auto prior = valuesInRange(levels, shortTermSeconds, onset - minStableSeconds - 0.1);
            const bool atOpening = prior.empty() ||
                std::all_of(prior.begin(), prior.end(), [&](double v) { return v <= low + 2.0; });
            if (atOpening) {
                rememberSkip("quiet-intro", "静かな導入部からの立ち上がりとして見送り");
                continue;
            }
        }

        double highEnd = duration;
        if (firstFall < fallGroups.size()) {
            const auto timing = fallTiming(levels, fallGroups[firstFall], after.start, high, rise);
            if (!timing.hasEnd) {
                rememberSkip("not-sustained", "上がった状態の終わりを確認できない");
                continue;
            }
            highEnd = timing.highEnd;
        } else {
            const auto gradual = gradualFallTiming(levels, after.start, low, high, rise);
            if (gradual.hasEnd) highEnd = gradual.highEnd;
        }
        const double sustained = roundedTenths(highEnd - onset);
        if (sustained + 1e-6 < minStableSeconds) {
            rememberSkip("not-sustained", "上がった状態が6秒以上続く区間として確認できない");
            continue;
        }

        Candidate candidate;
        candidate.onset = onset;
        candidate.low = low;
        candidate.high = high;
        candidate.rise = rise;
        candidate.highWindowStart = after.start;
        candidate.firstFall = firstFall < fallGroups.size() ? firstFall : npos;
        candidates.push_back(candidate);
    }

    // The same rise from a similar quiet level to a similar high level is a
    // repeated musical shape.  Protect both occurrences, not only the later one.
    for (std::size_t i = 0; i < candidates.size(); i++) {
        for (std::size_t j = i + 1; j < candidates.size(); j++) {
            if (candidates[j].onset - candidates[i].onset < 8.0) continue;
            if (std::abs(candidates[i].low - candidates[j].low) > 1.5 ||
                std::abs(candidates[i].high - candidates[j].high) > 1.5 ||
                std::abs(candidates[i].rise - candidates[j].rise) > 1.5) continue;
            candidates[i].repeated = true;
            candidates[j].repeated = true;
        }
    }
    Filter textureFFT;
    std::string candidateSkip;
    std::string candidateSkipText;
    auto rememberCandidateSkip = [&](const Candidate& candidate) {
        if (candidateSkip.empty() && !candidate.skipCode.empty()) {
            candidateSkip = candidate.skipCode;
            candidateSkipText = candidate.skipText;
        }
    };
    for (auto& candidate : candidates) {
        if (candidate.repeated) {
            candidate.skipCode = "repeated-dynamics";
            candidate.skipText = "同程度の盛り上がりの繰り返しとして見送り";
            rememberCandidateSkip(candidate);
            continue;
        }
        if (earlierComparableHigh(levels, candidate.onset, candidate.high)) {
            candidate.skipCode = "earlier-comparable-high";
            candidate.skipText = "以前に同じくらいの音量へ達しているため見送り";
            rememberCandidateSkip(candidate);
            continue;
        }
        std::string reason;
        if (!sameContent(audio, textureFFT, candidate.onset, duration, reason)) {
            candidate.skipCode = "content-change";
            candidate.skipText = reason;
            rememberCandidateSkip(candidate);
            continue;
        }
        const double reduction = std::min(maxReductionDb, std::max(0.0, candidate.rise - onsetThresholdLu));
        if (!(reduction > 0.0) || !std::isfinite(reduction)) {
            candidate.skipCode = "no-candidate";
            candidate.skipText = "該当箇所なし";
            rememberCandidateSkip(candidate);
            continue;
        }
        Segment segment;
        segment.startSeconds = std::max(0.0, candidate.onset);
        segment.reductionDb = reduction;
        segment.riseLu = candidate.rise;
        double release = 0.0;
        if (resolveRelease(levels, fallGroups, candidate.firstFall, candidate.highWindowStart,
                           candidate.low, candidate.high, candidate.rise, release)) {
            segment.endSeconds = std::clamp(release, segment.startSeconds + attackRampSeconds, duration);
            segment.heldToEnd = false;
        } else {
            segment.endSeconds = duration;
            segment.heldToEnd = true;
        }
        summary.segments.push_back(segment);
    }

    if (summary.segments.empty()) {
        summary.reason = !candidateSkip.empty() ? candidateSkip : (skipped.empty() ? "no-candidate" : skipped);
        summary.reasonText = !candidateSkip.empty() ? candidateSkipText :
            (skippedText.empty() ? "該当箇所なし" : skippedText);
        return summary;
    }
    std::sort(summary.segments.begin(), summary.segments.end(), [](const Segment& a, const Segment& b) {
        return a.startSeconds < b.startSeconds;
    });
    // The reported maximum is the effective peak of the summed envelope, not
    // an individual step that could be stacked above 3 dB.
    double effective = 0.0;
    for (const auto& point : summary.segments) {
        for (const double probe : {point.startSeconds, point.startSeconds + attackRampSeconds}) {
            double total = 0.0;
            for (const auto& other : summary.segments) {
                if (probe < other.startSeconds || probe >= other.endSeconds) continue;
                total += other.reductionDb;
            }
            effective = std::max(effective, std::min(maxReductionDb, total));
        }
    }
    summary.applied = true;
    summary.maxReductionDb = effective;
    return summary;
}

namespace detail {

struct SustainedResult {
    bool applied = false;
    double strength = 0.0;
    double medianRiseLu = 0.0;
    std::vector<float> envelope;
    std::vector<Segment> segments;
};

// Continuous Layer 1 gain at a point in time.  The renderer uses the same
// window shapes per sample, so Layer 2 can inspect the residual loudness
// without carrying another full PCM copy.
inline double stepReductionAt(const std::vector<Segment>& segments, double time) {
    double total = 0.0;
    for (const auto& segment : segments) {
        if (segment.kind != "step") continue;
        if (time <= segment.startSeconds || time >= segment.endSeconds) continue;
        double shape = 1.0;
        if (time < segment.startSeconds + attackRampSeconds)
            shape = std::min(shape, ramp((time - segment.startSeconds) / attackRampSeconds, 0.0, 1.0));
        if (!segment.heldToEnd && time > segment.endSeconds - releaseRampSeconds)
            shape = std::min(shape, ramp((segment.endSeconds - time) / releaseRampSeconds, 0.0, 1.0));
        total += segment.reductionDb * shape;
    }
    return std::clamp(total, 0.0, maxReductionDb);
}

// Layer 2 stores its dB envelope at the same 100 ms centre-time indices used
// by the prototype.  Audio time t maps to index (10*t + 14), which is the
// centre of the 3-second short-term window rather than its trailing edge.
inline double sustainedReductionAt(const std::vector<float>& envelope, double seconds) {
    if (envelope.empty()) return 0.0;
    const double position = seconds * 10.0 + 14.0;
    if (position <= 0.0) return std::clamp(double(envelope.front()), 0.0, 1.5);
    const auto index = static_cast<std::size_t>(position);
    if (index >= envelope.size()) return std::clamp(double(envelope.back()), 0.0, 1.5);
    const auto next = std::min(index + 1, envelope.size() - 1);
    const double fraction = position - double(index);
    return std::clamp(double(envelope[index]) + (double(envelope[next]) - envelope[index]) * fraction,
                      0.0, 1.5);
}

inline std::vector<double> residualAfterSteps(const std::vector<double>& levels,
                                               const std::vector<Segment>& segments,
                                               std::vector<double>* stepAtCenter = nullptr) {
    std::vector<double> residual(levels.size(), std::numeric_limits<double>::quiet_NaN());
    if (stepAtCenter) stepAtCenter->assign(levels.size(), 0.0);
    for (std::size_t i = 0; i < levels.size(); i++) {
        if (!std::isfinite(levels[i])) continue;
        const double center = (double(i) + 1.0) * hopSeconds - shortTermSeconds / 2.0;
        const double step = stepReductionAt(segments, center);
        residual[i] = levels[i] - step;
        if (stepAtCenter) (*stepAtCenter)[i] = step;
    }
    return residual;
}

// Long-term late-half lift detector, ported from the 18-track prototype.
// It compares the 10-45% and 55-90% windows of the post-step residual, then
// builds an 8-second Hann-shaped envelope only over >=20 s high runs.  A
// sustained region that reaches the final audio sample is held to the end.
inline SustainedResult analyzeSustained(const std::vector<double>& levels,
                                        const std::vector<double>& stepAtCenter,
                                        double duration) {
    SustainedResult result;
    const std::size_t n = levels.size();
    if (n < 600 || duration + 1e-6 < 60.0) return result;

    auto percentileSet = [&](std::size_t from, std::size_t to, double& p25,
                             double& p50, double& p80, std::size_t& validCount) {
        from = std::min(from, n);
        to = std::min(to, n);
        std::vector<double> values;
        values.reserve(to > from ? to - from : 0);
        for (std::size_t i = from; i < to; i++)
            if (std::isfinite(levels[i])) values.push_back(levels[i]);
        validCount = values.size();
        if (values.empty()) {
            p25 = p50 = p80 = std::numeric_limits<double>::quiet_NaN();
            return;
        }
        p25 = quantile(values, 0.25);
        p50 = quantile(values, 0.50);
        p80 = quantile(values, 0.80);
    };
    auto enough = [](std::size_t valid, std::size_t count) {
        return count > 0 && valid >= 60 && valid * 4 >= count * 3;
    };

    const std::size_t earlyBegin = static_cast<std::size_t>(std::llround(0.10 * double(n)));
    const std::size_t earlyEnd = static_cast<std::size_t>(std::llround(0.45 * double(n)));
    const std::size_t lateBegin = static_cast<std::size_t>(std::llround(0.55 * double(n)));
    const std::size_t lateEnd = static_cast<std::size_t>(std::llround(0.90 * double(n)));
    double e25 = 0.0, e50 = 0.0, e80 = 0.0, l25 = 0.0, l50 = 0.0, l80 = 0.0;
    std::size_t earlyValid = 0, lateValid = 0;
    percentileSet(earlyBegin, earlyEnd, e25, e50, e80, earlyValid);
    percentileSet(lateBegin, lateEnd, l25, l50, l80, lateValid);
    if (!enough(earlyValid, earlyEnd > earlyBegin ? earlyEnd - earlyBegin : 0) ||
        !enough(lateValid, lateEnd > lateBegin ? lateEnd - lateBegin : 0) ||
        !std::isfinite(e50) || !std::isfinite(e80) || !std::isfinite(l50) || !std::isfinite(l80))
        return result;
    if (e50 < -26.0) return result;

    const double lowerRise = l25 - e25;
    const double medianRise = l50 - e50;
    const double highRise = l80 - e80;
    const double strength = std::min({1.5, (medianRise - 2.0) * 0.5, highRise - 1.0});
    if (medianRise <= 2.0 || highRise <= 2.0 || lowerRise < 1.0 || strength < 0.2)
        return result;

    std::vector<double> smooth(n, std::numeric_limits<double>::quiet_NaN());
    for (std::size_t i = 0; i < n; i++) {
        std::vector<double> window;
        window.reserve(201);
        const long long center = static_cast<long long>(i);
        for (long long j = center - 100; j <= center + 100; j++) {
            if (j < 0 || j >= static_cast<long long>(n)) window.push_back(-80.0);
            else if (std::isfinite(levels[static_cast<std::size_t>(j)]))
                window.push_back(levels[static_cast<std::size_t>(j)]);
        }
        smooth[i] = median(window);
    }

    const double startGuard = double(n) * 0.04;
    std::vector<unsigned char> high(n, 0);
    for (std::size_t i = 0; i < n; i++) {
        const double centerTime = (double(i) + 1.0) * hopSeconds - shortTermSeconds / 2.0;
        if (centerTime >= startGuard && std::isfinite(smooth[i]) && smooth[i] >= e80 + 0.5)
            high[i] = 1;
    }

    const auto originalHigh = high;
    for (std::size_t i = 0; i < n;) {
        if (originalHigh[i]) {
            i++;
            continue;
        }
        const std::size_t begin = i;
        while (i < n && !originalHigh[i]) i++;
        if (begin > 0 && i < n && i - begin < 80)
            std::fill(high.begin() + static_cast<std::ptrdiff_t>(begin),
                      high.begin() + static_cast<std::ptrdiff_t>(i), 1);
    }

    // The 20-second median smooth can extend the shoulders of a short chorus.
    // Require a genuine high-level run of at least 20 seconds before building
    // the mask, so a brief late chorus is not treated as a sustained shift.
    const double strictThreshold = std::max(e80 + 0.5, l50 - 1.0);
    std::vector<unsigned char> strictHigh(n, 0);
    for (std::size_t i = 0; i < n; i++) {
        const double centerTime = (double(i) + 1.0) * hopSeconds - shortTermSeconds / 2.0;
        if (centerTime >= startGuard && std::isfinite(levels[i]) && levels[i] >= strictThreshold)
            strictHigh[i] = 1;
    }
    const auto originalStrict = strictHigh;
    for (std::size_t i = 0; i < n;) {
        if (originalStrict[i]) {
            i++;
            continue;
        }
        const std::size_t begin = i;
        while (i < n && !originalStrict[i]) i++;
        if (begin > 0 && i < n && i - begin < 80)
            std::fill(strictHigh.begin() + static_cast<std::ptrdiff_t>(begin),
                      strictHigh.begin() + static_cast<std::ptrdiff_t>(i), 1);
    }
    bool hasLongHighRun = false;
    for (std::size_t i = 0; i < n;) {
        if (!strictHigh[i]) {
            i++;
            continue;
        }
        const std::size_t begin = i;
        while (i < n && strictHigh[i]) i++;
        if (i - begin >= 200) {
            hasLongHighRun = true;
            break;
        }
    }
    if (!hasLongHighRun) return result;

    std::vector<unsigned char> mask(n, 0);
    for (std::size_t i = 0; i < n;) {
        if (!high[i]) {
            i++;
            continue;
        }
        const std::size_t begin = i;
        while (i < n && high[i]) i++;
        if (i - begin >= 200)
            std::fill(mask.begin() + static_cast<std::ptrdiff_t>(begin),
                      mask.begin() + static_cast<std::ptrdiff_t>(i), 1);
    }
    for (std::size_t i = 0; i < n; i++)
        if (!std::isfinite(levels[i]) || levels[i] < e50 - 1.5) mask[i] = 0;
    // The residual comparison prevents Layer 1 from masquerading as a late
    // sustained lift.  In addition, do not charge Layer 2 a second time where
    // the abrupt-step layer is already active; its Hann ramp can still overlap
    // the boundary, where the combined 3 dB cap applies.
    for (std::size_t i = 0; i < n && i < stepAtCenter.size(); i++)
        if (stepAtCenter[i] > 0.02) mask[i] = 0;
    if (std::none_of(mask.begin(), mask.end(), [](unsigned char value) { return value != 0; }))
        return result;

    const bool heldMask = mask.back() != 0;
    constexpr std::size_t radius = 40;
    const std::size_t lastAudioK = static_cast<std::size_t>(std::ceil(duration * 10.0 + 1e-6)) + 14;
    const std::size_t lastEnvelopeK = lastAudioK + 1;
    const std::size_t extendedSize = lastEnvelopeK + radius + 2;
    std::vector<unsigned char> extended(extendedSize, 0);
    for (std::size_t i = 0; i < std::min(n, extendedSize); i++) extended[i] = mask[i];
    if (heldMask)
        for (std::size_t i = n; i < extendedSize; i++) extended[i] = 1;

    std::array<double, 81> hann{};
    double hannSum = 0.0;
    for (std::size_t i = 0; i < hann.size(); i++) {
        hann[i] = 0.5 - 0.5 * std::cos(2.0 * M_PI * double(i) / 80.0);
        hannSum += hann[i];
    }
    std::vector<float> envelope(lastEnvelopeK + 1, 0.0f);
    for (std::size_t k = 0; k <= lastEnvelopeK; k++) {
        double sum = 0.0;
        for (std::size_t j = 0; j < hann.size(); j++) {
            const long long maskIndex = static_cast<long long>(k) +
                static_cast<long long>(j) - static_cast<long long>(radius);
            if (maskIndex >= 0 && maskIndex < static_cast<long long>(extended.size()) &&
                extended[static_cast<std::size_t>(maskIndex)])
                sum += hann[j];
        }
        envelope[k] = static_cast<float>(strength * sum / hannSum);
    }

    constexpr std::size_t firstAudioK = 14;
    for (std::size_t k = firstAudioK; k <= lastAudioK;) {
        if (envelope[k] <= 0.1f) {
            k++;
            continue;
        }
        const std::size_t begin = k;
        while (k <= lastAudioK && envelope[k] > 0.1f) k++;
        const std::size_t end = k - 1;
        Segment segment;
        segment.startSeconds = std::max(0.0, (double(begin) - double(firstAudioK)) * hopSeconds);
        segment.endSeconds = std::min(duration,
                                      (double(end) - double(firstAudioK)) * hopSeconds);
        segment.reductionDb = strength;
        segment.riseLu = medianRise;
        segment.kind = "sustained";
        segment.heldToEnd = heldMask && end >= lastAudioK;
        if (segment.heldToEnd) segment.endSeconds = duration;
        if (segment.endSeconds > segment.startSeconds) result.segments.push_back(segment);
    }
    if (result.segments.empty()) return result;
    result.applied = true;
    result.strength = strength;
    result.medianRiseLu = medianRise;
    result.envelope = std::move(envelope);
    return result;
}

} // namespace detail

// Combine the abrupt-step layer with the long-term sustained layer.  Layer 2
// is evaluated on the residual after Layer 1's gain.  No-effect Layer 2
// regions are omitted, and the effective envelope is always capped at 3 dB.
inline Summary analyze(const Audio& audio, const std::vector<double>& levels) {
    using namespace detail;
    Summary steps = analyzeSteps(audio, levels);
    const double duration = double(audio.size() / 2) / rate;
    if (duration + 1e-6 < 60.0 || levels.size() < 600) return steps;

    std::vector<double> stepAtCenter;
    const auto residual = residualAfterSteps(levels, steps.segments, &stepAtCenter);
    auto sustained = analyzeSustained(residual, stepAtCenter, duration);
    if (!sustained.applied) return steps;

    std::vector<Segment> kept;
    for (const auto& candidate : sustained.segments) {
        double maxExtra = 0.0;
        for (double t = candidate.startSeconds; t <= candidate.endSeconds + 0.05; t += 0.05) {
            const double step = stepReductionAt(steps.segments, t);
            const double total = std::min(maxReductionDb,
                                          step + sustainedReductionAt(sustained.envelope, t));
            maxExtra = std::max(maxExtra, total - step);
        }
        if (maxExtra > 0.02) kept.push_back(candidate);
    }
    if (kept.empty()) return steps;

    Summary combined = steps;
    combined.segments.insert(combined.segments.end(), kept.begin(), kept.end());
    combined.applied = true;
    combined.reason.clear();
    combined.reasonText.clear();
    combined.sustainedEnvelope = std::move(sustained.envelope);
    std::stable_sort(combined.segments.begin(), combined.segments.end(),
                     [](const Segment& a, const Segment& b) {
                         if (a.startSeconds != b.startSeconds) return a.startSeconds < b.startSeconds;
                         return a.kind < b.kind;
                     });
    double effective = 0.0;
    for (double t = 0.0; t <= duration + 0.05; t += 0.05) {
        const double step = stepReductionAt(combined.segments, t);
        const double total = std::min(maxReductionDb,
                                      step + sustainedReductionAt(combined.sustainedEnvelope, t));
        effective = std::max(effective, total);
    }
    combined.maxReductionDb = effective;
    return combined;
}

// Apply the already-decided common gain.  This function does not analyze the
// input again, so a matched album's common target is never based on a stale
// pre-correction measurement.
inline Audio render(const Audio& input, const Summary& summary) {
    if (input.empty() || input.size() % 2 != 0) throw std::runtime_error("曲内音量補正の音声が不正です");
    if (!summary.applied || summary.segments.empty()) return input;
    const auto frames = input.size() / 2;
    const double duration = double(frames) / rate;
    std::vector<double> envelope(frames, 0.0);
    for (const auto& segment : summary.segments) {
        if (segment.kind != "step") continue;
        if (!std::isfinite(segment.startSeconds) || !std::isfinite(segment.endSeconds) ||
            !std::isfinite(segment.reductionDb) || segment.startSeconds < 0.0 ||
            segment.endSeconds > duration + 1e-6 || segment.endSeconds <= segment.startSeconds ||
            segment.reductionDb < 0.0 || segment.reductionDb > maxReductionDb + 1e-9)
            throw std::runtime_error("曲内音量補正のゲインが不正です");
        const auto start = static_cast<std::size_t>(std::clamp(std::llround(segment.startSeconds * rate),
                                                              0LL, static_cast<long long>(frames)));
        const auto end = static_cast<std::size_t>(std::clamp(std::llround(segment.endSeconds * rate),
                                                            0LL, static_cast<long long>(frames)));
        if (end <= start) continue;
        const auto attack = std::max<std::size_t>(1, static_cast<std::size_t>(attackRampSeconds * rate));
        const auto release = std::max<std::size_t>(1, static_cast<std::size_t>(releaseRampSeconds * rate));
        for (auto i = start; i < end; i++) {
            double shape = 1.0;
            if (i - start < attack) shape = std::min(shape, ramp(double(i - start) / attack, 0.0, 1.0));
            if (!segment.heldToEnd && end - i <= release)
                shape = std::min(shape, ramp(double(end - 1 - i) / release, 0.0, 1.0));
            envelope[i] += segment.reductionDb * shape;
        }
    }
    if (!summary.sustainedEnvelope.empty()) {
        for (std::size_t i = 0; i < frames; i++)
            envelope[i] += detail::sustainedReductionAt(summary.sustainedEnvelope,
                                                        double(i) / rate);
    }
    for (auto value : envelope)
        if (!std::isfinite(value)) throw std::runtime_error("曲内音量補正のゲインが不正です");
    Audio output = input;
    for (std::size_t i = 0; i < frames; i++) {
        const double reduction = std::clamp(envelope[i], 0.0, maxReductionDb);
        if (reduction == 0.0) continue;
        const float gain = static_cast<float>(std::pow(10.0, -reduction / 20.0));
        output[2 * i] *= gain;
        output[2 * i + 1] *= gain;
    }
    if (!std::all_of(output.begin(), output.end(), [](float value) { return std::isfinite(value); }))
        throw std::runtime_error("曲内音量補正の出力が不正です");
    return output;
}

} // namespace intra
} // namespace chika
