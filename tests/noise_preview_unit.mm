// C++ unit checks for diagnostic edge cases that finite audio cannot easily
// produce. Run alongside tests/noise_preview.py.
#include "../engine/NoisePreview.hpp"

#include <cassert>
#include <cmath>
#include <cstdio>

using namespace chika::preview;

static Features27 base() {
    Features27 f;
    f.valid = true;
    f.activeFrames = 1129;
    f.totalFrames = 1129;
    f.flatHfMedian = 0.50;
    f.hfFloorRelDb = -5.0;
    f.flatHfIqr = 0.10;
    f.confidence = 0.60;
    return f;
}

int main() {
    {
        auto f = base();
        f.valid = false;
        auto d = choose27(f);
        assert(d.forcedOff && d.choice == "off");
    }
    {
        auto f = base();
        f.flatHfMedian = NAN;
        auto d = choose27(f);
        assert(d.forcedOff && d.choice == "off" && d.reason == "non-finite feature");
    }
    {
        auto f = base();
        f.flatHfIqr = INFINITY;
        auto d = choose27(f);
        assert(d.forcedOff && d.choice == "off" && d.reason == "non-finite feature");
    }
    {
        auto f = base();
        f.confidence = NAN;
        auto d = choose27(f);
        assert(d.forcedOff && d.choice == "off" && d.reason == "non-finite feature");
    }
    {
        auto f = base();
        f.confidence = 1.01;
        auto d = choose27(f);
        assert(d.forcedOff && d.choice == "off" && d.reason == "invalid confidence");
    }
    {
        auto f = base();
        f.flatHfMedian = 0.30;
        auto d = choose27(f);
        assert(!d.forcedOff && d.choice == "off" && d.reason == "flat 0.300<0.360");
    }
    {
        auto f = base();
        f.flatHfMedian = 0.40;
        auto d = choose27(f);
        assert(!d.forcedOff && d.choice == "weak" && d.reason == "flat 0.400>=0.360");
    }
    {
        auto f = base();
        f.flatHfMedian = 0.45;
        auto d = choose27(f);
        assert(!d.forcedOff && d.choice == "vp_strong");
    }
    {
        auto f = base();
        f.flatHfMedian = 0.45;
        f.confidence = 0.30;
        auto d = choose27(f);
        assert(!d.forcedOff && d.choice == "weak");
    }
    {
        auto f = base();
        f.hfFloorRelDb = -11.0;
        auto d = choose27(f);
        assert(!d.forcedOff && d.choice == "off" && d.reason == "amount_db -11.00 < -10.5 (low relative background)");
    }
    {
        auto f = base();
        f.hfFloorRelDb = 3.5;
        f.flatHfMedian = 0.49;
        auto d = choose27(f);
        assert(!d.forcedOff && d.choice == "weak");
    }
    {
        auto f = base();
        f.hfFloorRelDb = 3.5;
        f.flatHfMedian = 0.55;
        auto d = choose27(f);
        assert(!d.forcedOff && d.choice == "vp_strong");
    }
    {
        Features27 f;
        f.valid = false;
        chika::Audio silence(96000, 0.0f);
        auto got = features27(silence);
        assert(!got.valid && got.activeFrames == 0 && got.totalFrames == got.totalFrames);
        auto d = choose27(got);
        assert(d.forcedOff && d.choice == "off");
    }
    std::puts("PASS non-finite / invalid / threshold choices");
    return 0;
}
