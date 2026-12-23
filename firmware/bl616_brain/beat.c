// See beat.h. The same steps as the Python reference model.
#include "beat.h"
#include "beat_tables.h"
#include <math.h>
#include "mathf.h"                   // (compact logf / expf / atan2f ...: mathf.c)
#include "turn_sincos.h"
#include <string.h>

#define TMIN 24
#define TMAX 100
#define ACMAX (2 * TMAX)
#define WIN 1000
#define START 300
#define TEMPO_EVERY 50
#define BT_REBASE 512000000          // 20000 x 25600 (25600: the least common multiple of 1024, 256, 100 and 50)
#define OSCALE 256
#define OCT_VOTES 6
#define NBIN (BT_NFFT / 2 + 1)

static float win[BT_NFFT] BT_RAM, cw[BT_NFFT / 2] BT_RAM, sw[BT_NFFT / 2] BT_RAM;
static uint16_t rev[BT_NFFT] BT_RAM;
static int8_t band[NBIN];                  // -1: outside 60 Hz .. 10 kHz
static int16_t BT_PRIOR[BT_NPRIOR];        // (beat_tables.h's, unpacked)
static uint16_t BT_PEN[BT_NPEN];

void beat_init(beat_t *b, float fs_in, int lead) {
    nv_undelta2(BT_PRIOR_Z, (uint16_t *)BT_PRIOR, BT_NPRIOR);
    nv_undelta2(BT_PEN_Z, BT_PEN, BT_NPEN);
    memset(b, 0, sizeof *b);
    b->lead = lead;
    b->lead_last = -((int64_t)1 << 40);
    b->dec = fs_in > 30000 ? 2 : 1;
    // (single precision throughout: the BL616's FPU has no doubles, and double pow / cos / sin would pull
    // ~11 KB of software maths into the image)
    float fs2 = fs_in / b->dec;
    b->hop = ((int)fs2 + 50) / 100;                     // 10 ms
    for (int n = 0; n < BT_NFFT; n++) win[n] = 0.5f - 0.5f * turn_cos(n, BT_NFFT - 1);
    for (int k = 0; k < BT_NFFT / 2; k++) { cw[k] = turn_cos(k, BT_NFFT); sw[k] = -turn_sin(k, BT_NFFT); }
    for (int i = 0; i < BT_NFFT; i++) { int r = 0; for (int k = 0; k < 9; k++) if (i & (1 << k)) r |= 1 << (8 - k); rev[i] = (uint16_t)r; }
    float top = fs2 / 2 - 1 < 10000.0f ? fs2 / 2 - 1 : 10000.0f, edges[BT_NB + 1], lt = logf(top / 60.0f);
    for (int e = 0; e <= BT_NB; e++) edges[e] = 60.0f * expf(lt * e / BT_NB);
    for (int k = 0; k < NBIN; k++) {
        float f = k * fs2 / BT_NFFT;
        int e = 0;
        while (e <= BT_NB && edges[e] <= f) e++;          // searchsorted(side="right")
        e -= 1;
        band[k] = (int8_t)((e >= 0 && e < BT_NB) ? e : -1);
    }
    b->P = 45 << 8;   // (the tempo prior's peak lag)
    b->pen_for = -1;
}

static void fft(float *re, float *im) {
    for (int i = 0; i < BT_NFFT; i++) {
        int j = rev[i];
        if (j > i) { float t = re[i]; re[i] = re[j]; re[j] = t; t = im[i]; im[i] = im[j]; im[j] = t; }
    }
    for (int len = 2; len <= BT_NFFT; len <<= 1) {
        int half = len >> 1, step = BT_NFFT / len;
        for (int i = 0; i < BT_NFFT; i += len)
            for (int j = 0; j < half; j++) {
                float wr = cw[j * step], wi = sw[j * step];
                int a = i + j, c = a + half;
                float tr = re[c] * wr - im[c] * wi, ti = re[c] * wi + im[c] * wr;
                re[c] = re[a] - tr; im[c] = im[a] - ti;
                re[a] += tr; im[a] += ti;
            }
    }
}

