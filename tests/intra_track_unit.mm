#import <Foundation/Foundation.h>

#include "../engine/IntraTrack.hpp"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <limits>
#include <numeric>
#include <stdexcept>
#include <string>
#include <vector>

using namespace chika;
using namespace chika::intra;

namespace {

constexpr double pi = 3.14159265358979323846;

struct Part {
    double seconds = 0.0;
    double startDb = 0.0;
    double endDb = 0.0;
    double extraHigh = -120.0;
};

Audio makeTrack(const std::vector<Part>& parts, double rightScale = 1.0) {
    Audio audio;
    const auto frames = static_cast<std::size_t>(std::llround(
        std::accumulate(parts.begin(), parts.end(), 0.0, [](double sum, const Part& p) { return sum + p.seconds; }) *
        rate));
    audio.resize(frames * 2);
    std::size_t frame = 0;
    for (const auto& part : parts) {
        const auto count = static_cast<std::size_t>(std::llround(part.seconds * rate));
        for (std::size_t j = 0; j < count && frame < frames; j++, frame++) {
            const double u = count > 1 ? double(j) / double(count - 1) : 0.0;
            const double db = part.startDb + (part.endDb - part.startDb) * u;
            const double base = 0.1 * std::pow(10.0, db / 20.0);
            const double extra = 0.1 * std::pow(10.0, part.extraHigh / 20.0) * (1.0 - u);
            const double t = double(frame) / rate;
            const double tone = base * std::sin(2.0 * pi * 1000.0 * t) +
                extra * std::sin(2.0 * pi * 8000.0 * t);
            audio[2 * frame] = static_cast<float>(tone);
            audio[2 * frame + 1] = static_cast<float>(tone * rightScale);
        }
    }
    return audio;
}

std::vector<double> shortTerm(const Audio& audio) {
    const auto frames = audio.size() / 2;
    const auto count = (frames + 4799) / 4800;
    std::vector<double> levels(count, std::numeric_limits<double>::quiet_NaN());
    std::vector<double> leftPrefix(frames + 1, 0.0), rightPrefix(frames + 1, 0.0);
    for (std::size_t f = 0; f < frames; f++) {
        leftPrefix[f + 1] = leftPrefix[f] + double(audio[2 * f]) * audio[2 * f];
        rightPrefix[f + 1] = rightPrefix[f] + double(audio[2 * f + 1]) * audio[2 * f + 1];
    }
    for (std::size_t i = 0; i < count; i++) {
        const double time = double(i + 1) * 0.1;
        if (time < 3.0 - 1e-6) continue;
        const auto start = static_cast<std::size_t>(std::llround((time - 3.0) * rate));
        const auto end = std::min(frames, static_cast<std::size_t>(std::llround(time * rate)));
        if (end <= start) continue;
        const double left = (leftPrefix[end] - leftPrefix[start]) / double(end - start);
        const double right = (rightPrefix[end] - rightPrefix[start]) / double(end - start);
        if (left + right <= 1e-20) continue;
        levels[i] = -0.691 + 10.0 * std::log10(left + right);
    }
    return levels;
}

void check(bool condition, const std::string& message) {
    if (!condition) throw std::runtime_error(message);
}

void checkNear(double value, double expected, double tolerance, const std::string& message) {
    if (!std::isfinite(value) || std::abs(value - expected) > tolerance)
        throw std::runtime_error(message + " (got " + std::to_string(value) + ", expected " +
                                 std::to_string(expected) + ")");
}

double gainDb(const Audio& input, const Audio& output, double seconds) {
    const auto frame = static_cast<std::size_t>(std::llround(seconds * rate));
    double before = 0.0, after = 0.0;
    const auto count = std::min<std::size_t>(4800, input.size() / 2 - frame);
    for (std::size_t i = frame; i < frame + count; i++) {
        before += double(input[2 * i]) * input[2 * i];
        after += double(output[2 * i]) * output[2 * i];
    }
    return 10.0 * std::log10(after / before);
}

std::size_t countKind(const Summary& summary, const std::string& kind) {
    return static_cast<std::size_t>(std::count_if(
        summary.segments.begin(), summary.segments.end(),
        [&](const Segment& segment) { return segment.kind == kind; }));
}

void highStepToEnd() {
    const auto audio = makeTrack({{30.0, 0.0, 0.0}, {60.0, 6.0, 6.0}});
    const auto summary = analyze(audio, shortTerm(audio));
    check(summary.applied, "+6 dB step was not detected: " + summary.reason + " / " + summary.reasonText);
    check(summary.segments.size() == 1, "expected one +6 dB segment");
    const auto& segment = summary.segments.front();
    checkNear(segment.startSeconds, 30.0, 0.4, "onset estimate drifted");
    checkNear(segment.endSeconds, 90.0, 0.1, "tail was not held to the end");
    check(segment.heldToEnd, "tail segment was released at the end");
    checkNear(segment.reductionDb, 3.0, 0.2, "reduction formula");
    checkNear(summary.maxReductionDb, 3.0, 0.2, "reported maximum");
    const auto output = render(audio, summary);
    check(output.size() == audio.size(), "length changed");
    checkNear(gainDb(audio, output, 12.0), 0.0, 0.01, "pre-step level changed");
    checkNear(gainDb(audio, output, 40.0), -3.0, 0.05, "early tail level");
    checkNear(gainDb(audio, output, 86.0), -3.0, 0.05, "late tail level");
    checkNear(gainDb(audio, output, 89.8), -3.0, 0.25, "gain disappeared at the tail");
    check(std::all_of(output.begin(), output.end(), [](float v) { return std::isfinite(v); }),
          "non-finite output");
    std::puts("PASS unit +6 dB step, long tail, 3 dB cap");
}

void middleStep() {
    const auto audio = makeTrack({{20.0, 0.0, 0.0}, {20.0, 4.0, 4.0}, {20.0, 0.0, 0.0}});
    const auto summary = analyze(audio, shortTerm(audio));
    check(summary.applied, "+4 dB middle step was not detected");
    check(summary.segments.size() == 1, "expected one +4 dB segment");
    const auto& segment = summary.segments.front();
    checkNear(segment.reductionDb, 1.0, 0.2, "reduction formula");
    checkNear(segment.startSeconds, 20.0, 0.4, "middle onset");
    checkNear(segment.endSeconds, 40.0, 1.0, "middle return");
    check(!segment.heldToEnd, "middle step was held to the end");
    const auto output = render(audio, summary);
    checkNear(gainDb(audio, output, 10.0), 0.0, 0.01, "first section changed");
    checkNear(gainDb(audio, output, 30.0), -1.0, 0.05, "middle section gain");
    checkNear(gainDb(audio, output, 55.0), 0.0, 0.01, "last section did not recover");
    std::puts("PASS unit +4 dB middle step and recovery");
}

void ignoredChanges() {
    for (const auto& test : std::vector<std::pair<std::string, Audio>>{
             {"constant", makeTrack({{60.0, 0.0, 0.0}})},
             {"+2 step", makeTrack({{20.0, 0.0, 0.0}, {20.0, 2.0, 2.0}, {20.0, 0.0, 0.0}})},
             {"1 s burst", makeTrack({{20.0, 0.0, 0.0}, {1.0, 8.0, 8.0}, {20.0, 0.0, 0.0}})},
             {"crescendo", makeTrack({{20.0, 0.0, 0.0}, {10.0, 0.0, 6.0}, {20.0, 6.0, 6.0}})},
             {"silence", Audio(60 * rate * 2, 0.0f)},
             {"short", makeTrack({{5.0, 0.0, 0.0}, {5.0, 6.0, 6.0}})},
         }) {
        const auto summary = analyze(test.second, shortTerm(test.second));
        check(!summary.applied, test.first + " was treated as a correction");
        check(!summary.reason.empty() && !summary.reasonText.empty(),
              test.first + " has no skip reason");
        const auto output = render(test.second, summary);
        check(output == test.second, test.first + " changed PCM while skipped");
    }
    std::puts("PASS unit constant, +2 dB, 1 s burst, crescendo, silence and short track");
}

void repeatedAndQuiet() {
    {
        const auto audio = makeTrack({
            {20.0, 0.0, 0.0}, {15.0, 6.0, 6.0}, {25.0, 0.0, 0.0}, {15.0, 6.0, 6.0},
        });
        const auto summary = analyze(audio, shortTerm(audio));
        check(!summary.applied, "repeated natural dynamics were reduced");
        check(summary.reason == "repeated-dynamics", "repeated dynamics reason: " + summary.reason);
        check(render(audio, summary) == audio, "repeated dynamics changed PCM");
    }
    {
        const auto audio = makeTrack({{20.0, 6.0, 6.0}, {20.0, 0.0, 0.0}, {20.0, 6.0, 6.0}});
        const auto summary = analyze(audio, shortTerm(audio));
        check(!summary.applied, "return to an earlier comparable level was reduced");
        check(summary.reason == "earlier-comparable-high",
              "earlier comparable level reason: " + summary.reason);
    }
    {
        const auto audio = makeTrack({{20.0, -14.0, -14.0}, {20.0, 0.0, 0.0}});
        const auto summary = analyze(audio, shortTerm(audio));
        check(!summary.applied, "quiet intro was reduced");
        check(summary.reason == "quiet-intro", "quiet intro reason: " + summary.reason);
    }
    std::puts("PASS unit repeated A/chorus, drop chorus and quiet introduction");
}

void fadeOut() {
    const auto audio = makeTrack({{20.0, 0.0, 0.0}, {20.0, 6.0, 6.0}, {5.0, 6.0, -90.0}});
    const auto summary = analyze(audio, shortTerm(audio));
    check(summary.applied && summary.segments.size() == 1, "fade-out case was not handled");
    const auto& segment = summary.segments.front();
    check(segment.endSeconds > 38.0 && segment.endSeconds <= 41.0,
          "release did not finish at the loud side of the fade");
    const auto output = render(audio, summary);
    checkNear(gainDb(audio, output, 30.0), -3.0, 0.05, "stable loud section");
    checkNear(gainDb(audio, output, 40.5), 0.0, 0.02, "release did not finish as the fade began");
    double previous = -3.1;
    for (const double time : {38.0, 39.0, 39.5, 40.0, 40.5}) {
        const double gain = gainDb(audio, output, time);
        check(gain >= previous - 0.05, "release was not monotonic during the fade-out");
        previous = gain;
    }
    check(previous > -0.05, "release did not reach unity gain");
    std::puts("PASS unit fade-out releases on the loud side");
}

void linkedStereoAndRamps() {
    {
        const auto audio = makeTrack({{20.0, 0.0, 0.0}, {20.0, 6.0, 6.0}, {20.0, 0.0, 0.0}}, 2.0);
        const auto summary = analyze(audio, shortTerm(audio));
        check(summary.applied, "unequal left/right audio was not detected");
        const auto output = render(audio, summary);
        // Both channels must have used one gain and kept their relative balance.
        double largestDifference = 0.0;
        for (std::size_t i = 0; i < audio.size() / 2; i++) {
            if (std::abs(audio[2 * i]) < 1e-4f || std::abs(audio[2 * i + 1]) < 1e-4f) continue;
            const double left = double(output[2 * i]) / audio[2 * i];
            const double right = double(output[2 * i + 1]) / audio[2 * i + 1];
            largestDifference = std::max(largestDifference, std::abs(left - right));
        }
        check(largestDifference < 1e-5, "left/right gains were not linked");
    }
    {
        Audio dc(12 * rate * 2, 0.5f);
        Summary summary;
        summary.applied = true;
        summary.segments.push_back({4.0, 8.0, 3.0, 6.0, false});
        summary.maxReductionDb = 3.0;
        const auto output = render(dc, summary);
        double largestStep = 0.0;
        for (std::size_t i = 1; i < dc.size() / 2; i++)
            largestStep = std::max(largestStep, std::abs(double(output[2 * i]) - output[2 * (i - 1)]));
        check(largestStep < 0.001, "ramp had a click-sized sample step");
        checkNear(20.0 * std::log10(double(output[2 * rate * 6]) / 0.5), -3.0, 0.02, "plateau gain");
        checkNear(20.0 * std::log10(double(output[2 * rate * 10]) / 0.5), 0.0, 1e-6, "released gain");
    }
    std::puts("PASS unit channel-linked gain and smooth ramps");
}

void multipleSteps() {
    const auto audio = makeTrack({
        {20.0, 0.0, 0.0}, {20.0, 4.0, 4.0}, {20.0, 8.0, 8.0}, {20.0, 12.0, 12.0},
    });
    const auto summary = analyze(audio, shortTerm(audio));
    check(summary.applied && summary.segments.size() == 3, "consecutive steps were not detected");
    checkNear(summary.maxReductionDb, 3.0, 0.05, "summed cap");
    const auto output = render(audio, summary);
    checkNear(gainDb(audio, output, 30.0), -1.0, 0.05, "first step attenuation");
    checkNear(gainDb(audio, output, 50.0), -2.0, 0.05, "second step attenuation");
    checkNear(gainDb(audio, output, 70.0), -3.0, 0.05, "third step attenuation");
    std::puts("PASS unit consecutive steps stack smoothly and stop at 3 dB");
}

void tailExactLengths() {
    for (const auto& test : std::vector<std::pair<std::string, std::vector<Part>>>{
             {"35 s", {{15.0, 0.0, 0.0}, {20.0, 6.0, 6.0}}},
             {"60 s", {{15.0, 0.0, 0.0}, {45.0, 6.0, 6.0}}},
             {"35.05 s", {{15.0, 0.0, 0.0}, {20.05, 6.0, 6.0}}},
         }) {
        const auto audio = makeTrack(test.second);
        const auto summary = analyze(audio, shortTerm(audio));
        check(summary.applied && summary.segments.size() == 1,
              test.first + " tail was not detected");
        const auto& segment = summary.segments.front();
        check(segment.heldToEnd, test.first + " tail was released before the end");
        checkNear(segment.endSeconds, double(audio.size() / 2) / rate, 0.001,
                  test.first + " segment end");
        const auto output = render(audio, summary);
        const double duration = double(audio.size() / 2) / rate;
        checkNear(gainDb(audio, output, duration - 0.1), -3.0, 0.05,
                  test.first + " final 100 ms gain");
    }
    std::puts("PASS unit exact 35/60/35.05 s tails remain corrected through the final 100 ms");
}

void temporaryDip() {
    const auto audio = makeTrack({
        {15.0, 0.0, 0.0}, {20.0, 6.0, 6.0}, {5.0, 3.0, 3.0}, {30.0, 6.0, 6.0},
    });
    const auto summary = analyze(audio, shortTerm(audio));
    check(summary.applied && summary.segments.size() == 1,
          "temporary dip lost the accepted baseline/state");
    const auto& segment = summary.segments.front();
    check(segment.heldToEnd, "temporary dip released the correction instead of retaining it");
    checkNear(segment.endSeconds, 70.0, 0.01, "temporary dip tail");
    const auto output = render(audio, summary);
    checkNear(gainDb(audio, output, 30.0), -3.0, 0.05, "first high before the dip");
    checkNear(gainDb(audio, output, 37.0), -3.0, 0.05, "elevated dip lost the correction");
    checkNear(gainDb(audio, output, 69.9), -3.0, 0.05, "final high after the dip");
    std::puts("PASS unit temporary dip retains the baseline and final +6 dB correction");
}

void durationAndGradual() {
    for (const auto& test : std::vector<std::pair<std::string, std::vector<Part>>>{
             {"5 s to end", {{15.0, 0.0, 0.0}, {5.0, 6.0, 6.0}}},
             {"5.9 s to end", {{15.0, 0.0, 0.0}, {5.9, 6.0, 6.0}}},
             {"5 s then low", {{15.0, 0.0, 0.0}, {5.0, 6.0, 6.0}, {15.0, 0.0, 0.0}}},
             {"5.9 s then low", {{15.0, 0.0, 0.0}, {5.9, 6.0, 6.0}, {15.0, 0.0, 0.0}}},
         }) {
        const auto audio = makeTrack(test.second);
        const auto summary = analyze(audio, shortTerm(audio));
        check(!summary.applied, test.first + " was accepted as six seconds");
        check(summary.reason == "not-sustained", test.first + " reason: " + summary.reason);
        check(render(audio, summary) == audio, test.first + " changed PCM while skipped");
    }
    {
        const auto audio = makeTrack({{15.0, 0.0, 0.0}, {6.0, 6.0, 6.0}});
        const auto summary = analyze(audio, shortTerm(audio));
        check(summary.applied && summary.segments.size() == 1,
              "exactly 6 s to the end was rejected");
        check(summary.segments.front().heldToEnd, "6 s end segment was not held");
        const auto output = render(audio, summary);
        checkNear(gainDb(audio, output, 20.9), -3.0, 0.05, "6 s tail final 100 ms");
        checkNear(gainDb(audio, output, 16.0), -3.0, 0.2, "6 s end gain after attack");
    }
    {
        const auto audio = makeTrack({{15.0, 0.0, 0.0}, {6.0, 6.0, 6.0}, {15.0, 0.0, 0.0}});
        const auto summary = analyze(audio, shortTerm(audio));
        check(summary.applied && summary.segments.size() == 1,
              "exactly 6 s before a return was rejected");
        check(!summary.segments.front().heldToEnd, "6 s return was held to the end");
        const auto output = render(audio, summary);
        checkNear(gainDb(audio, output, 18.0), -3.0, 0.2, "6 s high before return");
        checkNear(gainDb(audio, output, 22.0), 0.0, 0.01, "6 s return did not release");
    }
    {
        const auto audio = makeTrack({{15.0, 0.0, 0.0}, {6.0, 0.0, 6.0}, {20.0, 6.0, 6.0}});
        const auto summary = analyze(audio, shortTerm(audio));
        check(!summary.applied, "6 s gradual rise was reduced");
        check(summary.reason == "gradual", "6 s gradual reason: " + summary.reason);
        check(render(audio, summary) == audio, "6 s gradual rise changed PCM");
    }
    std::puts("PASS unit 5/5.9/6 s duration boundary and 6 s gradual rise rejection");
}

void slowDeclines() {
    struct Case {
        std::string name;
        std::vector<Part> parts;
        double reduction;
        double finalBaselineStart;
    };
    const std::vector<Case> cases = {
        {"+6 dB / 16 s decline", {{15.0, 0.0, 0.0}, {20.0, 6.0, 6.0},
                                   {16.0, 6.0, 0.0}, {15.0, 0.0, 0.0}}, 3.0, 51.0},
        {"+6 dB / 20 s decline", {{15.0, 0.0, 0.0}, {20.0, 6.0, 6.0},
                                   {20.0, 6.0, 0.0}, {15.0, 0.0, 0.0}}, 3.0, 55.0},
        {"+4 dB / 12 s decline", {{15.0, 0.0, 0.0}, {20.0, 4.0, 4.0},
                                   {12.0, 4.0, 0.0}, {15.0, 0.0, 0.0}}, 1.0, 47.0},
    };
    for (const auto& test : cases) {
        const auto audio = makeTrack(test.parts);
        const auto summary = analyze(audio, shortTerm(audio));
        check(summary.applied && summary.segments.size() == 1,
              test.name + " slow decline was not detected as a rise");
        const auto& segment = summary.segments.front();
        check(!segment.heldToEnd, test.name + " kept the correction to the end");
        check(segment.endSeconds > 35.0 && segment.endSeconds < test.finalBaselineStart - 2.0,
              test.name + " release did not fall in the descent");
        const auto output = render(audio, summary);
        checkNear(gainDb(audio, output, 30.0), -test.reduction, 0.05,
                  test.name + " high-state gain");
        checkNear(gainDb(audio, output, test.finalBaselineStart + 5.0), 0.0, 0.02,
                  test.name + " final baseline gain");
        const double duration = double(audio.size() / 2) / rate;
        checkNear(gainDb(audio, output, duration - 0.1), 0.0, 0.02,
                  test.name + " final 100 ms gain");
    }
    std::puts("PASS unit slow 16/20 s and +4 dB/12 s declines release at the baseline");
}

void tailFragmentsDoNotConfirmReturn() {
    const auto audio = makeTrack({{15.0, 0.0, 0.0}, {30.0, 6.0, 6.0}});
    const auto levels = shortTerm(audio);
    const auto baseline = analyze(audio, levels);
    check(baseline.applied && countKind(baseline, "step") == 1,
          "high-to-end baseline was not detected");
    const double duration = double(audio.size() / 2) / rate;
    for (const std::size_t tail : {std::size_t(1), std::size_t(2), std::size_t(5), std::size_t(9)}) {
        for (const bool asSilence : {false, true}) {
            auto shortened = levels;
            for (std::size_t i = 0; i < tail; i++) {
                const auto index = shortened.size() - 1 - i;
                shortened[index] = asSilence
                    ? std::numeric_limits<double>::quiet_NaN() : -80.0;
            }
            const auto summary = analyze(audio, shortened);
            check(countKind(summary, "step") == 1,
                  "tail fragment removed the accepted step layer");
            const auto step = std::find_if(summary.segments.begin(), summary.segments.end(),
                                           [](const Segment& segment) { return segment.kind == "step"; });
            check(step != summary.segments.end() && step->heldToEnd,
                  "tail fragment falsely released the step layer");
            checkNear(step->endSeconds, duration, 0.001, "tail fragment changed the held end");
        }
    }
    std::puts("PASS unit tail fragments shorter than 1 s do not confirm a baseline return");
}

void sustainedLayer() {
    {
        const auto audio = makeTrack({{40.0, 0.0, 0.0}, {20.0, 0.0, 5.0}, {60.0, 5.0, 5.0}});
        const auto summary = analyze(audio, shortTerm(audio));
        check(summary.applied && countKind(summary, "step") == 0 && countKind(summary, "sustained") == 1,
              "late +5 LU lift was not handled by Layer 2");
        const auto& segment = summary.segments.front();
        checkNear(segment.reductionDb, 1.5, 0.05, "Layer 2 maximum reduction");
        check(segment.heldToEnd, "Layer 2 did not hold a sustained tail");
        checkNear(segment.endSeconds, 120.0, 0.001, "Layer 2 held end");
        checkNear(segment.riseLu, 5.0, 0.1, "Layer 2 median rise");
        checkNear(summary.maxReductionDb, 1.5, 0.05, "Layer 2 effective maximum");
        const auto output = render(audio, summary);
        checkNear(gainDb(audio, output, 20.0), 0.0, 0.02, "Layer 2 changed the early half");
        checkNear(gainDb(audio, output, 80.0), -1.5, 0.05, "Layer 2 steady gain");
        checkNear(gainDb(audio, output, 119.9), -1.5, 0.05, "Layer 2 final 100 ms");

        Audio dc(120 * rate * 2, 0.5f);
        const auto rendered = render(dc, summary);
        double largestStep = 0.0;
        for (std::size_t i = 1; i < dc.size() / 2; i++)
            largestStep = std::max(largestStep,
                                   std::abs(double(rendered[2 * i]) - rendered[2 * (i - 1)]));
        check(largestStep < 0.0005, "Layer 2 ramp had a click-sized sample step");
    }
    {
        const auto audio = makeTrack({{50.0, 0.0, 0.0}, {20.0, 0.0, 4.0}, {50.0, 4.0, 4.0}});
        const auto summary = analyze(audio, shortTerm(audio));
        check(summary.applied && countKind(summary, "sustained") == 1,
              "late +4 LU lift was not handled by Layer 2");
        checkNear(summary.segments.front().reductionDb, 1.0, 0.05,
                  "Layer 2 +4 LU strength");
    }
    {
        const auto exact = makeTrack({{23.0, 0.0, 0.0}, {6.0, 0.0, 5.0}, {31.0, 5.0, 5.0}});
        const auto exactSummary = analyze(exact, shortTerm(exact));
        check(exactSummary.applied && countKind(exactSummary, "sustained") == 1,
              "exact 60 s track was not eligible for Layer 2");
        const auto shorter = makeTrack({{23.0, 0.0, 0.0}, {6.0, 0.0, 5.0}, {30.9, 5.0, 5.0}});
        const auto shorterSummary = analyze(shorter, shortTerm(shorter));
        check(!shorterSummary.applied && countKind(shorterSummary, "sustained") == 0,
              "59.9 s track was incorrectly eligible for Layer 2");
    }
    std::puts("PASS unit sustained +5/+4 LU lift, 60/59.9 s boundary, smooth ramp and final-100-ms hold");
}

void sustainedInterlude() {
    const auto audio = makeTrack({
        {110.0, 0.0, 0.0}, {10.0, 0.0, 5.0}, {35.0, 5.0, 5.0},
        {10.0, 5.0, -4.0}, {10.0, -4.0, -4.0}, {10.0, -4.0, 5.0}, {65.0, 5.0, 5.0},
    });
    const auto summary = analyze(audio, shortTerm(audio));
    check(summary.applied && countKind(summary, "step") == 0 &&
              countKind(summary, "sustained") == 2,
          "late-lift with quiet interlude did not produce two sustained regions");
    const auto& first = summary.segments[0];
    const auto& second = summary.segments[1];
    checkNear(first.reductionDb, 1.5, 0.05, "first sustained strength");
    checkNear(second.reductionDb, 1.5, 0.05, "second sustained strength");
    check(!first.heldToEnd && second.heldToEnd, "interlude hold flags");
    checkNear(second.endSeconds, 250.0, 0.001, "second sustained held end");
    const auto output = render(audio, summary);
    checkNear(gainDb(audio, output, 130.0), -1.5, 0.05, "first high region");
    checkNear(gainDb(audio, output, 170.0), 0.0, 0.02, "quiet interlude was not released");
    checkNear(gainDb(audio, output, 230.0), -1.5, 0.05, "reapplied sustained region");
    checkNear(gainDb(audio, output, 249.9), -1.5, 0.05, "sustained final 100 ms");
    std::puts("PASS unit Layer 2 releases through a quiet interlude and reapplies afterward");
}

void sustainedProtections() {
    struct Case { std::string name; std::vector<Part> parts; bool expectedApplied; };
    const std::vector<Case> cases = {
        {"short late chorus", {{25.0, 0.0, 0.0}, {6.0, 0.0, 5.0}, {12.0, 5.0, 5.0},
                               {6.0, 5.0, 0.0}, {11.0, 0.0, 0.0}}, false},
        {"short last chorus", {{80.0, 0.0, 0.0}, {10.0, 0.0, 5.0}, {15.0, 5.0, 5.0}}, false},
        {"symmetric repeated", {{20.0, 0.0, 0.0}, {20.0, 6.0, 6.0}, {20.0, 0.0, 0.0},
                                {20.0, 0.0, 0.0}, {20.0, 6.0, 6.0}, {20.0, 0.0, 0.0}}, false},
        {"quiet introduction", {{45.0, -8.0, -8.0}, {20.0, -8.0, 3.0}, {55.0, 3.0, 3.0}}, false},
        {"later half lower", {{40.0, 0.0, 0.0}, {15.0, 0.0, -3.2}, {65.0, -3.2, -3.2}}, false},
        {"shorter than 60 s", {{20.0, 0.0, 0.0}, {10.0, 0.0, 5.0}, {20.0, 5.0, 5.0}}, false},
    };
    for (const auto& test : cases) {
        const auto audio = makeTrack(test.parts);
        const auto summary = analyze(audio, shortTerm(audio));
        check(countKind(summary, "sustained") == 0,
              test.name + " was incorrectly treated as a sustained lift");
        if (!test.expectedApplied)
            check(!summary.applied, test.name + " unexpectedly changed the output");
    }
    std::puts("PASS unit short chorus, repeated, quiet, falling and short-track Layer 2 protections");
}

void twoLayerCap() {
    const auto audio = makeTrack({
        {95.0, 0.0, 0.0}, {15.0, 0.0, 5.0}, {30.0, 5.0, 5.0},
        {10.0, 12.0, 12.0}, {50.0, 5.0, 5.0},
    });
    const auto summary = analyze(audio, shortTerm(audio));
    check(summary.applied && countKind(summary, "step") >= 1 &&
              countKind(summary, "sustained") >= 1,
          "two-layer overlap fixture did not exercise both kinds");
    check(summary.maxReductionDb <= 3.0 + 1e-6 && summary.maxReductionDb >= 2.99,
          "two-layer maximum was not capped at 3 dB");
    Audio dc(200 * rate * 2, 0.5f);
    const auto output = render(dc, summary);
    double largestGain = 1.0, minimumGain = 1.0;
    for (std::size_t i = 0; i < dc.size() / 2; i++) {
        const double gain = double(output[2 * i]) / 0.5;
        largestGain = std::min(largestGain, gain);
        minimumGain = std::max(minimumGain, gain);
        check(gain <= 1.000001 && gain >= std::pow(10.0, -3.0 / 20.0) - 1e-5,
              "two-layer sample gain exceeded the 3 dB cap");
    }
    checkNear(20.0 * std::log10(largestGain), -3.0, 0.01,
              "two-layer effective peak reduction");
    check(minimumGain <= 1.0, "two-layer render boosted the signal");
    std::puts("PASS unit Layer 1 + Layer 2 overlap stays within the 3 dB cap");
}

void invalidGainAndTexture() {
    const auto audio = makeTrack({{20.0, 0.0, 0.0}, {20.0, 6.0, 6.0}, {20.0, 0.0, 0.0}});
    Summary invalid;
    invalid.applied = true;
    invalid.segments.push_back({2.0, 8.0, std::numeric_limits<double>::quiet_NaN(), 0.0, false});
    bool threw = false;
    try {
        (void)render(audio, invalid);
    } catch (const std::exception&) {
        threw = true;
    }
    check(threw, "non-finite gain was accepted");

    const auto changed = makeTrack({
        {20.0, 0.0, 0.0, -120.0}, {20.0, 6.0, 6.0, -4.0}, {20.0, 0.0, 0.0, -120.0},
    });
    const auto summary = analyze(changed, shortTerm(changed));
    check(!summary.applied, "large spectral/density change was reduced");
    check(summary.reason == "content-change", "content-change reason: " + summary.reason);
    std::puts("PASS unit non-finite gain rejection and content-change skip");
}

} // namespace

int main() {
    @autoreleasepool {
        try {
            highStepToEnd();
            middleStep();
            ignoredChanges();
            repeatedAndQuiet();
            fadeOut();
            linkedStereoAndRamps();
            multipleSteps();
            tailExactLengths();
            temporaryDip();
            durationAndGradual();
            slowDeclines();
            tailFragmentsDoNotConfirmReturn();
            sustainedLayer();
            sustainedInterlude();
            sustainedProtections();
            twoLayerCap();
            invalidGainAndTexture();
            std::printf("PASS intra-track unit checks\n");
            return 0;
        } catch (const std::exception& error) {
            std::fprintf(stderr, "FAIL intra-track unit checks: %s\n", error.what());
            return 1;
        }
    }
}
