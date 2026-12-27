// Unit checks for the full-length restore stage: window layout, hysteresis,
// forced-off pending reset, and the weighted window application.
#include "../engine/Restore.hpp"

#include <cassert>
#include <cmath>
#include <cstdio>
#include <vector>

using namespace chika;

static bool sameStarts(std::size_t frames, std::initializer_list<std::size_t> expected) {
    auto got = restore::windowStarts(frames);
    if (got.size() != expected.size()) return false;
    std::size_t i = 0;
    for (auto value : expected) if (got[i++] != value) return false;
    return true;
}

int main() {
    constexpr std::size_t S = 48000;
    constexpr std::size_t W = 12 * S;
    assert(sameStarts(S, {0}));
    assert(sameStarts(W, {0}));
    assert(sameStarts(W + 1, {0, 1}));
    assert(sameStarts(13 * S, {0, S}));
    assert(sameStarts(16 * S, {0, 4 * S}));
    assert(sameStarts(24 * S, {0, 4 * S, 8 * S, 12 * S}));
    assert(sameStarts(30 * S, {0, 4 * S, 8 * S, 12 * S, 16 * S, 18 * S}));
    assert(sameStarts(77 * S, {0, 4 * S, 8 * S, 12 * S, 16 * S, 20 * S, 24 * S, 28 * S, 32 * S,
                               36 * S, 40 * S, 44 * S, 48 * S, 52 * S, 56 * S, 60 * S, 64 * S, 65 * S}));
    std::puts("PASS window starts (short, partial tail, shifted final 12 s window)");

    {
        restore::Smoother sm;
        std::string t;
        assert(sm.step("weak", false, t) == "weak" && t == "initial" && sm.pending.empty());
        assert(sm.step("off", false, t) == "weak" && t == "pending" && sm.pending == "off");
        assert(sm.step("off", false, t) == "off" && t == "switch" && sm.pending.empty());
        assert(sm.step("vp_strong", false, t) == "off" && t == "pending" && sm.pending == "vp_strong");
        assert(sm.step("weak", false, t) == "off" && t == "pending" && sm.pending == "weak");
        assert(sm.step("weak", false, t) == "weak" && t == "switch" && sm.pending.empty());
        assert(sm.step("vp_strong", false, t) == "weak" && t == "pending" && sm.pending == "vp_strong");
        assert(sm.step("weak", true, t) == "off" && t == "forced_off" && sm.pending.empty());
        assert(sm.step("vp_strong", false, t) == "off" && t == "pending");
        assert(sm.step("vp_strong", false, t) == "vp_strong" && t == "switch");
        restore::Smoother fresh;
        assert(fresh.step("off", true, t) == "off" && t == "forced_off");
        assert(fresh.step("weak", false, t) == "off" && t == "pending");
        assert(fresh.step("weak", false, t) == "weak" && t == "switch");
        std::puts("PASS smoother: two-window switch, pending replacement, forced off clears pending");
    }

    // A low-frequency-only tone has no relative high-frequency background: normal off.
    {
        const std::size_t n = 2 * S;
        Audio tone(2 * n);
        for (std::size_t i = 0; i < n; i++) {
            float v = float(0.2 * std::sin(2.0 * M_PI * 440.0 * double(i) / 48000.0));
            tone[2 * i] = v;
            tone[2 * i + 1] = v;
        }
        auto result = restore::full(tone);
        assert(!result.summary.applied && result.audio.empty());
        assert(result.summary.windows == 1 && result.summary.reducedWindows == 0);
        assert(result.summary.decisions.size() == 1 && result.summary.decisions[0].state == "off");
        assert(result.summary.decisions[0].frames == n);
        std::puts("PASS short whole-track window is normal off (no copy, no reduction)");
    }

    // White broadband noise selects the strong vocal-protected path. For a
    // single window the normalized weight is one and the output must match the
    // standalone reducer (the same function the 12 s preview uses).
    {
        const std::size_t n = 2 * S;
        Audio noise(2 * n);
        uint64_t state = 0x123456789abcdefULL;
        for (std::size_t i = 0; i < n; i++) {
            auto next = [&]() {
                state = state * 6364136223846793005ULL + 1442695040888963407ULL;
                return float((double(state >> 11) / double(1ULL << 53) - 0.5) * 0.12);
            };
            noise[2 * i] = next();
            noise[2 * i + 1] = next();
        }
        auto features = preview::features27(noise);
        auto decision = preview::choose27(features);
        assert(decision.choice == "vp_strong" && !decision.forcedOff);
        auto reduced = preview::reduceNoise(noise, "vp_strong");
        auto result = restore::full(noise);
        assert(result.summary.applied && result.summary.reducedWindows == 1);
        assert(result.summary.windows == 1 && result.summary.decisions[0].state == "vp_strong");
        assert(result.audio.size() == noise.size());
        assert(std::all_of(result.audio.begin(), result.audio.end(), [](float v) { return std::isfinite(v); }));
        double maxDiff = 0;
        for (std::size_t i = 0; i < noise.size(); i++)
            maxDiff = std::max(maxDiff, double(std::fabs(result.audio[i] - reduced[i])));
        assert(maxDiff < 1e-6);
        std::puts("PASS short whole-track vp_strong reduction, finite and weight-normalized");
    }

    // 20 s of broadband noise is applied through multiple overlapping windows
    // and must stay finite with the original length.
    {
        const std::size_t n = 20 * S;
        Audio noise(2 * n);
        uint64_t state = 0xfedcba9876543210ULL;
        for (std::size_t i = 0; i < n; i++) {
            auto next = [&]() {
                state = state * 6364136223846793005ULL + 1442695040888963407ULL;
                return float((double(state >> 11) / double(1ULL << 53) - 0.5) * 0.10);
            };
            noise[2 * i] = next();
            noise[2 * i + 1] = next();
        }
        auto result = restore::full(noise);
        assert(result.summary.windows > 1);
        assert(result.summary.applied && result.audio.size() == noise.size());
        assert(std::all_of(result.audio.begin(), result.audio.end(), [](float v) { return std::isfinite(v); }));
        double inputPeak = 0, outputPeak = 0;
        for (float v : noise) inputPeak = std::max(inputPeak, double(std::fabs(v)));
        for (float v : result.audio) outputPeak = std::max(outputPeak, double(std::fabs(v)));
        assert(outputPeak <= inputPeak * 1.0001);
        std::puts("PASS multi-window weighted restore preserves length and stays bounded/finite");
    }

    return 0;
}
