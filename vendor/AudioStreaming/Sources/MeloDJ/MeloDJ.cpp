// Sonora DJ. Control thread owns storage; only the render thread changes transport.
#include "MeloDJ.h"
#include <atomic>
#include <algorithm>
#include <cmath>
#include <new>
#include "Signalsmith/signalsmith-stretch.h"

namespace {
constexpr int hz = 44100, quantum = 128, capacity = 256;
constexpr double pi = 3.141592653589793;
double limit(double v, double a, double b) { return std::isfinite(v) ? std::clamp(v, a, b) : a; }
float amplitude(double dB) { return std::pow(10., limit(dB, -36, 9) * .05); }
float pole(double frequency) { return 1 - std::exp(-2*pi*frequency/hz); }
}

struct DJPCM {
    std::vector<int16_t> data;
    std::atomic_uint owners{1};
    std::atomic_bool sealed{false};
    int count() const { return int(data.size()/2); }
    float get(int channel, int i) const {
        return i >= 0 && i < count() ? data[2*i+channel] * (1.f/32768) : 0;
    }
};

DJPCM *dj_pcm() { return new(std::nothrow) DJPCM; }
int dj_reserve(DJPCM *pcm, int frames) {
    if (!pcm || pcm->sealed || frames<=0 || frames>hz*600) return 0;
    try { pcm->data.reserve(2*frames); return 1; } catch (...) { return 0; }
}
DJPCM *dj_share(DJPCM *pcm) {
    if (!pcm || !pcm->count()) return nullptr;
    pcm->sealed=true;
    pcm->owners.fetch_add(1, std::memory_order_relaxed);
    return pcm;
}
int dj_append(DJPCM *pcm, const int16_t *samples, int frames) {
    if (!pcm || pcm->sealed || !samples || frames <= 0 || frames > hz*600 - pcm->count()) return 0;
    try {
        pcm->data.insert(pcm->data.end(), samples, samples + frames*2);
        return 1;
    } catch (...) { return 0; }
}
int dj_envelope(const DJPCM *p, float *peaks, int bins) {
    if (!p || !peaks || bins<=0 || bins>120000) return 0;
    for (int i=0;i<bins;++i) {
        int a=i*441/2, b=std::min(p->count(),(i+1)*441/2);
        int highest=0;
        for (int k=2*a;k<2*b;++k) highest=std::max(highest,std::abs(int(p->data[k])));
        peaks[i]=highest/32768.f;
    }
    return 1;
}
int dj_beat_window(const DJPCM *pcm, int firstFrame, float *mono, int count) {
    if (!pcm || !mono || firstFrame < 0 || firstFrame >= pcm->count() || count <= 0 ||
        count > 32*22050 || count > (pcm->count()-firstFrame+1)/2) return 0;
    // 31-tap Hamming windowed half-band sinc, normalized to unity at DC.
    // Even taps except the centre are zero. Read both sides of the centre
    // frame so head and tail downbeats have no extra filter delay.
    constexpr float weights[] = {0.5008082269f, 0.3156195633f, -0.0969383328f, 0.0490989606f, -0.0267850358f, 0.0140938879f, -0.0067300914f, 0.0029373316f, -0.0017003969f};
    for (int i=0; i<count; ++i) {
        const int n=firstFrame + 2*i;
        auto mix = [&](int j) { return (pcm->get(0,j)+pcm->get(1,j))*.5f; };
        float sample = mix(n)*weights[0];
        for (int j=1; j<=8; ++j) {
            const int d = 2*j-1;
            sample += (mix(n-d)+mix(n+d))*weights[j];
        }
        mono[i]=sample;
    }
    return 1;
}

void dj_dispose(DJPCM *p) {
    if (p && p->owners.fetch_sub(1,std::memory_order_acq_rel)==1) delete p;
}

