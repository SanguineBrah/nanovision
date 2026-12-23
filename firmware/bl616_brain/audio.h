// Audio features from the FPGA's sample stream (src/audio_tap.v: mono, 24.2 kHz, 16 bit; the
// 'S' command).
// Single-precision floats: it agrees with the double-precision Python reference model to rounding,
// not bit for bit. See the wiki page Audio-Analysis.
#pragma once
#include <stdint.h>

typedef struct {
    float lpb, lph, elvl, ebass, emid, etreb, efast, eslow, peak;
    int   refr, hit, open, beat, sens;
    uint32_t n;                       // samples taken
} audio_t;

void audio_init(audio_t *a);
void audio_feed(audio_t *a, const int16_t *x, int n);
// once per frame: the features as three words (0x92 {bass, level}, 0x93 {treble, mid},
// 0x94 {present, beat}) from R_AUDIO ([0] auto gain, [7:4] fixed gain, [9:8] beat sensitivity,
// [15:10] noise gate)
void audio_frame(audio_t *a, uint16_t r_audio, uint16_t out[3]);
