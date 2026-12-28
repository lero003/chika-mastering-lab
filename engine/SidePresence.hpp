#pragma once
// Combined Stage 2 / Stage 3 "左右の滲み" + "中高域の濁り" processor.
//
// The two single-option paths stay unchanged.  When both corrections are
// requested, their detectors run on the *same input* and their time/frequency
// attenuation is compared per STFT bin.  The larger attenuation is applied
// once; the two gains are never stacked.
//
// In the 4-4.5 kHz overlap the old "presence-avoid" path removed presence
// entirely when sideClarity was requested, even when sideClarity had no
// eligible block.  Here presence still covers 2-4.5 kHz unless sideClarity's
// 1.5 dB reduction is actually the larger choice at that bin.

#include "RestoreSpectral.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <stdexcept>
#include <string>
#include <vector>

namespace chika {
namespace sidePresence {

struct Result {
    sideClarity::Report side;
    SpectralReport presence;
};

namespace detail {

using namespace sideClarity::detail;

struct Run {
    int firstBlock = 0;
    int lastBlock = 0;
    long long coreStart = 0;
    long long coreEnd = 0;
    long long supportStart = 0;
    long long supportEnd = 0;
};

inline std::vector<Run> buildRuns(
    const std::vector<unsigned char>& masks,
    int fullBlocks,
    long long frames
) {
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
        run.supportEnd = std::min<long long>(frames, run.coreEnd + kSupportMargin);
        runs.push_back(run);
        block = last;
    }
    return runs;
}

inline const Run* runAt(const std::vector<Run>& runs, long long center) {
    for (const Run& run : runs)
        if (center >= run.supportStart && center < run.supportEnd) return &run;
    return nullptr;
}

inline double runSupportAt(long long center, const Run& run) {
    if (center < run.supportStart || center >= run.supportEnd) return 0;
    if (center >= run.coreStart && center < run.coreEnd) return 1;
    if (center < run.coreStart) {
        const long long length = run.coreStart - run.supportStart;
        if (length <= 0) return 0;
        const double u = (double(center) - double(run.supportStart) + 0.5) / double(length);
        return smoothStep(u);
    }
    const long long length = run.supportEnd - run.coreEnd;
    if (length <= 0) return 0;
    const double u = 1.0 - (double(center) - double(run.coreEnd) + 0.5) / double(length);
    return smoothStep(u);
}

inline void appendRange(
    const std::vector<unsigned char>& masks,
    const std::vector<bool>& appliedBlocks,
    int fullBlocks,
    const std::vector<std::string>& bands,
    std::vector<SpectralRange>& ranges,
    double& appliedSeconds,
    double& influenceSeconds,
    long long frames,
    int& appliedBlockCount
) {
    (void)masks;
    appliedBlockCount = 0;
    for (bool applied : appliedBlocks) if (applied) ++appliedBlockCount;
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
        range.influenceEndSeconds = std::min(double(frames) / kRate,
                                             range.coreEndSeconds + 0.25);
        range.bands = bands;
        ranges.push_back(range);
        influenceSeconds += range.influenceEndSeconds - range.influenceStartSeconds;
        block = last;
    }
    appliedSeconds = double(appliedBlockCount) * double(kBlockFrames) / double(kRate);
}

} // namespace detail

