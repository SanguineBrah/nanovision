// See audio.h. Line for line the same as the Python reference model.
#include "audio.h"
#include <string.h>

// a per-input-sample coefficient (at the I2S rate), compounded over the 2 inputs a stream sample stands for
#define C4(a) ((float)(1.0 - (1.0 - (a)) * (1.0 - (a))))
static const float A_BASS = C4(1.0 / 64), A_HIGH = C4(1.0 / 4), A_ATT = C4(1.0 / 16), A_REL = C4(1.0 / 8192);
static const float A_FATT = C4(1.0 / 8), A_FREL = C4(1.0 / 512), A_SLOW = C4(1.0 / 32768), A_PEAK = C4(1.0 / 131072);
#define BEAT_FLOOR (16639.0f / 256.0f)
#define REFRACTORY (7500 / 2)
#define FLOOR      400
#define MAX_GAIN   10

static float env(float e, float v, float att, float rel) { return v > e ? e + (v - e) * att : e - (e - v) * rel; }
static float fabs_(float v) { return v < 0 ? -v : v; }

void audio_init(audio_t *a) { memset(a, 0, sizeof *a); a->sens = 1; }

void audio_feed(audio_t *a, const int16_t *xs, int n) {
    float k = 1.5f + ((a->sens & 1) ? 0.25f : 0.0f) + ((a->sens & 2) ? 0.5f : 0.0f);
    for (int i = 0; i < n; i++) {
        float x = (float)xs[i];
        if (a->refr) a->refr--;
        a->lpb += (x - a->lpb) * A_BASS;
        a->lph += (x - a->lph) * A_HIGH;
        float bass = a->lpb, mid = a->lph - a->lpb, treb = x - a->lph;
        float ax = fabs_(x), ab = fabs_(bass), am = fabs_(mid), at = fabs_(treb);
        a->elvl = env(a->elvl, ax, A_ATT, A_REL);
        a->ebass = env(a->ebass, ab, A_ATT, A_REL);
        a->emid = env(a->emid, am, A_ATT, A_REL);
        a->etreb = env(a->etreb, at, A_ATT, A_REL);
        float thr = a->eslow * k;                              // (from the old slow average)
        a->eslow += (a->efast - a->eslow) * A_SLOW;            // (from the old fast envelope)
        a->efast = env(a->efast, ab, A_FATT, A_FREL);
        if (a->refr == 0 && a->efast > thr && a->efast > BEAT_FLOOR) { a->hit = 1; a->refr = REFRACTORY; }
        a->peak = a->elvl > a->peak ? a->elvl : a->peak - a->peak * A_PEAK;
    }
    a->n += (uint32_t)n;
}

static int norm(float e, int sh) {
    int v = (int)(e * (float)(1 << sh) / 128.0f);              // (Q16.8 << sh, bits 22:15)
    return v > 255 ? 255 : v;
}

void audio_frame(audio_t *a, uint16_t r, uint16_t out[3]) {
    int agc = r & 1, gain = (r >> 4) & 0xF, gate = (r >> 10) & 0x3F;
    a->sens = (r >> 8) & 3;
    // (the gate's state before this frame's update)
    if (a->hit && a->open) a->beat = 255;
    else { a->beat = a->beat - (a->beat >> 3) - (a->beat != 0); if (a->beat < 0) a->beat = 0; }
    int present = a->open;
    a->hit = 0;
    int g_lvl = gate * 64 > FLOOR ? gate * 64 : FLOOR;
    if (a->elvl > (float)g_lvl) a->open = 1;
    else if (a->elvl < (float)(g_lvl - (g_lvl >> 2))) a->open = 0;
    int pk = (int)a->peak, msb = 0;
    for (int i = 0; i < 31; i++) if (pk >> i) msb = i;
    int want = 14 - (msb < 14 ? msb : 14);
    int sh = agc ? (pk < g_lvl ? 0 : (want < MAX_GAIN ? want : MAX_GAIN)) : gain;
    int lvl = 0, bs = 0, md = 0, tr = 0;
    if (a->open) { lvl = norm(a->elvl, sh); bs = norm(a->ebass, sh); md = norm(a->emid, sh); tr = norm(a->etreb, sh); }
    out[0] = (uint16_t)(bs << 8 | lvl);
    out[1] = (uint16_t)(tr << 8 | md);
    out[2] = (uint16_t)(present << 8 | a->beat);
}
