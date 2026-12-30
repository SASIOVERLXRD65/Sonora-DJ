// Stress the single producer / single render consumer, including PCM ownership
// when a mount or retirement is sent faster than the callback can consume it.
#include "MeloDJ.h"
#include <atomic>
#include <cassert>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <thread>

namespace {
constexpr int frames = 127; // deliberately not aligned to the internal quantum
constexpr int sourceFrames = 4096;
constexpr int rounds = 4096;

void check(DJChannel d) {
    assert(d.time >= 0 && d.time <= double(sourceFrames) / 44100);
    assert(d.rate >= .92 && d.rate <= 1.08);
    assert(std::isfinite(d.peakL) && std::isfinite(d.peakR));
    if (!d.loaded) assert(!d.playing && !d.scratching);
}
}

int main() {
    auto *audio = dj_create();
    auto *source = dj_pcm();
    int16_t signal[sourceFrames * 2]{};
    for (int i=0; i<sourceFrames; ++i) {
        signal[2*i] = int16_t(21000*std::sin(i*.1));
        signal[2*i+1] = -signal[2*i];
    }
    assert(audio && source && dj_append(source, signal, sourceFrames));
    std::atomic<bool> done{false};
    std::atomic<unsigned> blocks{0};
    std::thread consumer([&] {
        float left[frames], right[frames];
        while (!done.load(std::memory_order_acquire)) {
            dj_render(audio, left, right, frames);
            for (int i=0; i<frames; ++i) {
                assert(std::abs(left[i]) <= .971 && std::abs(right[i]) <= .971);
            }
            blocks.fetch_add(1, std::memory_order_release);
        }
    });

    const auto deadline = std::chrono::steady_clock::now()+std::chrono::seconds(60);
    unsigned backpressure = 0;
    auto submit = [&](auto command) {
        while (!command()) {
            ++backpressure;
            assert(std::chrono::steady_clock::now() < deadline);
            std::this_thread::yield();
        }
    };
    while (!blocks.load(std::memory_order_acquire)) {
        assert(std::chrono::steady_clock::now() < deadline);
        std::this_thread::yield();
    }
    unsigned retired[2]{};
    for (int i=0; i<rounds; ++i) {
        const int side = i%2;
        auto *pcm = dj_share(source);
        assert(pcm);
        submit([&] { return dj_mount(audio, side, pcm, .02); });
        submit([&] { return dj_play(audio, side, 1); });
        submit([&] { return dj_cross(audio, float(i%31)/30); });
        submit([&] { return dj_strip(audio, side, 9, 6, -12, 2, .7, .9); });
        submit([&] { return dj_scratch(audio, side, 1, .01); });
        submit([&] { return dj_scratch(audio, side, 0, .015); });
        submit([&] { return dj_play(audio, side, 0); });
        submit([&] { return dj_retire_idle(audio, side, 0); });
        ++retired[side];
        auto s = dj_read(audio);
        check(s.a); check(s.b);
        assert(s.a.retireRequests <= retired[0] && s.b.retireRequests <= retired[1]);
        assert(s.handoffs == 0 && s.cross >= 0 && s.cross <= 1 && s.peak <= .971);
    }
    for (;;) {
        auto state = dj_read(audio);
        if (state.a.retireRequests == retired[0] && state.b.retireRequests == retired[1]) {
            assert(!state.a.loaded && !state.b.loaded);
            break;
        }
        assert(std::chrono::steady_clock::now() < deadline);
        std::this_thread::yield();
    }
    done.store(true, std::memory_order_release);
    consumer.join();
    assert(blocks.load() > 2);
    dj_destroy(audio);
    dj_dispose(source);
    std::printf("PASS: %d concurrent control commands, %u blocks, %u producer retries, "
                "all %d PCM retirements acknowledged\n", rounds*8, blocks.load(), backpressure, rounds);
}