inline Result process(
    Audio& audio,
    const CancelCheck& cancel = {},
    const Progress& progress = {}
) {
    using namespace sideClarity::detail;
    using namespace detail;
    Result result;
    sideClarity::Report& side = result.side;
    SpectralReport& presence = result.presence;
    if (audio.size() % 2 != 0) throw std::runtime_error("音声のステレオ形式が不正です");
    const size_t frames = audio.size() / 2;
    if (frames == 0) {
        side.reason = "empty";
        presence.reason = "empty";
        side.combined.valid = true;
        side.combined.applied = false;
        presence.combined = side.combined;
        return result;
    }
    if (!isFiniteAudio(audio)) throw std::runtime_error("音声に非有限値があります");
    const size_t totalFrames = frames >= size_t(kFFT) ? 1 + (frames - kFFT) / kHop : 0;
    const int fullBlocks = int(totalFrames / kFramesPerBlock);
    side.fullBlocks = fullBlocks;
    presence.fullBlocks = fullBlocks;
    if (fullBlocks == 0) {
        side.reason = "no-full-block";
        presence.reason = "no-full-block";
        side.combined.valid = true;
        presence.combined = side.combined;
        return result;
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
    const std::array<BandSpan, 4> sideSpans{{
        bandSpan(2000, 4000),
        bandSpan(4000, 8000),
        bandSpan(8000, 12000),
        bandSpan(12000, 16000),
    }};
    const BandSpan presenceBand = bandSpan(2000, 4500);
    const BandSpan lowReference = bandSpan(1000, 2000);
    const BandSpan highReference = bandSpan(4500, 9000);
    std::vector<double> lre(kFFT), lim(kFFT), rre(kFFT), rim(kFFT);
    std::vector<unsigned char> sideMasks(size_t(fullBlocks), 0);
    std::vector<unsigned char> presenceMasks(size_t(fullBlocks), 0);
    side.blocks.reserve(size_t(fullBlocks));
    presence.blocks.reserve(size_t(fullBlocks));
    std::array<int, 4> active{};
    std::array<int, 4> hits{};
    active.fill(0);
    hits.fill(0);
    int presenceActive = 0, presenceHits = 0;
    const size_t detectionFrames = size_t(fullBlocks) * kFramesPerBlock;
    size_t nextProgressFrame = 0;
    for (size_t f = 0; f < detectionFrames; ++f) {
        if ((f & 31u) == 0) {
            checkCancel(cancel);
            if (progress && f >= nextProgressFrame) {
                progress(0.4 * double(f) / double(detectionFrames));
                nextProgressFrame = f + std::max<size_t>(1, detectionFrames / 24);
            }
        }
        const size_t start = f * size_t(kHop);
        for (int j = 0; j < kFFT; ++j) {
            const size_t index = start + size_t(j);
            const double w = window[size_t(j)];
            lre[size_t(j)] = double(audio[2 * index]) * w;
            lim[size_t(j)] = 0;
            rre[size_t(j)] = double(audio[2 * index + 1]) * w;
            rim[size_t(j)] = 0;
        }
        fft.forward(lre.data(), lim.data());
        fft.forward(rre.data(), rim.data());
        for (int band = 0; band < 4; ++band) {
            const BandSpan span = sideSpans[size_t(band)];
            double midPower = 0, sidePower = 0, logSide = 0;
            for (int k = span.lo; k < span.hi; ++k) {
                const double mr = 0.5 * (lre[size_t(k)] + rre[size_t(k)]);
                const double mi = 0.5 * (lim[size_t(k)] + rim[size_t(k)]);
                const double sr = 0.5 * (lre[size_t(k)] - rre[size_t(k)]);
                const double si = 0.5 * (lim[size_t(k)] - rim[size_t(k)]);
                const double mp = mr * mr + mi * mi;
                const double sp = sr * sr + si * si;
                midPower += mp;
                sidePower += sp;
                logSide += std::log(std::max(sp, 1e-24));
            }
            const int bins = std::max(1, span.hi - span.lo);
            const double total = 2.0 * (sidePower + midPower)
                               / (double(kFFT) * windowEnergy);
            const bool activeFrame = total >= kActivityFloorValue;
            const double meanSide = sidePower / double(bins);
            const double flatness = meanSide > 0
                ? std::exp(logSide / double(bins)) / meanSide : 0;
            if (activeFrame) {
                ++active[size_t(band)];
                if (sidePower >= midPower * kSideMidRatio && flatness >= kFlatness)
                    ++hits[size_t(band)];
            }
        }
        double bandPower = 0, logPresenceSide = 0;
        double lowReferencePower = 0, highReferencePower = 0;
        for (int k = presenceBand.lo; k < presenceBand.hi; ++k) {
            const double sr = 0.5 * (lre[size_t(k)] - rre[size_t(k)]);
            const double si = 0.5 * (lim[size_t(k)] - rim[size_t(k)]);
            const double sp = sr * sr + si * si;
            bandPower += sp;
            logPresenceSide += std::log(std::max(sp, 1e-24));
        }
        for (int k = lowReference.lo; k < lowReference.hi; ++k) {
            const double sr = 0.5 * (lre[size_t(k)] - rre[size_t(k)]);
            const double si = 0.5 * (lim[size_t(k)] - rim[size_t(k)]);
            lowReferencePower += sr * sr + si * si;
        }
        for (int k = highReference.lo; k < highReference.hi; ++k) {
            const double sr = 0.5 * (lre[size_t(k)] - rre[size_t(k)]);
            const double si = 0.5 * (lim[size_t(k)] - rim[size_t(k)]);
            highReferencePower += sr * sr + si * si;
        }
        const int bins = std::max(1, presenceBand.hi - presenceBand.lo);
        const double meanBand = bandPower / double(bins);
        const double flatness = meanBand > 0
            ? std::exp(logPresenceSide / double(bins)) / meanBand : 0;
        const double reference = 0.5 * (
            lowReferencePower / double(std::max(1, lowReference.hi - lowReference.lo))
            + highReferencePower / double(std::max(1, highReference.hi - highReference.lo)));
        const double prominence = 10.0 * std::log10(
            (meanBand + 1e-24) / (reference + 1e-24));
        const double sideEnergy = 2.0 * bandPower / (double(kFFT) * windowEnergy);
        if (sideEnergy >= presence::kActivityFloor) {
            ++presenceActive;
            if (prominence >= presence::kMinProminenceDb && flatness >= presence::kMinFlatness)
                ++presenceHits;
        }
        if ((f + 1) % kFramesPerBlock == 0) {
            sideClarity::BlockReport sb;
            sb.index = int(f / kFramesPerBlock);
            sb.active = active;
            sb.hits = hits;
            for (int band = 0; band < 4; ++band)
                sb.dense[size_t(band)] = hits[size_t(band)] * 2 >= kFramesPerBlock;
            sb.eligible = sb.dense[0] && (sb.dense[1] || sb.dense[2]);
            if (sb.eligible) {
                sb.targetMask = (sb.dense[1] ? 1 : 0) | (sb.dense[2] ? 2 : 0);
                sideMasks[size_t(sb.index)] = (unsigned char)sb.targetMask;
                ++side.eligibleBlocks;
            }
            side.blocks.push_back(sb);
            SpectralBlock pb;
            pb.index = int(f / kFramesPerBlock);
            pb.active = presenceActive;
            pb.hits = presenceHits;
            pb.eligible = presenceHits * 2 >= kFramesPerBlock;
            if (pb.eligible) {
                presenceMasks[size_t(pb.index)] = 1;
                ++presence.eligibleBlocks;
            }
            presence.blocks.push_back(pb);
            active.fill(0);
            hits.fill(0);
            presenceActive = 0;
            presenceHits = 0;
        }
    }
    presence.bands = {"2-4.5"};
    if (side.eligibleBlocks == 0) side.reason = "no-multiband-block";
    if (presence.eligibleBlocks == 0) presence.reason = "no-eligible-block";
    if (side.eligibleBlocks == 0 && presence.eligibleBlocks == 0) {
        side.combined.valid = true;
        presence.combined = side.combined;
        if (progress) progress(1.0);
        return result;
    }
    checkCancel(cancel);
    if (progress) progress(0.4);

    const std::vector<Run> sideRuns = buildRuns(sideMasks, fullBlocks, frames);
    const std::vector<Run> presenceRuns = buildRuns(presenceMasks, fullBlocks, frames);
    const std::vector<Interval> protection =
        protectionIntervals(audio, frames, cancel, progress);
    side.protectionIntervals = int(protection.size());
    presence.protectionIntervals = int(protection.size());
    for (const Interval& interval : protection) {
        side.protectedSeconds += double(interval.end - interval.start) / kRate;
        presence.protectedSeconds += double(interval.end - interval.start) / kRate;
    }
    if (progress) progress(0.5);

    std::vector<bool> sideAppliedBlocks(size_t(fullBlocks), false);
    std::vector<bool> presenceAppliedBlocks(size_t(fullBlocks), false);
    long long sideFirstChanged = std::numeric_limits<long long>::max();
    long long sideLastChanged = -1;
    long long presenceFirstChanged = std::numeric_limits<long long>::max();
    long long presenceLastChanged = -1;
    long long combinedFirstChanged = std::numeric_limits<long long>::max();
    long long combinedLastChanged = -1;
    size_t sideChanged = 0, presenceChanged = 0, combinedChanged = 0;
    double sideMaxWeight = 0, presenceMaxWeight = 0;
    double maxMidDelta = 0;
    const double sideGainReduction = std::pow(10.0, -1.5 / 20.0);
    const double presenceGainReduction = std::pow(10.0, -1.0 / 20.0);

    std::vector<double> gainSide(kHalf + 1), gainPresence(kHalf + 1);
    std::vector<double> inputRe(kFFT), inputIm(kFFT);
    std::vector<double> sideRe(kFFT), sideIm(kFFT), presenceRe(kFFT), presenceIm(kFFT);
    constexpr size_t ringSize = 4096;
    constexpr size_t ringMask = ringSize - 1;
    std::vector<double> ringSide(ringSize, 0), ringPresence(ringSize, 0);
    long long nextFinalize = 0;
    auto finalizeUntil = [&](long long limit) {
        limit = std::min(limit, (long long)frames);
        while (nextFinalize < limit) {
            const long long sample = nextFinalize++;
            const size_t slot = size_t(sample) & ringMask;
            const double rawSide = ringSide[slot];
            const double rawPresence = ringPresence[slot];
            ringSide[slot] = 0;
            ringPresence[slot] = 0;
            const double gate = protectionGate(sample, protection);
            if (gate <= 0) continue;
            const double deltaSide = rawSide / kStftNorm * gate;
            const double deltaPresence = rawPresence / kStftNorm * gate;
            const double delta = deltaSide + deltaPresence;
            if (delta == 0) continue;
            const size_t base = size_t(sample) * 2;
            const float oldL = audio[base], oldR = audio[base + 1];
            const float newL = float(double(oldL) + delta);
            const float newR = float(double(oldR) - delta);
            if (newL == oldL && newR == oldR) continue;
            audio[base] = newL;
            audio[base + 1] = newR;
            ++combinedChanged;
            combinedFirstChanged = std::min(combinedFirstChanged, sample);
            combinedLastChanged = std::max(combinedLastChanged, sample);
            const int block = int(sample / kBlockFrames);
            if (deltaSide != 0) {
                ++sideChanged;
                sideFirstChanged = std::min(sideFirstChanged, sample);
                sideLastChanged = std::max(sideLastChanged, sample);
                if (block >= 0 && block < fullBlocks && sideMasks[size_t(block)])
                    sideAppliedBlocks[size_t(block)] = true;
            }
            if (deltaPresence != 0) {
                ++presenceChanged;
                presenceFirstChanged = std::min(presenceFirstChanged, sample);
                presenceLastChanged = std::max(presenceLastChanged, sample);
                if (block >= 0 && block < fullBlocks && presenceMasks[size_t(block)])
                    presenceAppliedBlocks[size_t(block)] = true;
            }
            const double beforeMid = 0.5 * (double(oldL) + double(oldR));
            const double afterMid = 0.5 * (double(newL) + double(newR));
            maxMidDelta = std::max(maxMidDelta, std::abs(afterMid - beforeMid));
        }
    };

    for (long long center = 0; center < (long long)frames; center += kHop) {
        if (((center / kHop) & 63) == 0) {
            checkCancel(cancel);
            if (progress) progress(0.5 + 0.45 * double(center) / double(frames));
        }
        const Run* sideRun = runAt(sideRuns, center);
        const Run* presenceRun = runAt(presenceRuns, center);
        double time48 = 0, time812 = 0, timePresence = 0;
        if (sideRun) {
            const double support = runSupportAt(center, *sideRun);
            time48 = clamp01(smoothTargetAt(center, 1, sideMasks, fullBlocks) * support);
            time812 = clamp01(smoothTargetAt(center, 2, sideMasks, fullBlocks) * support);
            if (time48 < 1e-7) time48 = 0;
            if (time812 < 1e-7) time812 = 0;
        }
        if (presenceRun) {
            const double support = runSupportAt(center, *presenceRun);
            timePresence = clamp01(smoothTargetAt(center, 1, presenceMasks, fullBlocks)
                                  * support);
            if (timePresence < 1e-7) timePresence = 0;
        }
        const bool hasSide = time48 > 0 || time812 > 0;
        const bool hasPresence = timePresence > 0;
        if (hasSide || hasPresence) {
            const long long start = center - kHalf;
            for (int j = 0; j < kFFT; ++j) {
                const long long index = start + j;
                double side = 0;
                if (index >= 0 && index < (long long)frames) {
                    side = 0.5 * (double(audio[size_t(2 * index)])
                                - double(audio[size_t(2 * index + 1)]));
                }
                inputRe[size_t(j)] = side * window[size_t(j)];
                inputIm[size_t(j)] = 0;
            }
            fft.forward(inputRe.data(), inputIm.data());
            const double common = std::min(time48, time812);
            bool anySide = false, anyPresence = false;
            for (int k = 0; k <= kHalf; ++k) {
                const double f = double(k) * double(kRate) / double(kFFT);
                double sideWeight = 0;
                if (hasSide) {
                    const double low = smoothStep((f - 4000.0) / 500.0);
                    const double high48 = 1.0 - smoothStep((f - 7500.0) / 500.0);
                    const double low812 = smoothStep((f - 8000.0) / 500.0);
                    const double high812 = 1.0 - smoothStep((f - 11500.0) / 500.0);
                    const double both = low * high812;
                    const double only48 = low * high48;
                    const double only812 = low812 * high812;
                    sideWeight = std::min(1.0, common * both
                        + (time48 - common) * only48
                        + (time812 - common) * only812);
                }
                double presenceWeight = 0;
                if (hasPresence) {
                    const double low = smoothStep((f - 2000.0) / 500.0);
                    const double high = 1.0 - smoothStep((f - 4000.0) / 500.0);
                    presenceWeight = clamp01(timePresence * low * high);
                }
                const double sideDb = 1.5 * sideWeight;
                const double presenceDb = 1.0 * presenceWeight;
                double sideGain = 0, presenceGain = 0;
                if (sideWeight > 0 && sideDb >= presenceDb) {
                    sideGain = std::pow(sideGainReduction, sideWeight) - 1.0;
                    sideMaxWeight = std::max(sideMaxWeight, sideWeight);
                } else if (presenceWeight > 0) {
                    presenceGain = std::pow(presenceGainReduction, presenceWeight) - 1.0;
                    presenceMaxWeight = std::max(presenceMaxWeight, presenceWeight);
                }
                gainSide[size_t(k)] = sideGain;
                gainPresence[size_t(k)] = presenceGain;
                if (sideGain != 0) anySide = true;
                if (presenceGain != 0) anyPresence = true;
            }
            auto render = [&](const std::vector<double>& gain,
                              std::vector<double>& workRe,
                              std::vector<double>& workIm,
                              std::vector<double>& ring) {
                for (int k = 0; k <= kHalf; ++k) {
                    const int mirror = (k == 0 || k == kHalf) ? k : kFFT - k;
                    const double re = inputRe[size_t(k)] * gain[size_t(k)];
                    const double im = inputIm[size_t(k)] * gain[size_t(k)];
                    workRe[size_t(k)] = re;
                    workIm[size_t(k)] = im;
                    if (mirror != k) {
                        workRe[size_t(mirror)] = re;
                        workIm[size_t(mirror)] = -im;
                    }
                }
                fft.inverse(workRe.data(), workIm.data());
                for (int j = 0; j < kFFT; ++j) {
                    const long long index = start + j;
                    if (index < 0 || index >= (long long)frames) continue;
                    ring[size_t(index) & ringMask] += workRe[size_t(j)] / double(kFFT)
                                                     * window[size_t(j)];
                }
            };
            if (anySide) render(gainSide, sideRe, sideIm, ringSide);
            if (anyPresence) render(gainPresence, presenceRe, presenceIm, ringPresence);
        }
        finalizeUntil(center - kHalf + kHop);
    }
    finalizeUntil((long long)frames);

    std::vector<Interval> influenceIntervals;
    auto addInfluence = [&](const std::vector<Run>& runs) {
        for (const Run& run : runs)
            influenceIntervals.push_back({run.supportStart, run.supportEnd});
    };
    addInfluence(sideRuns);
    addInfluence(presenceRuns);
    std::sort(influenceIntervals.begin(), influenceIntervals.end(),
        [](const Interval& a, const Interval& b) { return a.start < b.start; });
    double combinedInfluenceSeconds = 0;
    long long mergedStart = -1, mergedEnd = -1;
    for (const Interval& interval : influenceIntervals) {
        if (mergedStart < 0) {
            mergedStart = interval.start;
            mergedEnd = interval.end;
        } else if (interval.start <= mergedEnd) {
            mergedEnd = std::max(mergedEnd, interval.end);
        } else {
            combinedInfluenceSeconds += double(mergedEnd - mergedStart) / kRate;
            mergedStart = interval.start;
            mergedEnd = interval.end;
        }
    }
    if (mergedStart >= 0)
        combinedInfluenceSeconds += double(mergedEnd - mergedStart) / kRate;
    side.combined.valid = true;
    side.combined.applied = combinedChanged > 0;
    side.combined.changedFrames = (long long)combinedChanged;
    side.combined.changedSeconds = double(combinedChanged) / kRate;
    side.combined.influenceSeconds = combinedInfluenceSeconds;
    side.combined.maxMidDelta = maxMidDelta;
    if (combinedFirstChanged != std::numeric_limits<long long>::max()) {
        side.combined.changedStartSeconds = double(combinedFirstChanged) / kRate;
        side.combined.changedEndSeconds = double(combinedLastChanged + 1) / kRate;
    }
    presence.combined = side.combined;

    // Fill reports.  A report with eligible blocks but no surviving own
    // contribution is not an applied correction.
    if (side.eligibleBlocks > 0) {
        if (sideChanged == 0) {
            side.reason = protection.empty() ? "no-change" : "protected";
        } else {
            side.applied = true;
            side.reason = "applied";
            side.maxWeight = sideMaxWeight;
            side.observedMaxReductionDb = 1.5 * sideMaxWeight;
            side.changedSeconds = double(sideChanged) / kRate;
            side.changedStartSeconds = double(sideFirstChanged) / kRate;
            side.changedEndSeconds = double(sideLastChanged + 1) / kRate;
            side.maxMidDelta = maxMidDelta;
            int appliedBlockCount = 0;
            for (bool applied : sideAppliedBlocks) if (applied) ++appliedBlockCount;
            side.appliedBlocks = appliedBlockCount;
            side.appliedSeconds = double(appliedBlockCount) * double(kBlockFrames) / double(kRate);
            for (int block = 0; block < fullBlocks; ++block)
                side.blocks[size_t(block)].applied = sideAppliedBlocks[size_t(block)];
            for (int block = 0; block < fullBlocks; ++block) {
                if (!sideAppliedBlocks[size_t(block)]) continue;
                int last = block;
                while (last + 1 < fullBlocks && sideAppliedBlocks[size_t(last + 1)]) ++last;
                sideClarity::Range range;
                range.firstBlock = block;
                range.lastBlock = last;
                range.coreStartSeconds = double(block) * kBlockFrames / kRate;
                range.coreEndSeconds = double(last + 1) * kBlockFrames / kRate;
                range.influenceStartSeconds = std::max(0.0, range.coreStartSeconds - 0.25);
                range.influenceEndSeconds = std::min(double(frames) / kRate,
                                                      range.coreEndSeconds + 0.25);
                for (int b = block; b <= last; ++b) {
                    if (sideMasks[size_t(b)] & 1) range.target48 = true;
                    if (sideMasks[size_t(b)] & 2) range.target812 = true;
                }
                side.influenceSeconds += range.influenceEndSeconds - range.influenceStartSeconds;
                side.ranges.push_back(range);
                block = last;
            }
        }
    }
    if (presence.eligibleBlocks > 0) {
        if (presenceChanged == 0) {
            presence.reason = protection.empty() ? "no-change" : "protected";
        } else {
            presence.applied = true;
            presence.reason = "applied";
            presence.maxWeight = presenceMaxWeight;
            presence.observedMaxReductionDb = 1.0 * presenceMaxWeight;
            presence.changedSeconds = double(presenceChanged) / kRate;
            presence.changedStartSeconds = double(presenceFirstChanged) / kRate;
            presence.changedEndSeconds = double(presenceLastChanged + 1) / kRate;
            presence.maxMidDelta = maxMidDelta;
            std::vector<std::string> bands = {"2-4.5"};
            appendRange(presenceMasks, presenceAppliedBlocks, fullBlocks, bands,
                        presence.ranges, presence.appliedSeconds,
                        presence.influenceSeconds, (long long)frames,
                        presence.appliedBlocks);
            for (int block = 0; block < fullBlocks; ++block)
                presence.blocks[size_t(block)].applied = presenceAppliedBlocks[size_t(block)];
        }
    }
    (void)combinedChanged;
    if (progress) progress(1.0);
    return result;
}

} // namespace sidePresence
} // namespace chika
