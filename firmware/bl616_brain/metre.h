// Bar model: metre (3 or 4), downbeat and phrase starts from the beat events. Integer only, equal frame by
// frame to the Python reference model. See the wiki page Audio-Analysis.
#pragma once
#include <stdint.h>

typedef struct {
    int32_t a3[3], a4[4];          // downbeat likeness per bar position, x 256
    int32_t mean[3];               // running means of kick, bass onset, harmonic change, x 256
    int32_t k;                     // index of the latest beat event
    int32_t win[3], wd, wn, wk;    // the open window (beat wk): maxima, delay left, frames in it
    int32_t metre, phi, conf, stable;
    int32_t bar, anchor;
} metre_t;

void metre_init(metre_t *m);
// one video frame: beat event, kick, bass onset, harmonic change, section change; *down / *phrase: this
// beat event is the bar's first beat / a phrase's first beat
void metre_frame(metre_t *m, int beat, int kick, int bass_on, int change, int section, int *down, int *phrase);
