#pragma once
// Blend the instrumental (separation) correction into a 2mix base path.
//
// `base` is the 2mix result (same requested options, separation removed).
// `input` is the pre-option 2mix, and `processed`/`original` are the
// instrumental stems before and after the separation-only corrections.
// Only samples where `processed - original` is non-zero form adoption ranges.
// Inside each range the result is cross-faded from base to
// input + (processed - original) over 50 ms at the edges.  Outside those
// ranges base is left bit-for-bit unchanged.  The helper reports the
// instrument-only change, the actual final change against input and the
// change caused by adoption itself as three separate quantities.

#include "StemRepair.hpp"
#include <algorithm>
#include <cmath>
#include <limits>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

namespace chika {
namespace stemBlend {

struct Result {
    bool ok = false;
    bool applied = false;
    std::string reason = "no-change";
    int adoptionRangeCount = 0;
    double adoptionSeconds = 0;
    double adoptionInfluenceSeconds = 0;
    double stemDeltaSeconds = 0;
    double changedFromInputSeconds = 0;
    double changedFromBaseSeconds = 0;
    long long changedFromInputFrames = 0;
    long long changedFromBaseFrames = 0;
    double maxSampleDelta = 0;
    double maxDeltaRmsDb = -120;
    double fadeSeconds = 0.05;
    std::vector<stemRepair::AdoptionRange> adoptionRanges;
};

inline Result apply(
    Audio& base,
    const Audio& input,
    const Audio& processed,
    const Audio& original,
    double fadeSeconds = 0.05
) {
    Result result;
    result.fadeSeconds = std::max(0.0, fadeSeconds);
    if (base.empty() || base.size() != input.size()
        || base.size() != processed.size() || base.size() != original.size()
        || base.size() % 2 != 0) {
        result.reason = "invalid-audio";
        return result;
    }
    for (float value : base)
        if (!std::isfinite(value)) { result.reason = "invalid-audio"; return result; }
    for (float value : input)
        if (!std::isfinite(value)) { result.reason = "invalid-audio"; return result; }
    for (float value : processed)
        if (!std::isfinite(value)) { result.reason = "invalid-audio"; return result; }
    for (float value : original)
        if (!std::isfinite(value)) { result.reason = "invalid-audio"; return result; }
    const size_t samples = base.size() / 2;
    for (size_t i = 0; i < base.size(); ++i) {
        const double delta = double(processed[i]) - double(original[i]);
        if (!std::isfinite(double(input[i]) + delta)) {
            result.reason = "invalid-audio";
            return result;
        }
    }

    struct Span { long long start = 0; long long end = 0; };
    std::vector<Span> spans;
    const long long gap = std::max<long long>(1, 48000 / 50); // 20 ms
    bool inRun = false;
    long long runStart = 0, last = 0;
    for (size_t n = 0; n < samples; ++n) {
        const size_t index = n * 2;
        const double dL = double(processed[index]) - double(original[index]);
        const double dR = double(processed[index + 1]) - double(original[index + 1]);
        if (dL != 0 || dR != 0) {
            if (!inRun) {
                runStart = static_cast<long long>(n);
                inRun = true;
            } else if (static_cast<long long>(n) - last - 1 > gap) {
                spans.push_back({runStart, last + 1});
                runStart = static_cast<long long>(n);
            }
            last = static_cast<long long>(n);
        }
    }
    if (inRun) spans.push_back({runStart, last + 1});
    for (const Span& span : spans) {
        const double seconds = double(span.end - span.start) / 48000.0;
        stemRepair::AdoptionRange range;
        range.startSeconds = double(span.start) / 48000.0;
        range.endSeconds = double(span.end) / 48000.0;
        range.influenceStartSeconds = range.startSeconds;
        range.influenceEndSeconds = range.endSeconds;
        result.adoptionRanges.push_back(range);
        result.adoptionSeconds += seconds;
        result.adoptionInfluenceSeconds += seconds;
        result.stemDeltaSeconds += seconds;
    }
    result.adoptionRangeCount = int(result.adoptionRanges.size());
    result.applied = false;
    result.changedFromBaseFrames = 0;
    if (!spans.empty()) {
        const long long requestedFade = std::max<long long>(
            1, static_cast<long long>(std::llround(result.fadeSeconds * 48000.0)));
        for (const Span& span : spans) {
            const long long length = span.end - span.start;
            const long long fade = std::min(requestedFade, length / 2);
            for (long long n = span.start; n < span.end; ++n) {
                double gate = 1.0;
                if (fade > 0 && n < span.start + fade) {
                    const double u = (double(n - span.start) + 0.5) / double(fade);
                    gate = 0.5 - 0.5 * std::cos(3.14159265358979323846
                                                * std::clamp(u, 0.0, 1.0));
                } else if (fade > 0 && n >= span.end - fade) {
                    const double u = (double(span.end - n) - 0.5) / double(fade);
                    gate = 0.5 - 0.5 * std::cos(3.14159265358979323846
                                                * std::clamp(u, 0.0, 1.0));
                }
                bool frameChanged = false;
                for (int channel = 0; channel < 2; ++channel) {
                    const size_t index = size_t(n) * 2 + size_t(channel);
                    const double candidate = double(input[index])
                        + (double(processed[index]) - double(original[index]));
                    const double old = double(base[index]);
                    const float value = float(old + gate * (candidate - old));
                    if (value != base[index]) frameChanged = true;
                    base[index] = value;
                }
                if (frameChanged) ++result.changedFromBaseFrames;
            }
        }
    }

    long long changedInputFrames = 0;
    double maxDelta = 0, deltaEnergy = 0, inputEnergy = 0;
    for (size_t n = 0; n < samples; ++n) {
        const size_t index = n * 2;
        bool frameChanged = false;
        for (int channel = 0; channel < 2; ++channel) {
            const size_t i = index + size_t(channel);
            const double d = double(base[i]) - double(input[i]);
            if (d != 0) frameChanged = true;
            maxDelta = std::max(maxDelta, std::abs(d));
            deltaEnergy += d * d;
            inputEnergy += double(input[i]) * double(input[i]);
        }
        if (frameChanged) ++changedInputFrames;
    }
    result.changedFromInputFrames = changedInputFrames;
    result.changedFromInputSeconds = double(changedInputFrames) / 48000.0;
    result.changedFromBaseSeconds = double(result.changedFromBaseFrames) / 48000.0;
    result.maxSampleDelta = maxDelta;
    result.maxDeltaRmsDb = inputEnergy > 0 && deltaEnergy > 0
        ? 10.0 * std::log10(deltaEnergy / inputEnergy) : -120.0;
    result.ok = true;
    result.applied = result.changedFromBaseFrames > 0;
    result.reason = result.applied ? "applied" : "no-change";
    return result;
}

} // namespace stemBlend
} // namespace chika
