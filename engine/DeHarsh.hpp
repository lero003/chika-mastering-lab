#pragma once
#include "DSP.hpp"
#include <new>
#include <stdexcept>

namespace chika {
// Offline, stereo-linked De-Harsh processing.
//
// The five settings are the user-facing 0=OFF, 1=弱, 2=中, 3=強, 4=極 modes.
// OFF is never instantiated. Non-OFF settings use the same 2048-sample
// Hann STFT (75% overlap) as the existing tone correction.
struct DeHarshSettings {
    float cutoffHz;
    float thresholdDB;
    float slope;
    float maxReductionDB;
    float envelopeSpread;
    float attackMs;
    float releaseMs;
};

inline constexpr DeHarshSettings deHarshSettings[5] = {
    {16000.f, 0.f, 0.f, 0.f, 0.f, 0.f, 0.f},                         // OFF
    {16000.f, 6.5f, 0.80f, 5.0f, 1.f / 3.f, 16.f, 120.f},            // 弱
    {15000.f, 5.5f, 1.10f, 8.0f, 1.f / 3.f, 14.f, 180.f},            // 中
    {14500.f, 4.5f, 1.40f, 12.0f, 0.5f, 12.f, 240.f},                // 強
    {13500.f, 3.5f, 1.70f, 16.0f, 0.6f, 10.f, 300.f}                 // 極
};
inline constexpr int deHarshModeCount = 5;

class DeHarshFilter {
    static constexpr float powerSmoothingMs = 30.f;
    static constexpr int envelopeSides = 6;
    static constexpr int controlDelay = N / H; // 4 hops = 42.7 ms

    FFTSetup fft = vDSP_create_fftsetup(11, kFFTRadix2);
    FFTSetup longFFT = vDSP_create_fftsetup(12, kFFTRadix2);
    array<float, N> window{};
    array<float, bins> band{};
    vector<float> gainKernel;
    array<float, envelopeSides * 2> envelopeRatios{};
    int gainRadius = 0;
    double b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0;
    const DeHarshSettings& setting;

    static int gaussianKernel(vector<float>& kernel, float sigma) {
        const int radius = max(1, int(ceilf(3.f * sigma)));
        kernel.resize(size_t(2 * radius + 1));
        double sum = 0;
        for (int d = -radius; d <= radius; ++d) {
            const double w = exp(-0.5 * double(d) * double(d) / (double(sigma) * double(sigma)));
            kernel[size_t(d + radius)] = float(w);
            sum += w;
        }
        for (float& v : kernel) v = float(double(v) / sum);
        return radius;
    }

    static int safeIndex(int index, int n) {
        return clamp(mirror(index, n), 0, n - 1);
    }

public:
    explicit DeHarshFilter(const DeHarshSettings& config) : setting(config) {
        if (!fft || !longFFT) throw bad_alloc();
        for (int j = 0; j < N; ++j)
            window[j] = .5f - .5f * cosf(2.f * float(M_PI) * float(j) / float(N));
        for (int k = 0; k < bins; ++k) {
            const double frequency = double(k * rate) / N;
            const double low = ramp(frequency, 3500.0, 4500.0);
            const double high = 1.0 - ramp(frequency, 13500.0, 15000.0);
            band[k] = float(low * high);
        }

        // A broad, symmetric, log-frequency neighbourhood in dB. Sampling
        // six points on each side (up to the preset's envelopeSpread: 1/3
        // octave for 弱/中, 1/2 octave for 強, and 0.6 octave for 極) and
        // taking the median tracks the local underlying spectrum without
        // following a peak, a 200–800 Hz sibilance/shimmer resonance, or a
        // single-frame noise fluctuation.
        for (int i = 0; i < envelopeSides; ++i) {
            const float step = setting.envelopeSpread * float(i + 1) / float(envelopeSides);
            const float offset = step;
            envelopeRatios[size_t(i)] = powf(2.f, -offset);
            envelopeRatios[size_t(envelopeSides * 2 - 1 - i)] = powf(2.f, offset);
        }

        // Causal 2nd-order Butterworth low-pass. A zero-phase STFT rolloff
        // rings before abrupt transients; this biquad gives the same
        // 12 dB/oct asymptote without pre-echo.
        const double w0 = 2.0 * M_PI * double(setting.cutoffHz) / double(rate);
        const double alpha = sin(w0) / (2.0 * 0.7071067811865476);
        const double a0 = 1.0 + alpha;
        b0 = (1.0 - cos(w0)) * 0.5 / a0;
        b1 = (1.0 - cos(w0)) / a0;
        b2 = b0;
        a1 = -2.0 * cos(w0) / a0;
        a2 = (1.0 - alpha) / a0;

        gainRadius = gaussianKernel(gainKernel, 1.2f);
    }
    DeHarshFilter(const DeHarshFilter&) = delete;
    DeHarshFilter& operator=(const DeHarshFilter&) = delete;
    ~DeHarshFilter() {
        vDSP_destroy_fftsetup(longFFT);
        vDSP_destroy_fftsetup(fft);
    }

