#pragma once
// Full-track "リストア β" noise reduction.
//
// The decision layer is the v4 stage27 rule at 12-second windows every
// 4 seconds, including the same hysteresis (stage27_state.Smoother).  The
// audio layer never keeps a whole-track spectrogram or candidate audio in
// memory: each selected window is reduced on its own, and its weighted delta
// is added to a full-track copy of the input.  Window weights are normalized
// per sample so they always sum to one, including at the start and the tail.
#include "NoisePreview.hpp"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <functional>
#include <stdexcept>
#include <string>
#include <vector>

namespace chika {
namespace restore {

struct WindowDecision {
    std::size_t startFrame = 0;
    std::size_t frames = 0;
    std::string choice = "off";
    std::string state = "off";
    bool forcedOff = false;
    std::string transition = "initial";
    std::string reason;
};

struct Summary {
    bool applied = false;
    int windows = 0;
    int reducedWindows = 0;
    int offWindows = 0;
    int forcedOffWindows = 0;
    int weakWindows = 0;
    int vpWindows = 0;
    int switches = 0;
    std::vector<WindowDecision> decisions;
};

struct AudioWithSummary {
    Audio audio; // empty when applied is false
    Summary summary;
};

struct Smoother {
    std::string state;
    std::string pending;
    bool hasState = false;

    // The same transition rules as analysis/.../v4/scripts/stage27_state.py.
    std::string step(const std::string& choice, bool forced, std::string& transition) {
        if (forced) {
            state = "off";
            pending.clear();
            hasState = true;
            transition = "forced_off";
        } else if (!hasState) {
            state = choice;
            pending.clear();
            hasState = true;
            transition = "initial";
        } else if (choice == state) {
            pending.clear();
            transition = "same";
        } else if (pending == choice) {
            state = choice;
            pending.clear();
            transition = "switch";
        } else {
            pending = choice;
            transition = "pending";
        }
        return state;
    }
};

inline std::vector<std::size_t> windowStarts(std::size_t frames) {
    constexpr std::size_t rate = 48000;
    constexpr std::size_t full = 12 * rate;
    constexpr std::size_t hop = 4 * rate;
    std::vector<std::size_t> starts;
    if (frames == 0) return starts;
    starts.push_back(0);
    if (frames <= full) return starts;
    while (starts.back() + hop + full <= frames) starts.push_back(starts.back() + hop);
    if (starts.back() + full < frames) starts.push_back(frames - full);
    return starts;
}

inline std::size_t windowFrames(std::size_t totalFrames) {
    constexpr std::size_t rate = 48000;
    return std::min<std::size_t>(totalFrames, 12 * rate);
}

using Progress = std::function<void(int, int)>;

inline AudioWithSummary full(const Audio& input, const preview::CancelCheck& cancel = {},
                             const Progress& progress = {}) {
    using preview::CancelCheck;
    const std::size_t total = input.size() / 2;
    if (total == 0 || input.size() % 2 != 0) throw std::runtime_error("軽減する音声が空、または長さが不正です");
    const std::size_t frames = windowFrames(total);
    const std::vector<std::size_t> starts = windowStarts(total);
    if (starts.empty()) throw std::runtime_error("軽減する区間を決められません");
    const std::size_t hop = 4 * 48000;
    const double ramp = double(std::min<std::size_t>(hop, frames / 3));
    if (ramp <= 0) throw std::runtime_error("軽減の区間長が短すぎます");
    auto rawWeight = [&](std::size_t local) -> double {
        // Smooth trapezoid: 4 s fade-in, 4 s plateau, 4 s fade-out.  For a
        // whole track shorter than 12 s there is only one window and its
        // normalized weight is one for every sample.
        double u = double(local);
        double edge = std::min(u, double(frames) - u) / ramp;
        edge = std::clamp(edge, 0.0, 1.0);
        return std::max(edge, 1e-9);
    };
    std::vector<std::vector<std::size_t>> overlaps(starts.size());
    for (std::size_t i = 0; i < starts.size(); i++)
        for (std::size_t j = 0; j < starts.size(); j++)
            if (starts[j] < starts[i] + frames && starts[j] + frames > starts[i])
                overlaps[i].push_back(j);

    Smoother smoother;
    Summary summary;
    summary.windows = int(starts.size());
    summary.decisions.reserve(starts.size());
    Audio output;
    bool outputReady = false;
    Audio window(2 * frames);
    for (std::size_t k = 0; k < starts.size(); k++) {
        if (cancel && (k & 7) == 0) cancel();
        const std::size_t start = starts[k];
        std::copy(input.begin() + std::ptrdiff_t(2 * start),
                  input.begin() + std::ptrdiff_t(2 * (start + frames)), window.begin());
        preview::Spectrum spectrum = preview::stft(window, cancel);
        preview::Power power = preview::powerOf(spectrum);
        preview::Features27 features = preview::features27FromPower(power, cancel);
        preview::Decision27 decision = preview::choose27(features);
        std::string transition;
        const std::string state = smoother.step(decision.choice, decision.forcedOff, transition);
        summary.decisions.push_back({start, frames, decision.choice, state, decision.forcedOff, transition,
                                     decision.reason});
        if (transition == "switch") summary.switches++;
        if (state == "off") {
            summary.offWindows++;
            if (decision.forcedOff) summary.forcedOffWindows++;
        } else {
            if (state == "weak") summary.weakWindows++;
            else if (state == "vp_strong") summary.vpWindows++;
            else throw std::runtime_error("軽減方式を確認できません");
            Audio processed = preview::reduceNoise(spectrum, power, state, cancel);
            if (processed.size() != window.size()) throw std::runtime_error("軽減後の長さが一致しません");
            if (!std::all_of(processed.begin(), processed.end(),
                             [](float v) { return std::isfinite(v); }))
                throw std::runtime_error("軽減後の音声に非有限値があります");
            if (!outputReady) {
                output = input;
                outputReady = true;
            }
            for (std::size_t i = 0; i < frames; i++) {
                if ((i & 16383) == 0 && cancel) cancel();
                const std::size_t t = start + i;
                double sum = 0;
                for (std::size_t j : overlaps[k]) {
                    if (t >= starts[j] && t < starts[j] + frames) sum += rawWeight(t - starts[j]);
                }
                if (!(sum > 0)) sum = 1.0;
                const float w = float(rawWeight(i) / sum);
                const std::size_t src = 2 * i;
                const std::size_t dst = 2 * t;
                output[dst] += (processed[src] - input[dst]) * w;
                output[dst + 1] += (processed[src + 1] - input[dst + 1]) * w;
            }
            summary.reducedWindows++;
        }
        if (progress) progress(int(k + 1), int(starts.size()));
    }
    if (!outputReady) {
        return {Audio{}, summary};
    }
    if (output.size() != input.size()) throw std::runtime_error("軽減後の音声の長さが元と一致しません");
    summary.applied = true;
    return {std::move(output), summary};
}

} // namespace restore
} // namespace chika
