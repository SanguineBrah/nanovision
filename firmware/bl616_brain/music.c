// See music.h.
#include "music.h"
#include <string.h>

static const uint8_t WGT[41] = {0, 0, 0, 0, 0, 0, 0, 0, 169, 194, 215, 231, 242, 250, 254, 255, 254, 251, 246,
                                241, 234, 227, 219, 211, 203, 194, 186, 178, 170, 162, 155, 147, 140, 134, 127,
                                121, 115, 109, 104, 99, 94};
#define M28 ((1u << 28) - 1)
#define M20 ((1u << 20) - 1)

static int ad(uint16_t p, uint16_t q) { int d = p > q ? p - q : q - p; return (d & 0xFFFF) >> 8; }

void music_init(music_t *m) {
    memset(m, 0, sizeof *m);
    m->cur = 15; m->period = 240; m->inc = 4369;
}

void music_tick(music_t *m, int level, int bass, int mid, int treble, int beat, int present) {
    int bev = beat == 0xFF && m->bprev != 0xFF;
    uint32_t ph_old = m->ph;
    m->ramp = (ph_old >> 9) & 0x7F;
    int w = (ph_old >> 8) & 0xFF;
    if (ph_old & 0x10000) w = ~w & 0xFF;
    w ^= 0x80;
    m->wave = (int8_t)(w & 0x80 ? w - 256 : w);
    m->energy = (m->en >> 8) & 0xFF;
    int nsum = ad(m->fb, m->sb) + ad(m->fm, m->sm) + ad(m->ft, m->st);
    int nov_now = nsum > 255 ? 255 : nsum;
    int nov_old = m->novelty, refr_old = m->refr, warm_old = m->warm;
    uint16_t nv_avg_old = m->nv_avg;
    m->novelty = (uint8_t)(nov_old - (nov_old >> 2) + (nov_now >> 2));
    m->nv_avg = (uint16_t)(nv_avg_old - (nv_avg_old >> 8) + nov_old);
    m->refr = refr_old ? refr_old - 1 : 0;
    m->warm = !present ? 0 : (warm_old == 300 ? 300 : warm_old + 1);
    m->section = 0;
    if (refr_old == 0 && warm_old == 300 && nov_old > ((nv_avg_old >> 8) << 1) + 24) {
        m->section = 1; m->refr = 120; m->sections = (m->sections + 1) & 0xF;
    }
    if (!m->no_tempo) {                 // (no_tempo: the brain has the raw-audio beat tracker, beat.c)
    uint32_t nw = (ph_old + m->inc) & 0x1FFFF;
    int q = (ph_old >> 14) & 3;
    if (bev && (q == 3 || q == 0)) {
        uint32_t lo = ph_old & 0xFFFF;
        lo = (lo & 0x8000) ? (lo + ((((~lo) + 1) & 0xFFFF) >> 1)) & 0xFFFF : (lo - (lo >> 1)) & 0xFFFF;
        nw = (nw & 0x10000) | lo;
    }
    m->ph = nw;
    int db = bass > m->pb ? bass - m->pb : 0, dm = mid > m->pm ? mid - m->pm : 0, dt = treble > m->pt ? treble - m->pt : 0;
    int onset = db + dm + dt; if (onset > 255) onset = 255;
    m->bprev = (uint8_t)beat;
    m->pb = (uint8_t)bass; m->pm = (uint8_t)mid; m->pt = (uint8_t)treble;
    m->wp = (m->wp + 1) & 0x7F;
    m->hb[m->wp] = (uint8_t)onset;
    uint32_t msum = 0;
    for (int lag = 8; lag <= 80; lag++) {
        uint32_t sv = m->S[lag];
        uint32_t mp = ((uint32_t)onset * m->hb[(m->wp - lag) & 0x7F]) & M28;
        m->S[lag] = (sv - (sv >> 7) + ((mp >> 4) & 0xFFFF)) & M20;
        if (lag <= 40) msum += sv;
    }
    msum &= (1u << 25) - 1;
    uint32_t bestv = 0, curv = 0, scur = 0;
    int bestL = 0;
    for (int L = 8; L <= 40; L++) {
        uint32_t s1 = m->S[L];
        uint32_t mp = (uint32_t)(((uint64_t)((s1 + (m->S[(2 * L) & 0x7F] >> 1)) & M28) * WGT[L]) & M28);
        if (mp > bestv) { bestv = mp; bestL = L; }
        if (L == m->cur) { curv = mp; scur = s1; }
    }
    int perr = m->cur * 16 - m->period;
    int pnew = m->period + (perr >> 3);
    if (bestv > curv + (curv >> 2)) m->cur = bestL;
    m->period = (uint16_t)(pnew & 0xFFF);
    if (present && scur > (((msum >> 5) & 0xFFFFF) << 1)) { if (m->lock < 15) m->lock++; }
    else if (m->lock > 0) m->lock--;
    uint32_t qd = m->period ? (1u << 20) / m->period : (1u << 21) - 1;
    m->inc = (uint16_t)(qd >= 65536 ? 0xFFFF : qd);
    }
    m->fb = (uint16_t)(m->fb - (m->fb >> 4) + (bass << 4));
    m->fm = (uint16_t)(m->fm - (m->fm >> 4) + (mid << 4));
    m->ft = (uint16_t)(m->ft - (m->ft >> 4) + (treble << 4));
    m->sb = (uint16_t)(m->sb - (m->sb >> 9) + (bass >> 1));
    m->sm = (uint16_t)(m->sm - (m->sm >> 9) + (mid >> 1));
    m->st = (uint16_t)(m->st - (m->st >> 9) + (treble >> 1));
    m->en = (uint16_t)(m->en - (m->en >> 6) + (level << 2));
}
