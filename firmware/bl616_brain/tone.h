// Music tone: calm .. intense, as an energy offset (integer; equal to the Python reference model).
#pragma once
#include <stdint.h>

typedef struct {
    int32_t sb, sm, st, sl, sn, np, n;
    int32_t fa, sa, fast, slow;        // fast = fa >> 5, slow = sa >> 10 (score x 16)
    int     warm, score, off, tgt;
    int32_t quiet;                     // seconds in a row without music (capped)
} tone_t;

void tone_init(tone_t *t);
void tone_frame(tone_t *t, int lvl, int bass, int mid, int treble, int noisy, int present);
