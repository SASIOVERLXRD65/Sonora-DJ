// Self-generated transients and tones only. Run the real public C bridge.
#include "MeloDJ.h"
#include <algorithm>
#include <array>
#include <cassert>
#include <ctime>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <new>
#include <vector>

namespace {
constexpr int hz = 44100;
int allocations = 0;
}

#ifndef SAN
void *operator new(std::size_t bytes) {
    ++allocations;
    if (auto *p = std::malloc(bytes)) return p;
    throw std::bad_alloc();
}
void operator delete(void *p) noexcept { std::free(p); }
void operator delete(void *p, std::size_t) noexcept { std::free(p); }
#endif

// Route A only to L, B only to R, so that a missing or drifting incoming
// transient can't hide under the outgoing deck. Measure after time stretch.
static void checkAttacks(double bpm) {
    auto *m = dj_create();
    assert(m);
    for (int side = 0; side < 2; ++side) {
        std::vector<int16_t> samples(2 * hz * 22);
        for (int i = 0; i < 22 * hz; ++i) {
            double t = double(i) / hz - (side ? .45 : .215);
            if (t >= 0 && std::fmod(t, 60 / (side ? bpm : 120)) < .018)
                samples[2 * i + side] = 24000;
        }
        auto *pcm = dj_pcm();
        assert(dj_append(pcm, samples.data(), hz * 22));
        assert(dj_mount(m, side, pcm, 0));
    }
    assert(dj_play(m, 0, 1));
    assert(dj_plan(m, 0, 4.215, .45, 120 / bpm, 8));
    std::vector<float> l(hz * 14), r(hz * 14);
    dj_render(m, l.data(), r.data(), int(l.size()));
    double worst = 0;
    for (int beat = 2; beat <= 14; ++beat) {
        int centre = int((4.215 + beat * .5) * hz);
        auto attack = [centre](const std::vector<float> &wave) {
            int i = centre - 3800;
            while (i < centre + 3800 && std::abs(wave[i]) < .09) ++i;
            assert(std::abs(i - centre) < 3800);
            return i;
        };
        double delta = std::abs(attack(l) - attack(r)) * 1000.0 / hz;
        worst = std::max(worst, delta);
    }
    std::printf("120 vs %.0f BPM: maximum attack difference %.3f ms (13 beats)\n", bpm, worst);
    assert(worst < 8);
    dj_destroy(m);
}

static void stress(int frames, bool handsOn) {
    using Clock = std::chrono::steady_clock;
    auto *m = dj_create();
    assert(m);
    int16_t data[2048];
    float l[512], r[512];
    for (int i = 0; i < 2048; ++i) data[i] = int16_t(30000 * std::sin(.25 * i));
    for (int side = 0; side < 2; ++side) {
        auto *x = dj_pcm();
        for (int i = 0; i < 100; ++i) assert(dj_append(x, data, 1024));
        assert(dj_mount(m, side, x, 0));
        assert(dj_play(m, side, 1));
        assert(dj_loop(m, side, 0, 1.8));
        assert(dj_speed(m, side, side ? 1.079 : .923));
    }
    assert(dj_cross(m, .5));
    const int initial = allocations;
    std::array<double, 2000> times{};
    const auto start = Clock::now();
    double worstCPU = 0;
    int late = 0;
    for (int i = 0; i < 2000; ++i) {
        if (i % 53 == 0) assert(dj_speed(m, i % 2, .925 + std::fmod(i * .037, .154)));
        if (i % 103 == 0) assert(dj_loop(m, i % 2, .05, .9));
        if (handsOn) {
            // Move both channel strips, filters, crossfader and one platter
            // concurrently. Ramp back into the time stretcher on every release.
            float v = float(.5 + .49 * std::sin(i * .031));
            assert(dj_cross(m, v));
            assert(dj_strip(m, 0, 8, 7, -12, -24, 2*v-1, v));
            assert(dj_strip(m, 1, 8, -24, 3, 6, 1-2*v, 1-v));
            if (i % 97 < 25) {
                int side = (i/97)%2;
                double cursor = .5 + .17 * std::sin((i%97)*.32);
                assert(dj_scratch(m, side, (i%97)!=24, cursor));
                if (i%97==24) assert(dj_loop(m, side, .05, 1.6));
            }
        }
        const auto cpu = std::clock();
        const auto t = Clock::now();
        dj_render(m, l, r, frames);
        double elapsed = std::chrono::duration<double>(Clock::now() - t).count();
        times[i] = elapsed;
        worstCPU = std::max(worstCPU, double(std::clock() - cpu) / CLOCKS_PER_SEC);
        if (elapsed > double(frames) / hz) ++late;
        for (int j = 0; j < frames; ++j)
            assert(std::abs(l[j]) <= .971 && std::abs(r[j]) <= .971);
        dj_read(m);
    }
#ifndef SAN
    assert(allocations == initial);
    std::printf("New calls observed in render loop: %d\n", allocations - initial);
#else
    (void)initial;
#endif
    std::sort(times.begin(), times.end());
    std::printf("2000 x %d frames, %s, budget %.3fms: %.4fs wall, p99 %.3fms, "
                "worst %.3fms, worst CPU %.3fms, %d late\n",
                frames, handsOn ? "scratch + both strips" : "two stretched decks",
                1000.0*frames/hz, std::chrono::duration<double>(Clock::now() - start).count(), times[1979] * 1000,
                times.back() * 1000, worstCPU * 1000, late);
    // Overflow the control queue and tear down with both pending and retired
    // references. In sanitizer mode, fail on leaks, invalid reuse or double free.
    auto *source = dj_pcm();
    assert(dj_append(source, data, 1024));
    int rejected = 0;
    for (int i = 0; i < 550; ++i) {
        auto *x = dj_share(source);
        if (!dj_mount(m, 0, x, .02)) {
            dj_dispose(x);
            ++rejected;
        }
        if (i % 300 == 0) dj_render(m, l, r, 23);
    }
    assert(rejected > 0);
    dj_dispose(source);
    dj_destroy(m);
}

int main() {
    for (double bpm : {112., 125., 129.}) checkAttacks(bpm);
    stress(512, false);
    stress(256, true);
    stress(128, true);
}