namespace {
struct Strip {
    float gain = 1, low = 1, mid = 1, high = 1, wet = 0, filter = 1;
    void smooth(const Strip &to) {
        auto move = [](float &x, float y){ x += (y-x)*.006f; };
        move(gain,to.gain); move(low,to.low); move(mid,to.mid); move(high,to.high);
        move(wet,to.wet); move(filter,to.filter);
    }
};
struct EQ {
    float lo = 0, hi = 0, filtered = 0;
    float tick(float x, const Strip &s) {
        lo += .03086f*(x-lo);
        hi += .39265f*(x-hi);
        x = (lo*s.low + (hi-lo)*s.mid + (x-hi)*s.high)*s.gain;
        filtered += s.filter*(x-filtered);
        return s.wet > 0 ? x - s.wet*filtered : x + s.wet*(x-filtered);
    }
};
struct Deck {
    DJPCM *pcm = nullptr;
    double pos = 0, rate = 1, loopA = 0, loopB = 0, target = 0;
    bool playing = false, scratching = false, primed = false;
    uint32_t retireRequests = 0;
    Strip strip, goal;
    EQ eq[2];
    float peak[2]{}, last[2]{}, from[2]{}, output[2][quantum]{};
    int ramp = 0, feed = 0;
    double remainder = 0;
    signalsmith::stretch::SignalsmithStretch<float> stretch{73};
    float scratch[2][4096]{}, stretched[2][quantum]{};

    Deck() { stretch.configure(2, 2048, 512); }
    int length() const { return pcm ? pcm->count() : 0; }
    void resetPosition(double frame) {
        pos = limit(frame, 0, length());
        primed = false;
        ramp = quantum;
        for (int c=0; c<2; ++c) { from[c] = last[c]; eq[c] = {}; }
    }
    void speed(double value) {
        double next = limit(value,.92,1.08);
        if (std::abs(next-rate) <= .000001) return;
        // Keep phase history during a fader drag. Only crossing the native PCM
        // bypass requires a fresh STFT seek and a short anti-click ramp.
        if (rate == 1 || next == 1) resetPosition(pos);
        rate = next;
    }
    // Ghost samples outside an active loop wrap back into it. At EOF use silence.
    float sample(int c, int i) const {
        if (loopB > loopA && i >= loopB)
            i = int(loopA + std::fmod(i-loopA,loopB-loopA));
        return pcm->get(c,i);
    }
    void stretchBlock(int n) {
        float *in[2] = {scratch[0],scratch[1]}, *out[2] = {stretched[0],stretched[1]};
        auto fill = [&](int size) {
            for (int c=0; c<2; ++c)
                for (int i=0;i<size;++i) in[c][i] = sample(c,feed+i);
            feed += size;
        };
        if (!primed) {
            feed = int(pos);
            remainder = pos - feed;
            // Pre-roll both halves of the STFT latency at the actual source position.
            int ahead = stretch.outputSeekLength(float(rate));
            fill(ahead);
            stretch.outputSeek(in,ahead);
            primed = true;
        }
        // Follow the rate-dependent lookahead gradually after a live tempo
        // change. At constant rate this correction is exactly zero.
        double desired = pos + stretch.outputSeekLength(float(rate));
        double error = desired - (feed+remainder);
        remainder += n*rate + limit(error,-n*.015,n*.015);
        int consume = int(remainder);
        remainder -= consume;
        fill(consume);
        stretch.process(in,consume,out,n);
    }
    void render(int count) {
        if (!playing && !scratching && !ramp) {
            // No recursive filter state is needed on an idle deck. All
            // transport starts reset the filters and ramp from the last frame.
            const float decay = std::pow(.99985f, float(count));
            strip = goal;
            for (int c=0;c<2;++c) {
                std::fill_n(output[c],count,0.f);
                last[c]=0;
                peak[c] = peak[c] > 1e-8f ? peak[c]*decay : 0;
            }
            return;
        }
        int base = 0;
        while (base < count) {
            if (playing && !scratching && loopB > loopA && pos >= loopB) {
                const double next = loopA + std::fmod(pos-loopA,loopB-loopA);
                if (rate!=1 && primed) {
                    // sample() already wrapped the STFT lookahead through the
                    // loop. Rebase the fractional input cursor, keeping phase
                    // history and avoiding a fresh FFT pre-roll on every lap.
                    const double rebased = feed+remainder-(pos-next);
                    feed = int(rebased);
                    remainder = rebased-feed;
                    pos = next;
                } else resetPosition(next);
            }
            if (pos >= length() && !scratching) playing = false;
            int n = count-base;
            if (playing && !scratching) {
                double remaining = (loopB > loopA ? loopB : length())-pos;
                n = std::min(n, std::max(1,int(std::ceil(remaining/rate))));
                if (rate != 1) stretchBlock(n);
            }
            for (int j=0;j<n;++j) {
                strip.smooth(goal);
                double step = scratching ? limit((target-pos)/96.,-6,6) : playing ? rate : 0;
                for (int c=0;c<2;++c) {
                    float x = 0;
                    if (pcm && scratching) {
                        int k = int(pos);
                        const float a = pcm->get(c,k), b = pcm->get(c,k+1);
                        x = (a + (b-a)*(pos-k))*std::min(1.,std::abs(step)*12);
                    } else if (playing) {
                        x = rate == 1 ? sample(c,int(pos)) : stretched[c][j];
                        if (loopB <= loopA) x *= std::min(1.,(length()-pos)/quantum);
                    }
                    if (!std::isfinite(x)) x = 0;
                    x = eq[c].tick(x,strip);
                    if (ramp) x += (from[c]-x)*(float(ramp)/quantum);
                    if (!playing && !scratching && !ramp) x = 0;
                    last[c] = output[c][base+j] = x;
                    peak[c] = std::max(peak[c]*.99985f,std::abs(x));
                }
                if (ramp) --ramp;
                pos = limit(pos+step,0,length());
            }
            base += n;
        }
        if (!scratching && pos >= length() && loopB <= loopA) playing = false;
    }
    DJChannel read() const {
        return {pos/hz,rate,loopA/hz,loopB/hz,peak[0],peak[1],playing,pcm && pos>=length(),
                pcm!=nullptr,scratching,retireRequests};
    }
};

enum Op { Mount, RetireIdle, Play, Seek, Speed, Scratch, Loop, Mix, Cross, Pause, Plan, Cancel, Align };
struct Command {
    Op op;
    int side;
    double x=0,y=0,z=0,w=0;
    DJPCM *pcm=nullptr;
    Strip strip{};
};
struct PlanState {
    bool armed=false, blending=false;
    int out=0;
    double start=0, cue=0, speed=1;
    int ticks=0, duration=0;
};
}