static int32_t onset_hop(beat_t *b) {
    static float re[BT_NFFT] BT_RAM, im[BT_NFFT] BT_RAM;
    for (int n = 0; n < BT_NFFT; n++) { re[n] = b->buf[n] * win[n]; im[n] = 0; }
    fft(re, im);
    float e[BT_NB] = {0};
    for (int k = 0; k < NBIN; k++) if (band[k] >= 0) e[band[k]] += sqrtf(re[k] * re[k] + im[k] * im[k]);
    float fl = 0;
    for (int i = 0; i < BT_NB; i++) {
        float le = log1pf(e[i] / 100.0f);
        if (b->have_prev && le > b->prev[i]) fl += le - b->prev[i];
        b->prev[i] = le;
    }
    b->have_prev = 1;
    float v = fl * OSCALE;
    return v >= 65535.0f ? 65535 : (int32_t)v;
}

void beat_feed(beat_t *b, const int16_t *x, int n) {
    for (int i = 0; i < n; i++) {
        float y;
        if (b->dec == 2) {
            if (!b->has_pend) { b->pend = x[i]; b->has_pend = 1; continue; }
            y = (b->pend + x[i]) * 0.5f; b->has_pend = 0;
        } else y = x[i];
        b->q[b->nq++] = y;
        if (b->nq == b->hop) {
            memmove(b->buf, b->buf + b->hop, (BT_NFFT - b->hop) * sizeof(float));
            memcpy(b->buf + BT_NFFT - b->hop, b->q, b->hop * sizeof(float));
            b->nq = 0;
            b->beat |= beat_step(b, onset_hop(b));
        }
    }
}

static int64_t tdiv64(int64_t a, int64_t d) { return a / d; }       // truncating, as the reference model's tdiv

static void tempo(beat_t *b) {
    // (wc: 16 x an onset value 0 .. 65535 less its mean, |wc| < 2^21 -- 32 bits; 32 x 32 -> 64-bit products are
    // a mul + mulh on the BL616, not a full 64 x 64 multiply)
    static int32_t wc[WIN] BT_RAM;
    static int64_t ac[ACMAX + 1] BT_RAM;
    int32_t t = b->t, n = t < WIN ? t : WIN;
    int64_t S = 0;
    for (int j = 0; j < n; j++) S += b->dring[(t - n + j) & 1023];
    int64_t m = (16 * S) / n;
    for (int j = 0; j < n; j++) wc[j] = (int32_t)(16 * b->dring[(t - n + j) & 1023] - m);
    for (int L = TMIN; L <= ACMAX; L++) {
        if (L > TMAX && (L & 1)) continue;                // (above TMAX only the even lags 2L are read)
        int64_t s = 0;
        if (L < n) for (int j = 0; j + L < n; j++) s += (int64_t)wc[j + L] * wc[j];
        ac[L] = s;
    }
    int64_t sc[TMAX - TMIN + 1];
    for (int L = TMIN; L <= TMAX; L++) sc[L - TMIN] = ((ac[L] + (ac[2 * L] >> 1)) >> 16) * BT_PRIOR[L - TMIN];
    int i = 0, ns = TMAX - TMIN + 1;
    for (int k = 1; k < ns; k++) if (sc[k] > sc[i]) i = k;
    int64_t best = sc[i];
    int32_t Pn = (TMIN + i) << 8;
    if (i > 0 && i < ns - 1) {
        int64_t a = sc[i - 1], c0 = sc[i], c = sc[i + 1], den = 2 * (a - 2 * c0 + c);
        if (den != 0) {
            int64_t dd = tdiv64((a - c) * 256, den);
            Pn += (int32_t)(dd < -128 ? -128 : dd > 128 ? 128 : dd);
        }
    }
    int32_t P = b->P, dP = Pn - P;
    int32_t r = (int32_t)(((int64_t)Pn * 100) / P);
    if ((r >= 180 && r <= 220) || (r >= 45 && r <= 55)) {               // an octave away: only if it persists
        int32_t d2 = Pn - b->oct_P;
        if (b->oct_P && (int64_t)(d2 < 0 ? -d2 : d2) * 10 <= b->oct_P) b->oct_n++;
        else { b->oct_n = 1; b->oct_P = Pn; }
        if (b->oct_n >= OCT_VOTES) { P = Pn; b->oct_n = 0; }
    } else if ((int64_t)(dP < 0 ? -dP : dP) * 100 > (int64_t)15 * P) { P = Pn; b->oct_n = 0; }
    else { P += dP >> 2; b->oct_n = 0; }
    b->P = P;
    int64_t pos = 0;
    for (int k = 0; k < ns; k++) if (sc[k] > 0) pos += sc[k];
    pos /= ns;
    if (best <= 0) b->lock = 0;
    else { int64_t l = (best * 2) / (pos + 1); b->lock = (int32_t)(l > 15 ? 15 : l); }
}

