// Beat tracker from the raw audio (the method: the wiki page Audio-Analysis).
// The onset envelope is single-precision floating point with its own FFT (close to the Python reference
// model, not bit-equal); the tracker is integer only and equal to it.
#pragma once
#include <stdint.h>

#define BT_NFFT 512
#define BT_NB   24
// placement of the large buffers: the BL616's Wi-Fi RAM (unused here; see brain.c), elsewhere normal
#ifdef __riscv
#define BT_RAM __attribute__((section(".wifi_ram.beat")))
#else
#define BT_RAM
#endif

typedef struct {
    // onset
    int   dec, has_pend, hop, nq;
    float pend;
    float buf[BT_NFFT];
    float q[1024];                         // samples waiting for a hop
    float prev[BT_NB];
    int   have_prev;
    // tracker
    int32_t t, oring[100];
    int64_t osum;
    int64_t dring[1024];
    int64_t C[256];
    int32_t P;                              // period, hops x 256
    int32_t pen_for, pen_lo, pen_hi;
    int32_t penT[256];
    int64_t nxt, last_beat;
    int     have_nxt, have_last;
    int32_t beats, lock;
    int32_t oct_n, oct_P;                   // octave-jump votes (OCT_VOTES, beat.c)
    int32_t lead;                           // hops the beat event / phase come early
    int64_t lead_last;
    // per frame
    int beat, ramp, wave, period;
} beat_t;

void beat_init(beat_t *b, float fs_in, int lead);
void beat_feed(beat_t *b, const int16_t *x, int n);           // samples -> onset values -> tracker steps
int  beat_step(beat_t *b, int32_t o);                         // one onset value (tests feed these directly)
void beat_frame_end(beat_t *b);                               // per video frame: ramp / wave / period
