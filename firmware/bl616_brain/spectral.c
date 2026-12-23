// See spectral.h. The same steps as the Python reference model.
#include "spectral.h"
#include <math.h>
#include "mathf.h"                   // (compact logf / expf / atan2f ...: mathf.c)
#include "turn_sincos.h"
#include <string.h>

#define PI_F 3.14159265358979f
#define GATE 1e4f
#define NB   (SP_N / 2 + 1)

static float cw[SP_N / 2], sw[SP_N / 2];       // (the Hann window: from cw, spectral_frame)
static uint16_t rev[SP_N];
static int8_t pcls[NB];                   // pitch class of a chroma bin, -1 outside 80 Hz .. 2 kHz
static float cos5[12], sin5[12];
static int k_cent0, k_cent1, k_low0, k_low1, k_mid0, k_mid1, k_hi0, k_hi1;
static float fbin;                        // Hz per bin

// first bin with f >= lo, last bin with f <= hi (inclusive) / f < hi (exclusive), as numpy's masks
static int kfirst(float lo) { int k = 0; while (k < NB && k * fbin < lo) k++; return k; }
static int klast_le(float hi) { int k = NB - 1; while (k >= 0 && k * fbin > hi) k--; return k; }
static int klast_lt(float hi) { int k = NB - 1; while (k >= 0 && k * fbin >= hi) k--; return k; }

void spectral_init(spectral_t *s, float fs_in) {
    memset(s, 0, sizeof *s);
    s->dec = fs_in > 30000 ? 2 : 1;
    s->fs = fs_in / s->dec;
    fbin = s->fs / SP_N;
    for (int k = 0; k < SP_N / 2; k++) { cw[k] = turn_cos(k, SP_N); sw[k] = -turn_sin(k, SP_N); }
    int bits = 0; while ((1 << bits) < SP_N) bits++;
    for (int i = 0; i < SP_N; i++) { int r = 0; for (int b = 0; b < bits; b++) if (i & (1 << b)) r |= 1 << (bits - 1 - b); rev[i] = (uint16_t)r; }
    k_cent0 = kfirst(100); k_cent1 = klast_le(8000);
    k_low0 = kfirst(30); k_low1 = klast_lt(200);
    k_mid0 = kfirst(200); k_mid1 = klast_lt(2000);
    k_hi0 = kfirst(2000); k_hi1 = klast_lt(10000);
    for (int k = 0; k < NB; k++) {
        float f = k * fbin;
        if (f >= 80 && f <= 2000) {
            int p = (int)lroundf(12 * log2f(f / 440.0f) + 69);
            pcls[k] = (int8_t)(((p % 12) + 12) % 12);
        } else pcls[k] = -1;
    }
    for (int i = 0; i < 12; i++) { int f5 = (i * 7) % 12; cos5[i] = turn_cos(f5, 12); sin5[i] = turn_sin(f5, 12); }
    for (int i = 0; i < 3; i++) s->flux_avg[i] = 1.0f;
}

// buf is a ring (head: the oldest sample): no 16 KB shift each frame, no staging copy
void spectral_feed(spectral_t *s, const int16_t *x, int n) {
    int h = s->head;
    for (int i = 0; i < n; i++) {
        float y;
        if (s->dec == 2) {
            if (!s->has_pend) { s->pend = x[i]; s->has_pend = 1; continue; }
            y = (s->pend + x[i]) * 0.5f; s->has_pend = 0;
        } else y = x[i];
        s->buf[h] = y; h = (h + 1) & (SP_N - 1);
    }
    s->head = h;
}

static void fft(float *re, float *im) {
    for (int i = 0; i < SP_N; i++) {
        int j = rev[i];
        if (j > i) { float t = re[i]; re[i] = re[j]; re[j] = t; t = im[i]; im[i] = im[j]; im[j] = t; }
    }
    for (int len = 2; len <= SP_N; len <<= 1) {
        int half = len >> 1, step = SP_N / len;
        for (int i = 0; i < SP_N; i += len)
            for (int j = 0; j < half; j++) {
                float wr = cw[j * step], wi = sw[j * step];
                int a = i + j, b = a + half;
                float tr = re[b] * wr - im[b] * wi, ti = re[b] * wi + im[b] * wr;
                re[b] = re[a] - tr; im[b] = im[a] - ti;
                re[a] += tr; im[a] += ti;
            }
    }
}

static int clampi(int v, int lo, int hi) { return v < lo ? lo : v > hi ? hi : v; }
static float clampf(float v, float lo, float hi) { return v < lo ? lo : v > hi ? hi : v; }

