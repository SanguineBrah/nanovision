// Spectral music features (timbre, noisiness, harmony, tonality, kick / snare / hats onsets, harmonic
// change) from the raw audio (single precision, own FFT; agrees with the Python reference model within a few
// steps). Brain-side modulation sources 21..28. See the wiki page Audio-Analysis.
#pragma once
#include <stdint.h>

#define SP_N    4096
#define SP_NSRC 8

typedef struct {
    float fs;
    int   dec, has_pend, head;
    float pend;
    float buf[SP_N];
    float re[SP_N], im[SP_N];
    float prev_lm[SP_N / 2 + 1];
    int   have_prev;
    float flux_avg[3], onset[3];
    float chroma[12], chroma_slow[12];
    int   hue;
    float change;
    int   out[SP_NSRC];
} spectral_t;

void spectral_init(spectral_t *s, float fs_in);
void spectral_feed(spectral_t *s, const int16_t *x, int n);
const int *spectral_frame(spectral_t *s);     // once per frame: the 8 sources