int beat_step(beat_t *b, int32_t o) {
    int32_t t = b->t;
    int i = t % 100;
    b->osum += o - b->oring[i];
    b->oring[i] = o;
    int64_t d = o - b->osum / 100;
    if (d < 0) d = 0;
    b->dring[t & 1023] = d;
    if (t % TEMPO_EVERY == 0 && t >= START) tempo(b);
    int32_t P = b->P, lo = (P >> 9) > 1 ? (P >> 9) : 1, hi = P >> 7;
    if (b->pen_for != P) {
        b->pen_for = P; b->pen_lo = lo; b->pen_hi = hi;
        for (int32_t tau = lo; tau <= hi; tau++) {
            int64_t r = ((int64_t)tau << 16) / P;
            r = r < 128 ? 128 : r > 512 ? 512 : r;
            b->penT[tau - lo] = BT_PEN[r - 128];
        }
    }
    int64_t c;
    if (t > lo) {
        int64_t best = 0; int have = 0;
        int32_t top = hi < t ? hi : t;
        for (int32_t tau = lo; tau <= top; tau++) {
            int64_t v = b->C[(t - tau) & 255] - b->penT[tau - lo];
            if (!have || v > best) { best = v; have = 1; }
        }
        c = d + best;
    } else c = d;
    b->C[t & 255] = c;
    int beat = 0;
    if (t >= START) {
        int32_t Pi = (P + 128) >> 8, last = t - Pi + 1;
        int64_t bv = 0; int have = 0;
        for (int32_t k = t - Pi + 1; k <= t; k++) {
            int64_t v = b->C[k & 255];
            if (!have || v > bv) { last = k; bv = v; have = 1; }
        }
        int64_t pred = ((int64_t)last << 8) + P, T = (int64_t)t << 8;
        if (!b->have_nxt || T >= b->nxt) {
            if (b->have_nxt) { beat = 1; b->last_beat = T; b->have_last = 1; b->beats++; }
            b->nxt = pred > T + (P >> 1) ? pred : pred + P;
            b->have_nxt = 1;
        } else {
            int64_t df = pred - b->nxt;
            if ((df < 0 ? -df : df) < (P >> 2)) b->nxt = (b->nxt + pred) >> 1;
        }
    }
    b->t++;
    // (after ~124 days of hops: move every time stamp back by BT_REBASE, a multiple of every ring length and of
    // TEMPO_EVERY, so the 32-bit step count never wraps -- at INT32_MAX the peak search above would never end)
    if (b->t >= (1 << 30)) {
        b->t -= BT_REBASE;
        b->nxt -= (int64_t)BT_REBASE << 8; b->last_beat -= (int64_t)BT_REBASE << 8; b->lead_last -= (int64_t)BT_REBASE << 8;
    }
    return beat;
}

void beat_frame_end(beat_t *b) {
    int64_t ph = 0, k = 0;
    if (b->lead) {                                    // the beat a lead early, once per predicted beat
        b->beat = 0;
        if (b->have_nxt && ((int64_t)b->t << 8) + ((int64_t)b->lead << 8) >= b->nxt && b->nxt - b->lead_last > (b->P >> 1)) {
            b->beat = 1; b->lead_last = b->nxt;
        }
    }
    if (b->have_last) {
        if (b->lead) {
            int64_t full = ((((int64_t)b->t << 8) + ((int64_t)b->lead << 8) - b->last_beat) * 65536) / b->P;
            k = full >> 16; ph = full & 0xFFFF;
        } else {
            ph = ((((int64_t)b->t << 8) - b->last_beat) * 65536) / b->P;
            if (ph > 65535) ph = 65535;
        }
    }
    int32_t p17 = (int32_t)((((b->beats + k) & 1) << 16) | ph);
    b->ramp = (p17 >> 9) & 0x7F;
    int w = (p17 >> 8) & 0xFF;
    if (p17 & 0x10000) w = ~w & 0xFF;
    w ^= 0x80;
    b->wave = w & 0x80 ? w - 256 : w;
    b->period = (int32_t)(((int64_t)b->P * 48) / 2560);
}