struct DJAudio {
    Deck decks[2];
    PlanState plan;
    bool paused = false;
    int handoffs = 0, leader = 0;
    float cross=0, goal=0, protection=1, peak=0;
    // SPSC. Consumed slots hand retired PCM back to the control thread.
    Command queue[capacity]{};
    std::atomic<unsigned> writer{0}, reader{0};
    unsigned collected=0;
    DJReadout states[3]{};
    int front=0, back=2;
    std::atomic<int> middle{1};
    void collect() {
        unsigned end=reader.load(std::memory_order_acquire);
        while (collected != end) {
            auto &slot=queue[collected++ % capacity];
            dj_dispose(slot.pcm);
            slot.pcm=nullptr;
        }
    }
    bool send(Command c) {
        if (c.side<0 || c.side>1) return false;
        collect();
        unsigned index=writer.load(std::memory_order_relaxed);
        // Leave room for both touch-up events, transport and interruption
        // commands even when continuous controls outrun one audio callback.
        const bool continuous=c.op==Mix || c.op==Cross || c.op==Speed ||
                              c.op==Seek || (c.op==Scratch && c.x);
        const unsigned ceiling=capacity-(continuous ? 16 : 0);
        if (index-collected >= ceiling) return false;
        queue[index%capacity]=c;
        writer.store(index+1,std::memory_order_release);
        return true;
    }
    void receive() {
        unsigned i=reader.load(std::memory_order_relaxed), end=writer.load(std::memory_order_acquire);
        for (;i!=end;i++) {
            auto &c=queue[i%capacity];
            auto &d=decks[c.side];
            switch(c.op) {
            case RetireIdle:
                // The UI may have sampled the last frame before a handoff.
                // Recheck here, including when transport is globally paused.
                ++d.retireRequests;
                if (handoffs!=c.y || d.playing || d.scratching || plan.blending ||
                    (plan.armed && plan.out==c.side)) break;
                [[fallthrough]];
            case Mount:
                plan={}; std::swap(d.pcm,c.pcm);
                d.playing=d.scratching=false; d.loopA=d.loopB=0;
                d.rate=1; d.resetPosition(c.x*hz); d.peak[0]=d.peak[1]=0;
                break;
            case Play:
                d.playing=c.x && d.pcm;
                d.resetPosition(d.playing && d.pos>=d.length()?0:d.pos); break;
            case Seek:
                plan={}; d.loopA=d.loopB=0; d.resetPosition(c.x*hz); break;
            case Speed: plan={}; d.speed(c.x); break;
            case Scratch:
                plan={}; d.loopA=d.loopB=0;
                d.target=limit(c.y*hz,0,std::max(0,d.length()-1));
                if (d.scratching!=bool(c.x)) {
                    d.scratching=c.x;
                    d.resetPosition(d.scratching ? d.pos : d.target);
                }
                break;
            case Loop: {
                plan={};
                double start=limit(c.x*hz,0,d.length()), end=limit(c.y*hz,0,d.length());
                if (end-start < quantum*2) start=end=0;
                if (start==d.loopA && end==d.loopB) break;
                // Editing a future boundary does not change any samples already
                // fed to the stretcher. Preserve phase, filters and gain ramps.
                bool wrapped = d.primed && ((d.loopB>0 && d.feed>d.loopB) ||
                                          (end>0 && d.feed>end));
                d.loopA=start;
                d.loopB=end;
                if (wrapped) d.resetPosition(d.pos);
                break;
            }
            case Mix: d.goal=c.strip; break;
            case Cross: plan={}; goal=limit(c.x,0,1); break;
            case Pause: paused=c.x; break;
            case Cancel: plan={}; goal=cross; break;
            case Align: {
                // Match the nearest downbeat phase against the other deck at this block.
                auto &ref=decks[1-c.side];
                if (!ref.pcm || !d.pcm || c.y<.5 || c.w<.5) break;
                double ratio=ref.rate*c.w/c.y;
                if (!(ratio>=.92 && ratio<=1.08)) break;
                plan={}; d.loopA=d.loopB=0;
                double phase=std::fmod((ref.pos/hz-c.x)/c.y,1.);
                double rel=(d.pos/hz-c.z)/c.w;
                double dest=c.z+(std::round(rel-phase)+phase)*c.w;
                if (dest<0) dest+=c.w;
                if (dest*hz>=d.length()) dest-=c.w;
                if (dest<0 || dest*hz>=d.length()) break;
                d.speed(ratio); d.resetPosition(dest*hz); d.playing=ref.playing;
                break;
            }
            case Plan:
                if (!d.pcm || !decks[1-c.side].pcm) break;
                plan={true,false,c.side,limit(c.x*hz,0,d.length()),c.y*hz,c.z,0,
                      int(limit(c.w*hz,0,60*hz))};
                break;
            }
        }
        reader.store(i,std::memory_order_release);
    }
    void finish() {
        auto &old=decks[plan.out];
        old.playing=false; old.resetPosition(old.pos);
        cross=goal=float(1-plan.out); leader=1-plan.out;
        ++handoffs; plan={};
    }
    int boundary(int size) {
        auto &d=decks[plan.out];
        if (!plan.armed) return size;
        if (!plan.blending && d.pos+1e-6<plan.start && d.playing)
            return std::min(size,int(std::ceil((plan.start-d.pos)/d.rate)));
        if (!plan.blending) {
            if (!d.playing && d.pos<d.length()) return size;
            auto &next=decks[1-plan.out];
            next.speed(plan.speed); next.resetPosition(plan.cue); next.playing=true;
            plan.blending=true;
            if (!plan.duration || d.pos>=d.length()) { finish(); return size; }
        }
        return std::min(size,plan.duration-plan.ticks);
    }
    void publish() {
        states[back]={decks[0].read(),decks[1].read(),cross,peak,leader,plan.armed,plan.blending,handoffs};
        back=middle.exchange(back|4,std::memory_order_acq_rel)&3;
    }
};