    Audio process(const Audio& x) {
        const int n = int(x.size() / 2);
        Audio out = x;
        if (n < N) return out;

        vector<float> analysisLRe(N), analysisLIm(N), analysisRRe(N), analysisRIm(N);
        vector<float> cepRe(N), cepIm(N);
        vector<float> longLRe(2 * N), longLIm(2 * N), longRRe(2 * N), longRIm(2 * N);
        vector<float> kernelRe(2 * N), kernelIm(2 * N);
        vector<float> power(bins), smoothedPower(bins), logPower(bins), target(bins), smoothed(bins), state(bins);
        vector<float> applied(bins);
        vector<vector<float>> history(controlDelay, vector<float>(bins, 0.f));
        DSPSplitComplex analysisL{analysisLRe.data(), analysisLIm.data()};
        DSPSplitComplex analysisR{analysisRRe.data(), analysisRIm.data()};
        DSPSplitComplex cepstrum{cepRe.data(), cepIm.data()};
        DSPSplitComplex longL{longLRe.data(), longLIm.data()};
        DSPSplitComplex longR{longRRe.data(), longRIm.data()};
        DSPSplitComplex kernel{kernelRe.data(), kernelIm.data()};
        fill(smoothedPower.begin(), smoothedPower.end(), 0.f);
        fill(state.begin(), state.end(), 0.f);

        const float powerSmooth = expf(-float(H) / (powerSmoothingMs * .001f * float(rate)));
        const float attack = expf(-float(H) / (setting.attackMs * .001f * float(rate)));
        const float release = expf(-float(H) / (setting.releaseMs * .001f * float(rate)));
        const float logFactor = float(log(10.0)) * .05f; // 10^(-dB/20)
        const int frames = (n + H - 1) / H + 5;
        const float norm = 1.f / (float(2 * N) * 1.5f);

        for (int i = 0; i < frames; ++i) {
            const int offset = i * H - N;
            for (int j = 0; j < N; ++j) {
                const int sample = 2 * safeIndex(offset + j, n);
                analysisLRe[j] = window[j] * x[sample];
                analysisRRe[j] = window[j] * x[sample + 1];
                analysisLIm[j] = 0.f;
                analysisRIm[j] = 0.f;
            }
            vDSP_fft_zip(fft, &analysisL, 1, 11, FFT_FORWARD);
            vDSP_fft_zip(fft, &analysisR, 1, 11, FFT_FORWARD);
            for (int k = 0; k < bins; ++k) {
                const float pl = analysisLRe[k] * analysisLRe[k] + analysisLIm[k] * analysisLIm[k];
                const float pr = analysisRRe[k] * analysisRRe[k] + analysisRIm[k] * analysisRIm[k];
                power[k] = .5f * (pl + pr);
                smoothedPower[k] = powerSmooth * smoothedPower[k] + (1.f - powerSmooth) * power[k];
                logPower[k] = 10.f * log10f(max(smoothedPower[k], 1.e-20f));
            }

            fill(target.begin(), target.end(), 0.f);
            for (int k = 0; k < bins; ++k) {
                if (band[k] <= 0.f) continue;
                float neighbours[envelopeSides * 2];
                for (int d = 0; d < envelopeSides * 2; ++d) {
                    const float position = float(k) * envelopeRatios[size_t(d)];
                    const int low = min(int(position), bins - 1);
                    const int high = min(low + 1, bins - 1);
                    const float fraction = position - float(low);
                    neighbours[d] = logPower[size_t(low)] * (1.f - fraction) + logPower[size_t(high)] * fraction;
                }
                sort(neighbours, neighbours + envelopeSides * 2);
                const float envelope = .5f * (neighbours[envelopeSides - 1] + neighbours[envelopeSides]);
                const float excess = max(0.f, logPower[k] - envelope - setting.thresholdDB);
                target[k] = band[k] * min(setting.maxReductionDB, setting.slope * excess);
            }

            // Frequency-direction gain smoothing is deliberately narrow:
            // wide enough to follow a Hann main lobe without leaving
            // single-bin notches, narrow enough to retain the peak.
            fill(smoothed.begin(), smoothed.end(), 0.f);
            for (int k = 0; k < bins; ++k) {
                float value = 0.f;
                for (int d = -gainRadius; d <= gainRadius; ++d) {
                    const int j = clamp(k + d, 0, bins - 1);
                    value += gainKernel[size_t(d + gainRadius)] * target[size_t(j)];
                }
                smoothed[k] = value;
            }

            for (int k = 0; k < bins; ++k) {
                float& value = state[k];
                const float wanted = smoothed[k];
                const float coefficient = wanted > value ? attack : release;
                value = coefficient * value + (1.f - coefficient) * wanted;
            }

            // A frame's analysis window contains 4 hops of future samples.
            // Use the gain from 4 frames ago for today's synthesis frame so
            // the applied gain depends only on audio up to this frame's
            // start. Combined with the minimum-phase gain below, the output
            // before any transient is strictly independent of that transient.
            const int slot = i % controlDelay;
            applied = history[size_t(slot)];
            history[size_t(slot)] = state;

            float largestReduction = 0.f;
            for (int k = 0; k < bins; ++k) largestReduction = max(largestReduction, applied[k]);
            if (largestReduction < 1.e-4f) continue;

            // Minimum-phase conversion via the real cepstrum. The minimum-
            // phase impulse response is causal on its own, so the dynamic
            // filter has no pre-ringing and does not need an onset gate.
            for (int k = 0; k < bins; ++k) {
                cepRe[k] = -logFactor * applied[k];
            }
            fill(cepIm.begin(), cepIm.end(), 0.f);
            for (int k = 1; k < N / 2; ++k) cepRe[N - k] = cepRe[k];
            vDSP_fft_zip(fft, &cepstrum, 1, 11, FFT_INVERSE);
            for (int j = 0; j < N; ++j) {
                cepRe[j] /= float(N);
                cepIm[j] = 0.f;
            }
            for (int j = 1; j < N / 2; ++j) cepRe[j] *= 2.f;
            for (int j = N / 2 + 1; j < N; ++j) cepRe[j] = 0.f;
            vDSP_fft_zip(fft, &cepstrum, 1, 11, FFT_FORWARD);

            for (int k = 0; k < bins; ++k) {
                const float magnitude = expf(cepRe[k]);
                const float phase = (k == 0 || k == N / 2) ? 0.f : cepIm[k];
                const float real = magnitude * cosf(phase) - 1.f;
                const float imag = magnitude * sinf(phase);
                cepRe[k] = real;
                cepIm[k] = imag;
                if (k > 0 && k < N / 2) {
                    cepRe[N - k] = real;
                    cepIm[N - k] = -imag;
                }
            }
            vDSP_fft_zip(fft, &cepstrum, 1, 11, FFT_INVERSE);
            for (int j = 0; j < 2 * N; ++j) {
                kernelRe[j] = j < N ? cepRe[j] / float(N) : 0.f;
                kernelIm[j] = 0.f;
            }
            vDSP_fft_zip(longFFT, &kernel, 1, 12, FFT_FORWARD);

            for (int j = 0; j < 2 * N; ++j) {
                const int sample = j < N ? 2 * safeIndex(offset + j, n) : 0;
                longLRe[j] = j < N ? window[j] * x[sample] : 0.f;
                longRRe[j] = j < N ? window[j] * x[sample + 1] : 0.f;
                longLIm[j] = 0.f;
                longRIm[j] = 0.f;
            }
            vDSP_fft_zip(longFFT, &longL, 1, 12, FFT_FORWARD);
            vDSP_fft_zip(longFFT, &longR, 1, 12, FFT_FORWARD);
            for (int j = 0; j < 2 * N; ++j) {
                const float hr = kernelRe[j], hi = kernelIm[j];
                const float lr = longLRe[j], li = longLIm[j];
                const float rr = longRRe[j], ri = longRIm[j];
                longLRe[j] = lr * hr - li * hi;
                longLIm[j] = lr * hi + li * hr;
                longRRe[j] = rr * hr - ri * hi;
                longRIm[j] = rr * hi + ri * hr;
            }
            vDSP_fft_zip(longFFT, &longL, 1, 12, FFT_INVERSE);
            vDSP_fft_zip(longFFT, &longR, 1, 12, FFT_INVERSE);
            for (int j = max(0, -offset); j < min(N, n - offset); ++j) {
                const float windowed = window[j] * norm;
                const int at = 2 * (offset + j);
                out[at] += longLRe[j] * windowed;
                out[at + 1] += longRRe[j] * windowed;
            }
        }

        // Transposed direct-form II, stereo-linked coefficients and
        // independent channel state. Final causal low-pass stage.
        double l1 = 0, l2 = 0, r1 = 0, r2 = 0;
        for (int i = 0; i < n; ++i) {
            const double xl = out[2 * i], xr = out[2 * i + 1];
            const double yl = b0 * xl + l1;
            l1 = b1 * xl - a1 * yl + l2;
            l2 = b2 * xl - a2 * yl;
            const double yr = b0 * xr + r1;
            r1 = b1 * xr - a1 * yr + r2;
            r2 = b2 * xr - a2 * yr;
            out[2 * i] = float(yl);
            out[2 * i + 1] = float(yr);
        }
        return out;
    }
};

inline Audio deHarsh(const Audio& x, int preset, float cutoffOverrideHz = 0.f) {
    if (preset <= 0) return x;
    const int mode = min(preset, deHarshModeCount - 1);
    if (!(cutoffOverrideHz > 0.f)) {
        // Keep the original instantiation path untouched for the OFF case so
        // the established 弱/中/強/極 outputs retain their exact rounding.
        DeHarshFilter filter(deHarshSettings[mode]);
        return filter.process(x);
    }
    // PreserveAir may move only the fixed low-pass cutoff.  The dynamic
    // suppression thresholds, attack/release and spectral envelope remain
    // exactly those of the selected 弱/中/強/極 mode.
    DeHarshSettings settings = deHarshSettings[mode];
    settings.cutoffHz = cutoffOverrideHz;
    DeHarshFilter filter(settings);
    return filter.process(x);
}
}
