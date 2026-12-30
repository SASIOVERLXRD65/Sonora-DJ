#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// Source and output positions are seconds on one 44100 Hz clock.
typedef struct DJAudio DJAudio;
typedef struct DJPCM DJPCM;
typedef struct {
    double time, rate, loopStart, loopEnd;
    float peakL, peakR;
    int32_t playing, ended, loaded, scratching;
    uint32_t retireRequests;
} DJChannel;
typedef struct {
    DJChannel a, b;
    float cross, peak;
    int32_t dominant, armed, blending, handoffs;
} DJReadout;

DJPCM *dj_pcm(void);
int dj_reserve(DJPCM *, int frames);
// Immutable references are created/released off the render thread. No copy of the samples.
DJPCM *dj_share(DJPCM *);
int dj_append(DJPCM *, const int16_t *stereo, int frames);
int dj_envelope(const DJPCM *, float *peaks, int bins);
// Off-render only. Centered FIR, 44.1 kHz stereo to 22.05 kHz mono.
int dj_beat_window(const DJPCM *, int firstFrame, float *mono, int count);
void dj_dispose(DJPCM *);
DJAudio *dj_create(void);
void dj_destroy(DJAudio *);
// Single control writer. dj_mount takes ownership on success only.
int dj_mount(DJAudio *, int side, DJPCM *, double position);
// Retire a standby only before a transition starts. DJChannel.retireRequests
// acknowledges both acceptance and rejection. The control side releases PCM.
int dj_retire_idle(DJAudio *, int side, int expectedHandoffs);
int dj_play(DJAudio *, int side, int playing);
int dj_seek(DJAudio *, int side, double time);
int dj_speed(DJAudio *, int side, double rate);
int dj_scratch(DJAudio *, int side, int touching, double target);
int dj_loop(DJAudio *, int side, double start, double end);
int dj_strip(DJAudio *, int side, float gainDB, float lowDB, float midDB, float highDB,
             float filter, float fader);
int dj_cross(DJAudio *, float position);
int dj_pause(DJAudio *, int paused);
// zero overlap = ordinary end-to-start playback, without tempo matching.
int dj_plan(DJAudio *, int out, double start, double cue, double rate, double overlap);
int dj_align(DJAudio *, int side, double refBeat, double refBar, double beat, double bar);
int dj_cancel(DJAudio *);
DJReadout dj_read(DJAudio *);
// Single render reader. No control-side file I/O, model or Swift collection operations.
void dj_render(DJAudio *, float *left, float *right, int frames);

#ifdef __cplusplus
}
#endif
