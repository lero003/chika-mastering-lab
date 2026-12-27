#pragma once
// In-app noise-reduction preview DSP. This is a direct port of the v4
// reference: stage27_features.features27 -> stage27_rule.choice27 ->
// stage27_eval.eval_pair (off / weak / vp_strong), with the same 2048-point
// Hann STFT, 512 hop, centred reflection framing and shared real gain.
#include "Codec.hpp"

#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <cstdio>
#include <functional>
#include <limits>
#include <string>
#include <vector>

namespace chika {
namespace preview {

using std::string;
using std::vector;

constexpr int PN = 2048;
constexpr int PH = 512;
constexpr int PK = PN / 2 + 1;
constexpr double PSR = 48000.0;
constexpr double POWER_NORM = double(PN) * PN * 0.375;

using CancelCheck = std::function<void()>;

struct Spectrum {
    int n = 0;
    int frames = 0;
    int padL = 0;
    int padR = 0;
    vector<double> lre, lim, rre, rim;
};

struct Power {
    int frames = 0;
    vector<double> p;
};

struct Features27 {
    bool valid = false;
    int activeFrames = 0;
    int totalFrames = 0;
    double activeFraction = 0;
    double activeFrameDb = -100.0;
    double flatHfMedian = NAN, flatHfP90 = NAN;
    double hfFloorDb = NAN, hfFloorRelDb = NAN, hfMedianRelDb = NAN;
    double flat58 = NAN, flat812 = NAN, flat1216 = NAN;
    double flatHfIqr = NAN, flatHfGt42 = NAN, flatHfGt50 = NAN;
    double subbandFlatMin = NAN;
    double hfEnvelopeCorr = NAN, hfTimeStdDb = NAN, prominenceMed = NAN;
    double confidence = NAN;
};

struct Decision27 {
    string choice = "off";
    string reason;
    bool forcedOff = false;
};

inline void cancelled(const CancelCheck& cancel) {
    if (cancel) cancel();
}

inline int mirrorIndex(int i, int n) {
    return i < 0 ? -i : (i >= n ? 2 * n - 2 - i : i);
}

inline double binHz(int k) { return double(k) * PSR / PN; }

inline double ramp(double v, double a, double b) {
    double u = (v - a) / (b - a);
    u = std::clamp(u, 0.0, 1.0);
    return u * u * (3.0 - 2.0 * u);
}

inline double dbFloor(double x, double floor) {
    return 10.0 * std::log10(std::max(floor, x));
}

inline vector<int> binsBetween(double lo, double hi, bool includeHi = false) {
    vector<int> out;
    for (int k = 0; k < PK; k++) {
        double f = binHz(k);
        if (f >= lo && (includeHi ? f <= hi : f < hi)) out.push_back(k);
    }
    return out;
}

inline double quantileLinear(const vector<double>& sorted, double q) {
    if (sorted.empty()) return NAN;
    double pos = double(sorted.size() - 1) * q;
    size_t lo = size_t(std::floor(pos));
    double frac = pos - double(lo);
    if (lo + 1 >= sorted.size()) return sorted.back();
    return sorted[lo] + frac * (sorted[lo + 1] - sorted[lo]);
}

inline double medianCopy(vector<double> v) {
    std::sort(v.begin(), v.end());
    return quantileLinear(v, 0.5);
}

inline double percentileCopy(vector<double> v, double q) {
    std::sort(v.begin(), v.end());
    return quantileLinear(v, q);
}

struct DoubleFFT {
    FFTSetupD setup = nullptr;
    DoubleFFT() {
        setup = vDSP_create_fftsetupD(11, kFFTRadix2);
        if (!setup) throw std::bad_alloc();
    }
    ~DoubleFFT() {
        if (setup) vDSP_destroy_fftsetupD(setup);
    }
    DoubleFFT(const DoubleFFT&) = delete;
    DoubleFFT& operator=(const DoubleFFT&) = delete;
};

inline Spectrum stft(const Audio& x, const CancelCheck& cancel = {}) {
    int n = int(x.size() / 2);
    int frames = (PN - PH + n + PH - 1) / PH + 1;
    int padL = PN - PH;
    int padR = (frames - 1) * PH + PN - (padL + n);
    Spectrum s;
    s.n = n;
    s.frames = frames;
    s.padL = padL;
    s.padR = padR;
    size_t items = size_t(frames) * PK;
    s.lre.resize(items);
    s.lim.resize(items);
    s.rre.resize(items);
    s.rim.resize(items);

    vector<double> window(PN);
    for (int j = 0; j < PN; j++) window[j] = 0.5 - 0.5 * std::cos(2.0 * M_PI * j / PN);
    DoubleFFT fft;
    vector<double> re(PN), im(PN);
    DSPDoubleSplitComplex z{re.data(), im.data()};

    for (int f = 0; f < frames; f++) {
        if ((f & 31) == 0) cancelled(cancel);
        for (int ch = 0; ch < 2; ch++) {
            for (int j = 0; j < PN; j++) {
                int idx = mirrorIndex(f * PH + j - padL, n);
                re[j] = window[j] * double(x[size_t(2 * idx + ch)]);
                im[j] = 0.0;
            }
            vDSP_fft_zipD(fft.setup, &z, 1, 11, FFT_FORWARD);
            double* dre = ch == 0 ? &s.lre[size_t(f) * PK] : &s.rre[size_t(f) * PK];
            double* dim = ch == 0 ? &s.lim[size_t(f) * PK] : &s.rim[size_t(f) * PK];
            for (int k = 0; k < PK; k++) {
                dre[k] = re[k];
                dim[k] = im[k];
            }
        }
    }
    return s;
}

inline Power powerOf(const Spectrum& s) {
    Power p;
    p.frames = s.frames;
    p.p.resize(size_t(s.frames) * PK);
    for (int f = 0; f < s.frames; f++) {
        for (int k = 0; k < PK; k++) {
            size_t i = size_t(f) * PK + k;
            double l = s.lre[i] * s.lre[i] + s.lim[i] * s.lim[i];
            double r = s.rre[i] * s.rre[i] + s.rim[i] * s.rim[i];
            p.p[i] = (l + r) * 0.5 / POWER_NORM;
        }
    }
    return p;
}

inline Audio synthesize(const Spectrum& s, const vector<double>& att, const CancelCheck& cancel = {}) {
    int n = s.n;
    int frames = s.frames;
    size_t total = size_t(s.padL + n + s.padR);
    vector<double> accL(total, 0.0), accR(total, 0.0);
    vector<double> window(PN);
    for (int j = 0; j < PN; j++) window[j] = 0.5 - 0.5 * std::cos(2.0 * M_PI * j / PN);
    DoubleFFT fft;
    vector<double> re(PN), im(PN);
    DSPDoubleSplitComplex z{re.data(), im.data()};
    vector<double> gain(PK);

    for (int f = 0; f < frames; f++) {
        if ((f & 31) == 0) cancelled(cancel);
        for (int k = 0; k < PK; k++) gain[k] = std::pow(10.0, -att[size_t(f) * PK + k] / 20.0);
        for (int ch = 0; ch < 2; ch++) {
            const double* xre = ch == 0 ? &s.lre[size_t(f) * PK] : &s.rre[size_t(f) * PK];
            const double* xim = ch == 0 ? &s.lim[size_t(f) * PK] : &s.rim[size_t(f) * PK];
            for (int j = 0; j < PN; j++) {
                int k = j <= PN / 2 ? j : PN - j;
                double g = gain[k];
                re[j] = xre[k] * g;
                im[j] = (j <= PN / 2 ? xim[k] : -xim[k]) * g;
            }
            vDSP_fft_zipD(fft.setup, &z, 1, 11, FFT_INVERSE);
            double* acc = ch == 0 ? accL.data() : accR.data();
            size_t start = size_t(f) * PH;
            for (int j = 0; j < PN; j++) {
                acc[start + j] += (re[j] / PN) * (window[j] / 1.5);
            }
        }
    }
    Audio out(size_t(n) * 2);
    for (int i = 0; i < n; i++) {
        out[size_t(2 * i)] = float(accL[size_t(s.padL + i)]);
        out[size_t(2 * i + 1)] = float(accR[size_t(s.padL + i)]);
    }
    return out;
}

struct Params {
    double beta, maxAttDb, safety, wfLo, wfHi, onsetGuard, toneGuard, sigmaT, sigmaF;
};
constexpr Params WEAK_PARAMS{0.45, 3.0, 1.25, 500.0, 2200.0, 0.75, 0.65, 2.0, 2.0};
constexpr Params STRONG_PARAMS{0.85, 8.0, 1.0, 350.0, 1600.0, 0.65, 0.65, 2.0, 2.0};
constexpr double SILENCE_GATE_LO_DB = -120.0;
constexpr double SILENCE_GATE_HI_DB = -100.0;

inline void gaussian1D(vector<double>& data, int rows, int cols, bool alongRows, double sigma) {
    int radius = int(4.0 * sigma + 0.5);
    vector<double> kernel(2 * radius + 1);
    double sum = 0;
    for (int d = -radius; d <= radius; d++) {
        double w = std::exp(-0.5 * (d / sigma) * (d / sigma));
        kernel[d + radius] = w;
        sum += w;
    }
    for (double& w : kernel) w /= sum;
    vector<double> out(data.size());
    for (int r = 0; r < rows; r++) {
        for (int c = 0; c < cols; c++) {
            double acc = 0;
            for (int d = -radius; d <= radius; d++) {
                int rr = alongRows ? std::clamp(r + d, 0, rows - 1) : r;
                int cc = alongRows ? c : std::clamp(c + d, 0, cols - 1);
                acc += kernel[d + radius] * data[size_t(rr) * cols + cc];
            }
            out[size_t(r) * cols + c] = acc;
        }
    }
    data.swap(out);
}

inline double median17Full(const double* row, int K, int k) {
    std::array<double, 17> v{};
    for (int d = -8; d <= 8; d++) v[d + 8] = row[std::clamp(k + d, 0, K - 1)];
    std::nth_element(v.begin(), v.begin() + 8, v.end());
    return v[8];
}

// scipy.ndimage.percentile_filter(power, 15, size=(189, 1), mode="nearest")
// uses the lower order statistic (not linear interpolation): sorted[28].
inline vector<double> percentileFilter15(const vector<double>& p, int frames, int cols) {
    constexpr int half = 94;
    constexpr int W = 2 * half + 1;
    constexpr size_t rank = 28; // floor((189 - 1) * 0.15)
    vector<double> out(size_t(frames) * cols);
    vector<double> window(W);
    for (int c = 0; c < cols; c++) {
        for (int d = -half; d <= half; d++) {
            int t = std::clamp(d, 0, frames - 1);
            window[d + half] = p[size_t(t) * cols + c];
        }
        std::sort(window.begin(), window.end());
        for (int t = 0; t < frames; t++) {
            out[size_t(t) * cols + c] = window[rank];
            if (t + 1 == frames) break;
            double rem = p[size_t(std::clamp(t - half, 0, frames - 1)) * cols + c];
            auto it = std::lower_bound(window.begin(), window.end(), rem);
            window.erase(it);
            double add = p[size_t(std::clamp(t + half + 1, 0, frames - 1)) * cols + c];
            window.insert(std::upper_bound(window.begin(), window.end(), add), add);
        }
    }
    return out;
}

inline double medianFilter1DAt(const vector<double>& v, int t, int half) {
    std::vector<double> w;
    w.reserve(size_t(2 * half + 1));
    int n = int(v.size());
    for (int d = -half; d <= half; d++) w.push_back(v[size_t(std::clamp(t + d, 0, n - 1))]);
    std::nth_element(w.begin(), w.begin() + half, w.end());
    return w[size_t(half)];
}

inline vector<double> attenuation(const Power& pw, const Params& par,
                                  const CancelCheck& cancel) {
    int frames = pw.frames;
    int cols = PK;
    size_t count = size_t(frames) * cols;
    vector<double> floor = percentileFilter15(pw.p, frames, cols);
    // floor = gaussian_filter1d(floor, sigma_f, axis=1); then axis=0, mode="nearest"
    gaussian1D(floor, frames, cols, false, par.sigmaF);
    gaussian1D(floor, frames, cols, true, par.sigmaT);

    vector<double> att(count, 0.0);
    vector<double> peakiness(count, 0.0);
    for (int f = 0; f < frames; f++) {
        if ((f & 31) == 0) cancelled(cancel);
        const double* row = &pw.p[size_t(f) * cols];
        for (int k = 0; k < cols; k++) {
            double med = median17Full(row, cols, k);
            peakiness[size_t(f) * cols + k] = dbFloor(row[k], 1e-15) - dbFloor(med, 1e-15);
        }
    }
    double gminSq = std::pow(10.0, -par.maxAttDb / 10.0);
    for (int f = 0; f < frames; f++) {
        for (int k = 0; k < cols; k++) {
            size_t i = size_t(f) * cols + k;
            double fnoise = floor[i] * par.safety;
            double ratio = pw.p[i] / (fnoise + 1e-12);
            double keep = 1.0 - par.beta / std::max(ratio, 1e-6);
            keep = std::clamp(keep, gminSq, 1.0);
            double a = -10.0 * std::log10(keep);
            a *= ramp(binHz(k), par.wfLo, par.wfHi);
            double tone = 1.0 - par.toneGuard * ramp(peakiness[i], 6.0, 14.0);
            att[i] = a * tone;
        }
    }

    static const vector<int> bandBins = binsBetween(200.0, 12000.0, true);
    vector<double> e(frames);
    for (int f = 0; f < frames; f++) {
        double sum = 0;
        for (int k : bandBins) sum += pw.p[size_t(f) * cols + k];
        e[size_t(f)] = dbFloor(sum, 1e-15);
    }
    vector<double> flux(frames, 0.0);
    for (int f = 1; f < frames; f++) flux[size_t(f)] = std::max(0.0, e[size_t(f)] - e[size_t(f - 1)]);
    vector<double> fluxBase(frames);
    for (int f = 0; f < frames; f++) fluxBase[size_t(f)] = medianFilter1DAt(flux, f, 12);
    vector<double> onset(frames);
    for (int f = 0; f < frames; f++) onset[size_t(f)] = ramp(flux[size_t(f)] - fluxBase[size_t(f)], 3.0, 10.0);
    vector<double> spread(frames);
    for (int f = 0; f < frames; f++) {
        double m = 0;
        for (int d = -2; d <= 2; d++) m = std::max(m, onset[size_t(std::clamp(f + d, 0, frames - 1))]);
        spread[size_t(f)] = m;
    }
    for (int f = 0; f < frames; f++) {
        double keep = 1.0 - par.onsetGuard * spread[size_t(f)];
        for (int k = 0; k < cols; k++) att[size_t(f) * cols + k] *= keep;
    }

    gaussian1D(att, frames, cols, false, par.sigmaF);
    gaussian1D(att, frames, cols, true, par.sigmaT);
    for (int f = 0; f < frames; f++) {
        double frameSum = 0;
        for (int k = 0; k < cols; k++) frameSum += pw.p[size_t(f) * cols + k];
        double gate = ramp(dbFloor(frameSum, 1e-30), SILENCE_GATE_LO_DB, SILENCE_GATE_HI_DB);
        for (int k = 0; k < cols; k++) {
            size_t i = size_t(f) * cols + k;
            att[i] = std::clamp(att[i], 0.0, par.maxAttDb) * gate;
        }
    }
    return att;
}

inline double flatnessBins(const double* row, const vector<int>& bins) {
    double logSum = 0, sum = 0;
    for (int k : bins) {
        double q = row[k] + 1e-18;
        logSum += std::log(q);
        sum += q;
    }
    double n = double(bins.size());
    return std::exp(logSum / n) / (sum / n);
}

inline double mean(const vector<double>& v) {
    double s = 0;
    for (double x : v) s += x;
    return v.empty() ? NAN : s / double(v.size());
}

inline double stddev(const vector<double>& v) {
    if (v.empty()) return NAN;
    double m = mean(v), s = 0;
    for (double x : v) s += (x - m) * (x - m);
    return std::sqrt(s / double(v.size()));
}

inline void applyVP(vector<double>& att, const Power& pw, const CancelCheck& cancel) {
    int frames = pw.frames;
    int cols = PK;
    static const vector<int> vocalBins = binsBetween(1000.0, 5000.0, false);
    vector<double> fv(frames);
    for (int f = 0; f < frames; f++) {
        if ((f & 63) == 0) cancelled(cancel);
        fv[size_t(f)] = flatnessBins(&pw.p[size_t(f) * cols], vocalBins);
    }
    // ndi.gaussian_filter1d(flatness, 1.0, mode="nearest")
    gaussian1D(fv, frames, 1, true, 1.0);
    vector<double> vac(cols);
    for (int k = 0; k < cols; k++) {
        double f = binHz(k);
        vac[size_t(k)] = ramp(f, 800.0, 1500.0) * (1.0 - ramp(f, 5000.0, 7000.0));
    }
    for (int f = 0; f < frames; f++) {
        double guard = 1.0 - ramp(fv[size_t(f)], 0.10, 0.40);
        for (int k = 0; k < cols; k++) {
            att[size_t(f) * cols + k] *= 1.0 - 0.85 * guard * vac[size_t(k)];
        }
    }
}

inline Features27 features27FromPower(const Power& pw, const CancelCheck& cancel = {}) {
    Features27 out;
    int frames = pw.frames;
    int cols = PK;
    out.totalFrames = frames;

    static const vector<int> midBins = binsBetween(350.0, 5000.0, false);
    static const vector<int> hfBins = binsBetween(5000.0, 16000.0, false);
    static const vector<int> sub1Bins = binsBetween(5000.0, 8000.0, false);
    static const vector<int> sub2Bins = binsBetween(8000.0, 12000.0, false);
    static const vector<int> sub3Bins = binsBetween(12000.0, 16000.0, false);

    vector<double> midSum(frames, 0.0), hfSum(frames, 0.0), totalSum(frames, 0.0);
    vector<char> activeBase(frames, 0), activeAll(frames, 0);
    int nActive = 0;
    for (int f = 0; f < frames; f++) {
        const double* row = &pw.p[size_t(f) * cols];
        double mid = 0, hf = 0, total = 0;
        for (int k : midBins) mid += row[k];
        for (int k : hfBins) hf += row[k];
        for (int k = 0; k < cols; k++) total += row[k];
        midSum[size_t(f)] = mid;
        hfSum[size_t(f)] = hf;
        totalSum[size_t(f)] = total;
        double level = dbFloor(mid + hf, 1e-30);
        if (level >= -100.0) activeBase[size_t(f)] = 1;
        if (dbFloor(total, 1e-30) >= -100.0) activeAll[size_t(f)] = 1;
        if (activeBase[size_t(f)]) nActive++;
    }
    out.activeFrames = nActive;
    out.activeFraction = frames ? double(nActive) / double(frames) : 0.0;
    out.activeFrameDb = -100.0;
    out.valid = nActive >= std::max(16, int(std::ceil(0.25 * double(frames))));
    if (nActive == 0) return out;

    vector<double> flBase, hfdbBase, middbBase;
    flBase.reserve(size_t(nActive));
    hfdbBase.reserve(size_t(nActive));
    middbBase.reserve(size_t(nActive));
    for (int f = 0; f < frames; f++) {
        if (!activeBase[size_t(f)]) continue;
        flBase.push_back(flatnessBins(&pw.p[size_t(f) * cols], hfBins));
        double hfdb = dbFloor(hfSum[size_t(f)], 1e-30);
        double middb = dbFloor(midSum[size_t(f)], 1e-30);
        hfdbBase.push_back(hfdb);
        middbBase.push_back(middb);
    }
    out.flatHfMedian = medianCopy(flBase);
    out.flatHfP90 = percentileCopy(flBase, 0.90);
    int kLow = std::max(1, int(std::ceil(0.30 * double(nActive))));
    vector<int> activeIndices;
    activeIndices.reserve(size_t(nActive));
    for (int f = 0; f < frames; f++) if (activeBase[size_t(f)]) activeIndices.push_back(f);
    vector<size_t> order(static_cast<size_t>(nActive));
    for (int i = 0; i < nActive; i++) order[size_t(i)] = size_t(i);
    std::stable_sort(order.begin(), order.end(), [&](size_t a, size_t b) {
        double ma = midSum[size_t(activeIndices[a])];
        double mb = midSum[size_t(activeIndices[b])];
        return ma < mb;
    });
    vector<double> lowHf, lowRel, allRel;
    lowHf.reserve(size_t(kLow));
    lowRel.reserve(size_t(kLow));
    allRel.reserve(size_t(nActive));
    for (int i = 0; i < nActive; i++) {
        size_t j = order[size_t(i)];
        allRel.push_back(hfdbBase[j] - middbBase[j]);
        if (i < kLow) {
            lowHf.push_back(hfdbBase[j]);
            lowRel.push_back(hfdbBase[j] - middbBase[j]);
        }
    }
    out.hfFloorDb = medianCopy(lowHf);
    out.hfFloorRelDb = medianCopy(lowRel);
    out.hfMedianRelDb = medianCopy(allRel);

    if (!out.valid) return out;

    vector<double> flAll, sub1, sub2, sub3, hfdbAll, middbAll, prominence;
    int nAll = 0;
    for (int f = 0; f < frames; f++) if (activeAll[size_t(f)]) nAll++;
    flAll.reserve(size_t(nAll));
    sub1.reserve(size_t(nAll));
    sub2.reserve(size_t(nAll));
    sub3.reserve(size_t(nAll));
    hfdbAll.reserve(size_t(nAll));
    middbAll.reserve(size_t(nAll));
    prominence.reserve(size_t(nAll));
    vector<double> hfRow(hfBins.size());
    for (int f = 0; f < frames; f++) {
        if ((f & 63) == 0) cancelled(cancel);
        if (!activeAll[size_t(f)]) continue;
        const double* row = &pw.p[size_t(f) * cols];
        flAll.push_back(flatnessBins(row, hfBins));
        sub1.push_back(flatnessBins(row, sub1Bins));
        sub2.push_back(flatnessBins(row, sub2Bins));
        sub3.push_back(flatnessBins(row, sub3Bins));
        hfdbAll.push_back(dbFloor(hfSum[size_t(f)], 1e-30));
        middbAll.push_back(dbFloor(midSum[size_t(f)], 1e-30));
        for (size_t j = 0; j < hfBins.size(); j++) hfRow[j] = row[hfBins[j]];
        double maxProm = 0;
        for (size_t j = 0; j < hfRow.size(); j++) {
            std::array<double,17> w{};
            for (int d = -8; d <= 8; d++)
                w[size_t(d+8)] = hfRow[size_t(std::clamp(int(j) + d, 0, int(hfRow.size()) - 1))];
            std::nth_element(w.begin(), w.begin() + 8, w.end());
            double med = w[8];
            maxProm = std::max(maxProm, hfRow[j] / (med + 1e-30));
        }
        prominence.push_back(maxProm);
    }
    double p25 = percentileCopy(flAll, 0.25);
    double p75 = percentileCopy(flAll, 0.75);
    out.flatHfIqr = p75 - p25;
    int gt42 = 0, gt50 = 0;
    for (double v : flAll) {
        if (v >= 0.42) gt42++;
        if (v >= 0.50) gt50++;
    }
    out.flatHfGt42 = flAll.empty() ? NAN : double(gt42) / double(flAll.size());
    out.flatHfGt50 = flAll.empty() ? NAN : double(gt50) / double(flAll.size());
    out.flat58 = medianCopy(sub1);
    out.flat812 = medianCopy(sub2);
    out.flat1216 = medianCopy(sub3);
    out.subbandFlatMin = std::min({out.flat58, out.flat812, out.flat1216});
    double sh = stddev(hfdbAll), sm = stddev(middbAll);
    if (sh > 0 && sm > 0) {
        double mh = mean(hfdbAll), mm = mean(middbAll), cov = 0;
        for (size_t i = 0; i < hfdbAll.size(); i++) cov += (hfdbAll[i] - mh) * (middbAll[i] - mm);
        cov /= double(hfdbAll.size());
        out.hfEnvelopeCorr = cov / (sh * sm);
    } else {
        out.hfEnvelopeCorr = 0.0;
    }
    out.hfTimeStdDb = sh;
    out.prominenceMed = medianCopy(prominence);
    out.confidence = std::clamp(1.0 - out.flatHfIqr / 0.26, 0.0, 1.0);
    return out;
}

inline Features27 features27(const Audio& x, const CancelCheck& cancel = {}) {
    Spectrum s = stft(x, cancel);
    return features27FromPower(powerOf(s), cancel);
}

inline string format2(double v) {
    char b[64];
    std::snprintf(b, sizeof(b), "%.2f", v);
    return b;
}
inline string format3(double v) {
    char b[64];
    std::snprintf(b, sizeof(b), "%.3f", v);
    return b;
}

inline Decision27 choose27(const Features27& f) {
    Decision27 d;
    if (!f.valid) {
        d.choice = "off";
        d.reason = "invalid: active_frames " + std::to_string(f.activeFrames) + "/" + std::to_string(f.totalFrames);
        d.forcedOff = true;
        return d;
    }
    if (!std::isfinite(f.flatHfMedian) || !std::isfinite(f.hfFloorRelDb) ||
        !std::isfinite(f.flatHfIqr) || !std::isfinite(f.confidence)) {
        d.choice = "off";
        d.reason = "non-finite feature";
        d.forcedOff = true;
        return d;
    }
    if (!(f.confidence >= 0.0 && f.confidence <= 1.0)) {
        d.choice = "off";
        d.reason = "invalid confidence";
        d.forcedOff = true;
        return d;
    }
    const double amountFloorDb = -10.5, amountHighDb = 3.0;
    const double flatVp = 0.42, flatWeak = 0.36, confidenceMin = 0.5;
    const double highFlatVp = 0.53, highFlatWeak = 0.48;
    double flat = f.flatHfMedian, amount = f.hfFloorRelDb, conf = f.confidence;
    if (amount < amountFloorDb) {
        d.choice = "off";
        d.reason = "amount_db " + format2(amount) + " < -10.5 (low relative background)";
        return d;
    }
    if (amount >= amountHighDb) {
        if (flat >= highFlatVp && conf >= confidenceMin) {
            d.choice = "vp_strong";
            d.reason = "high amount " + format2(amount) + "; flat " + format3(flat) + ">=" + format3(highFlatVp) +
                       "; confidence " + format2(conf) + ">=" + format2(confidenceMin);
        } else if (flat >= highFlatWeak) {
            d.choice = "weak";
            d.reason = "high amount " + format2(amount) + "; weak branch flat " + format3(flat) + ">=" + format3(highFlatWeak);
        } else {
            d.choice = "off";
            d.reason = "high amount " + format2(amount) + "; flat " + format3(flat) + "<" + format3(highFlatWeak);
        }
        return d;
    }
    if (flat >= flatVp) {
        if (conf >= confidenceMin) {
            d.choice = "vp_strong";
            d.reason = "flat " + format3(flat) + ">=" + format3(flatVp) + "; confidence " + format2(conf) + ">=" + format2(confidenceMin);
        } else {
            d.choice = "weak";
            d.reason = "flat " + format3(flat) + ">=" + format3(flatVp) + " but confidence " + format2(conf) + "<" + format2(confidenceMin) + " → weak";
        }
        return d;
    }
    if (flat >= flatWeak) {
        d.choice = "weak";
        d.reason = "flat " + format3(flat) + ">=" + format3(flatWeak);
    } else {
        d.choice = "off";
        d.reason = "flat " + format3(flat) + "<" + format3(flatWeak);
    }
    return d;
}

inline Audio reduceNoise(const Spectrum& s, const Power& pw, const string& method,
                         const CancelCheck& cancel = {}) {
    vector<double> att;
    if (method == "weak") {
        att = attenuation(pw, WEAK_PARAMS, cancel);
    } else if (method == "vp_strong") {
        att = attenuation(pw, STRONG_PARAMS, cancel);
        applyVP(att, pw, cancel);
    } else {
        throw std::runtime_error("noise preview method is invalid");
    }
    return synthesize(s, att, cancel);
}

inline Audio reduceNoise(const Audio& x, const string& method, const CancelCheck& cancel = {}) {
    if (method == "off") return x;
    Spectrum s = stft(x, cancel);
    return reduceNoise(s, powerOf(s), method, cancel);
}

} // namespace preview
} // namespace chika