const int *spectral_frame(spectral_t *s) {
    for (int n = 0; n < SP_N; n++) {                     // Hann: cos 2 pi n / N is cw[n], or -cw[n - N/2] (turn_cos: exact)
        float c = n < SP_N / 2 ? cw[n] : -cw[n - SP_N / 2];
        s->re[n] = s->buf[(s->head + n) & (SP_N - 1)] * (0.5f - 0.5f * c); s->im[n] = 0;
    }
    fft(s->re, s->im);
    float *p = s->re, *mag = s->im;                      // (reused: power, magnitude per bin)
    for (int k = 0; k < NB; k++) { float pk = s->re[k] * s->re[k] + s->im[k] * s->im[k]; p[k] = pk; mag[k] = sqrtf(pk); }
    int *out = s->out;
    float pm = 0;
    for (int k = k_cent0; k <= k_cent1; k++) pm += p[k];
    int ncent = k_cent1 - k_cent0 + 1;
    if (pm / ncent < GATE) {                             // silence: decay, hold the harmony
        for (int i = 0; i < 3; i++) s->onset[i] *= 0.8f;
        s->change *= 0.8f;
        out[0] = out[0] * 7 / 8; out[1] = out[1] * 7 / 8; out[3] = out[3] * 7 / 8;
        for (int i = 0; i < 3; i++) out[4 + i] = (int)s->onset[i];
        out[7] = (int)s->change;
        s->have_prev = 0;
        return out;
    }
    // timbre: centroid on a log scale
    float sm = 0, sfm = 0;                                   // (single precision: see beat.c's init)
    for (int k = k_cent0; k <= k_cent1; k++) { sm += mag[k]; sfm += k * fbin * mag[k]; }
    float cent = sfm / (sm > 1e-9f ? sm : 1e-9f);
    out[0] = (int)clampf(127 * log2f((cent > 100 ? cent : 100) / 100) / log2f(80), 0, 127);
    // noisiness: flatness in dB, 50 dB (tonal) .. 10 dB (noise)
    float sl = 0, sp = 0;
    for (int k = k_cent0; k <= k_cent1; k++) { float v = p[k] + 1e-3f; sl += logf(v); sp += v; }
    float fl_db = -4.34294482f * (sl / ncent - logf(sp / ncent));   // -10 log10(geometric / arithmetic mean)
    out[1] = (int)clampf(127 * (50 - fl_db) / 40, 0, 127);
    // chroma -> circle of fifths
    float ch[12] = {0}, cs = 0;
    for (int k = 0; k < NB; k++) if (pcls[k] >= 0) { ch[pcls[k]] += mag[k]; cs += mag[k]; }
    if (cs < 1e-9f) cs = 1e-9f;
    float vx = 0, vy = 0;
    for (int i = 0; i < 12; i++) {
        float c = ch[i] / cs;
        s->chroma[i] = 0.85f * s->chroma[i] + 0.15f * c;
        s->chroma_slow[i] = 0.98f * s->chroma_slow[i] + 0.02f * c;
        vx += s->chroma[i] * cos5[i]; vy += s->chroma[i] * sin5[i];
    }
    float strength = sqrtf(vx * vx + vy * vy);
    if (strength > 1e-6f) s->hue = clampi((int)lroundf(atan2f(vy, vx) * 128 / PI_F), -128, 127);
    out[2] = s->hue;
    out[3] = (int)clampf(strength * 254, 0, 127);
    // per-band onsets: positive log-magnitude flux against its own recent level
    float fl[3] = {0, 0, 0};
    const int b0[3] = {k_low0, k_mid0, k_hi0}, b1[3] = {k_low1, k_mid1, k_hi1};
    for (int k = 0; k < NB; k++) {
        float lm = logf(mag[k] + 1.0f);
        if (s->have_prev) {
            float d = lm - s->prev_lm[k];
            if (d > 0) for (int b = 0; b < 3; b++) if (k >= b0[b] && k <= b1[b]) fl[b] += d;
        }
        s->prev_lm[k] = lm;
    }
    if (s->have_prev)
        for (int b = 0; b < 3; b++) {
            float ratio = fl[b] / (s->flux_avg[b] > 1e-6f ? s->flux_avg[b] : 1e-6f);
            s->flux_avg[b] = 0.97f * s->flux_avg[b] + 0.03f * fl[b];
            float hit = clampf((ratio - 1.5f) * 64, 0, 127), dec = s->onset[b] * 0.8f;
            s->onset[b] = dec > hit ? dec : hit;
        }
    s->have_prev = 1;
    for (int i = 0; i < 3; i++) out[4 + i] = (int)s->onset[i];
    // harmonic change: chroma distance from its slow average
    float na = 0, nb = 0, dot = 0;
    for (int i = 0; i < 12; i++) { na += s->chroma[i] * s->chroma[i]; nb += s->chroma_slow[i] * s->chroma_slow[i]; dot += s->chroma[i] * s->chroma_slow[i]; }
    float cosd = (na > 0 && nb > 0) ? dot / (sqrtf(na) * sqrtf(nb)) : 1.0f;
    s->change = 0.7f * s->change + 0.3f * clampf((1 - cosd) * 127 * 8, 0, 127);
    out[7] = (int)s->change;
    return out;
}