DJAudio *dj_create() { try { return new DJAudio; } catch (...) { return nullptr; } }
void dj_destroy(DJAudio *p) {
    if (!p) return;
    for (auto &d:p->decks) dj_dispose(d.pcm);
    for (auto &c:p->queue) dj_dispose(c.pcm);
    delete p;
}
int dj_mount(DJAudio *p,int s,DJPCM *pcm,double t) {
    return pcm && pcm->count() && p->send({Mount,s,t,0,0,0,pcm});
}
int dj_retire_idle(DJAudio *p,int s,int handoffs) {
    return p->send({RetireIdle,s,0,double(handoffs)});
}
int dj_play(DJAudio *p,int s,int playing) { return p->send({Play,s,double(playing)}); }
int dj_seek(DJAudio *p,int s,double t) { return p->send({Seek,s,t}); }
int dj_speed(DJAudio *p,int s,double rate) { return p->send({Speed,s,rate}); }
int dj_scratch(DJAudio *p,int s,int touch,double t) { return p->send({Scratch,s,double(touch),t}); }
int dj_loop(DJAudio *p,int s,double a,double b) { return p->send({Loop,s,a,b}); }
int dj_strip(DJAudio *p,int s,float gain,float low,float mid,float high,float filter,float fader) {
    Command c{Mix,s};
    double f=limit(filter,-1,1);
    c.strip={amplitude(gain)*float(limit(fader,0,1)),amplitude(low),amplitude(mid),amplitude(high),
             float(limit(f*4,-1,1)),pole(f<0?18000*std::pow(.006,-f):40*std::pow(160.,f))};
    return p->send(c);
}
int dj_cross(DJAudio *p,float x) { return p->send({Cross,0,x}); }
int dj_pause(DJAudio *p,int pause) { return p->send({Pause,0,double(pause)}); }
int dj_plan(DJAudio *p,int out,double a,double b,double rate,double duration) {
    return p->send({Plan,out,a,b,rate,duration});
}
int dj_align(DJAudio *p,int s,double a,double periodA,double b,double periodB) {
    return p->send({Align,s,a,periodA,b,periodB});
}
int dj_cancel(DJAudio *p) { return p->send({Cancel,0}); }
DJReadout dj_read(DJAudio *p) {
    p->collect();
    if (p->middle.load(std::memory_order_acquire)&4)
        p->front=p->middle.exchange(p->front,std::memory_order_acq_rel)&3;
    return p->states[p->front];
}
void dj_render(DJAudio *p,float *l,float *r,int size) {
    p->receive();
    if (p->paused) {
        std::fill_n(l,size,0); std::fill_n(r,size,0);
        p->peak=0;
        for (auto &d:p->decks) d.peak[0]=d.peak[1]=0;
        p->publish(); return;
    }
    while (size>0) {
        int n=p->boundary(std::min(size,quantum));
        Deck &a=p->decks[0], &b=p->decks[1];
        a.render(n); b.render(n);
        float u=0, v=0, lastCross=-1;
        for (int i=0;i<n;++i) {
            if (p->plan.blending) {
                float x=float(++p->plan.ticks)/p->plan.duration;
                p->cross=p->plan.out ? 1-x : x;
            } else if (p->goal != p->cross) {
                float diff = p->goal-p->cross;
                p->cross = std::abs(diff)<.00001f ? p->goal : p->cross+diff*.01f;
            }
            if (p->cross!=lastCross) {
                lastCross = p->cross;
                double angle=p->cross*pi*.5;
                u=p->cross==1 ? 0 : std::cos(angle);
                v=p->cross==0 ? 0 : std::sin(angle);
            }
            auto mix=[&](int c){ return .82f*(u*a.output[c][i]+v*b.output[c][i]); };
            float x=mix(0),y=mix(1);
            float level=std::max(std::abs(x),std::abs(y));
            p->protection=std::min(p->protection+(1-p->protection)*.00028f,.97f/std::max(level,.97f));
            *l++=x*p->protection; *r++=y*p->protection;
            p->peak=std::max(p->peak*.99985f,level*p->protection);
            float wa=(a.playing || a.scratching) ? u*a.strip.gain : 0;
            float wb=(b.playing || b.scratching) ? v*b.strip.gain : 0;
            if (std::abs(wa-wb)>.005f) p->leader=wb>wa;
        }
        if (p->plan.blending && p->plan.ticks>=p->plan.duration) p->finish();
        size-=n;
    }
    p->publish();
}
