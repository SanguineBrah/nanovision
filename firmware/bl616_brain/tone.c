// Music tone: calm .. intense. A linear score of treble share, density and noisiness, fitted offline on music of
// known character; see the wiki page Audio-Analysis.
#include "tone.h"

enum { C0 = -9322, C_TS = -300, C_DN = 634, C_NZ = 362, NEUTRAL = 218, K_ABS = 96, K_REL = 96, OFF_MAX = 80, FPS = 30 };

void tone_init(tone_t *t) {
    *t = (tone_t){0};
    t->score = NEUTRAL;
}

static void tone_second(tone_t *t) {
    int np = t->np;
    if (np * 2 >= FPS) {
        int ts = (t->st << 8) / (t->sb + t->sm + t->st + 1);
        int dn = ((t->sm + t->st) << 6) / (t->sl + np);
        int nz = t->sn / np;
        int a = (C0 + C_TS * ts + C_DN * dn + C_NZ * nz) >> 8;     // (arithmetic shift: floor)
        a = a < 0 ? 0 : a > 400 ? 400 : a;
        t->score = a;
        if (!t->warm) { t->fa = a << 9; t->sa = a << 14; t->warm = 1; }
        t->fa += (a << 4) - (t->fa >> 5);                        // (no rounding drift)
        t->fast = t->fa >> 5;
        t->sa += t->fast - (t->sa >> 10);
        t->slow = t->sa >> 10;
        int v = (K_ABS * ((t->fast >> 4) - NEUTRAL) + K_REL * ((t->fast - t->slow) >> 4)) >> 6;
        t->tgt = v < -OFF_MAX ? -OFF_MAX : v > OFF_MAX ? OFF_MAX : v;
        t->quiet = 0;
    } else {
        t->tgt = 0;
        if (t->quiet < 1000000) t->quiet++;
    }
    t->off += (t->tgt > t->off) - (t->tgt < t->off);
    t->sb = t->sm = t->st = t->sl = t->sn = t->np = t->n = 0;
}

void tone_frame(tone_t *t, int lvl, int bass, int mid, int treble, int noisy, int present) {
    if (present) { t->sb += bass; t->sm += mid; t->st += treble; t->sl += lvl; t->sn += noisy; t->np++; }
    if (++t->n < FPS) return;
    tone_second(t);
}
