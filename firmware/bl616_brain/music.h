// Musical structure from the audio features, once per frame.
#pragma once
#include <stdint.h>

typedef struct {
    uint8_t  pb, pm, pt;
    uint8_t  hb[128];
    uint32_t S[128];
    int      wp, cur;
    uint16_t period, inc, fb, fm, ft, sb, sm, st, en, nv_avg;
    uint32_t ph;
    uint8_t  bprev, novelty, energy, ramp, lock, refr;
    int8_t   wave;
    int      warm;
    uint8_t  section, sections;   // section: this frame; sections: count mod 16
    int      no_tempo;            // 1: skip the beat phase and tempo search (the brain has beat.c)
} music_t;

void music_init(music_t *m);
void music_tick(music_t *m, int level, int bass, int mid, int treble, int beat, int present);
