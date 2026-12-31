// See attr_search.h. Line for line the same as the Python reference model.
#include "attr_search.h"
#include <string.h>

static const uint16_t QS[64] = {201, 603, 1005, 1406, 1806, 2205, 2603, 2999, 3393, 3785, 4175, 4563, 4948, 5330,
    5708, 6083, 6455, 6822, 7186, 7545, 7900, 8249, 8594, 8934, 9268, 9597, 9920, 10237, 10548, 10852, 11150,
    11441, 11726, 12003, 12273, 12536, 12791, 13038, 13278, 13509, 13733, 13948, 14154, 14353, 14542, 14723,
    14895, 15058, 15212, 15356, 15492, 15618, 15735, 15842, 15940, 16028, 16106, 16175, 16234, 16283, 16323,
    16352, 16372, 16382};
#define WARM 256
#define NPTS 8192
#include "nv_mode.h"
#define GW NV_GW
#define GH NV_GH
#define SX (GW / 4)
#define SY (GH / 4)
#define TWIN 40

static int s16(uint32_t v) { v &= 0xFFFF; return (v & 0x8000) ? (int)v - 0x10000 : (int)v; }
static int s8(uint32_t v) { v &= 0xFF; return (v & 0x80) ? (int)v - 0x100 : (int)v; }
// (>> on negative ints: arithmetic, as Python's)
static int asr(int v, int n) { return v >= 0 ? v >> n : -((-v - 1) >> n) - 1; }
static uint32_t tsin(uint32_t ph) {
    int i = (ph & 0x4000) ? ((~ph) >> 8) & 63 : (ph >> 8) & 63;
    uint32_t m = QS[i];
    return (ph & 0x8000) ? ((uint32_t)(-(int)m) & 0xFFFF) : m;
}
static uint32_t k75(int v) { return (uint32_t)(asr(v, 1) + asr(v, 2)) & 0xFF; }
static int iabs(int v) { return v < 0 ? -v : v; }

static uint32_t rnd(attr_search_t *s) {             // xorshift32 (its own: drift's draws stay drift's)
    uint32_t x = s->rng;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    return s->rng = x;
}

static void start(attr_search_t *s) {
    int fam = (int)(s->k % AS_NFAM);
    s->k++;
    int n = s->nlib[fam];
    if (n && (rnd(s) & 1)) {
        const as_entry_t *base = &s->lib[fam][rnd(s) % (uint32_t)n];
        for (int i = 0; i < 4; i++) {
            int v = base->p[i] + (int)(rnd(s) % 17) - 8;
            s->p[i] = v < -128 ? -128 : v > 127 ? 127 : v;
        }
    } else {
        for (int i = 0; i < 4; i++) s->p[i] = s8(rnd(s));
    }
    s->fam = fam;
    s->x = 0x0CCD; s->y = 0x0666;
    s->i = s->on = s->nf = s->nc = 0;
    memset(s->fine, 0, sizeof s->fine);
    memset(s->coarse, 0, sizeof s->coarse);
}

static void finish(attr_search_t *s) {
    s->tested++;
    int nf = s->nf, nc = s->nc;
    if (s->on * 10 < NPTS * 9 || nc < 40 || nc > 1300) return;
    int r = 100 * nf / nc;
    if (r < 200 || r > 380) return;
    int score = (nc < 800 ? nc : 800) * (100 - iabs(r - 290)) / 100;
    if (score <= 0) return;
    as_entry_t *lib = s->lib[s->fam];
    int n = s->nlib[s->fam];
    for (int e = 0; e < n; e++) {                    // a near twin: keep the better one
        int d = 0;
        for (int j = 0; j < 4; j++) d += iabs(lib[e].p[j] - s->p[j]);
        if (d < TWIN) {
            if (score > lib[e].score) {
                lib[e].score = score;
                for (int j = 0; j < 4; j++) lib[e].p[j] = s->p[j];
                s->kept++;
            }
            return;
        }
    }
    int slot = -1;
    if (n < AS_LIB_N) { slot = n; s->nlib[s->fam] = n + 1; }
    else {
        int lo = 0;
        for (int e = 1; e < n; e++) if (lib[e].score < lib[lo].score) lo = e;
        if (score > lib[lo].score) slot = lo;
    }
    if (slot >= 0) {
        lib[slot].score = score;
        for (int j = 0; j < 4; j++) lib[slot].p[j] = s->p[j];
        s->kept++;
    }
}

void attr_search_init(attr_search_t *s) {
    memset(s, 0, sizeof *s);
    s->rng = 0x9E3779B9u;
    s->lfsr = 0xACE1;
    start(s);
}

void attr_search_run(attr_search_t *s, int steps) {
    uint32_t x = s->x, y = s->y, lfsr = s->lfsr;
    for (int t = 0; t < steps; t++) {
        int fam = s->fam, a = s->p[0], b = s->p[1], c = s->p[2], d = s->p[3];
        int sx = s16(x), sy = s16(y);
        if (fam < 2) {
            int jit = (int)(lfsr & 0x1FF);
            if (jit & 0x100) jit -= 0x200;
            if (fam == 0) {                          // de Jong
                uint32_t s1 = tsin((uint32_t)asr(a * sy, 6) & 0xFFFF);
                uint32_t c1 = tsin(((uint32_t)asr(b * sx, 6) + 0x4000) & 0xFFFF);
                uint32_t s2 = tsin((uint32_t)asr(c * sx, 6) & 0xFFFF);
                uint32_t c2 = tsin(((uint32_t)asr(d * sy, 6) + 0x4000) & 0xFFFF);
                x = (s1 - c1 + (uint32_t)jit) & 0xFFFF; y = (s2 - c2 - (uint32_t)jit) & 0xFFFF;
            } else {                                 // Clifford
                uint32_t s1 = tsin((uint32_t)asr(a * sy, 5) & 0xFFFF);
                uint32_t c1 = tsin(((uint32_t)asr(a * sx, 5) + 0x4000) & 0xFFFF);
                uint32_t s2 = tsin((uint32_t)asr(b * sx, 5) & 0xFFFF);
                uint32_t c2 = tsin(((uint32_t)asr(b * sy, 5) + 0x4000) & 0xFFFF);
                uint32_t q1 = (uint32_t)asr(c * s16(c1), 7) & 0xFFFF;
                uint32_t q2 = (uint32_t)asr(d * s16(c2), 7) & 0xFFFF;
                x = ((uint32_t)asr(s16(s1), 1) + q1 + (uint32_t)jit) & 0xFFFF;
                y = ((uint32_t)asr(s16(s2), 1) + q2 - (uint32_t)jit) & 0xFFFF;
            }
            lfsr = ((lfsr << 1) & 0xFFFF) | (((lfsr >> 15) ^ (lfsr >> 13) ^ (lfsr >> 12) ^ (lfsr >> 10)) & 1);
        } else {                                     // IFS (+ sine fold; 4, 5: flames)
            int ks = (int)(lfsr & 1);
            int kr = s8(k75(ks ? c : a)), ki = s8(k75(ks ? d : b));
            uint32_t nx = (uint32_t)(asr(kr * sx, 7) - asr(ki * sy, 7) + (fam > 3 ? (ks ? 0xC000 : 0x4000) : (ks ? 0xD000 : 0x3000))) & 0xFFFF;
            uint32_t ny = (uint32_t)(asr(ki * sx, 7) + asr(kr * sy, 7)) & 0xFFFF;
            lfsr = ((lfsr << 1) & 0xFFFF) | (((lfsr >> 15) ^ (lfsr >> 13) ^ (lfsr >> 12) ^ (lfsr >> 10)) & 1);
            if (fam == 3) { x = tsin(nx); y = tsin(ny); } else { x = nx; y = ny; }
            if (fam == 4 || (fam == 5 && !ks)) {     // the swirl: turned by its r^2
                sx = s16(x); sy = s16(y);
                uint32_t ph = 2u * (uint32_t)(asr(asr(sx, 8) * sx, 7) - asr(~asr(sy, 8) * sy, 7));
                int s1 = asr(s16(tsin(ph & 0xFFFF)), 7), c1 = asr(s16(tsin((ph + 0x4000) & 0xFFFF)), 7);
                x = (uint32_t)(asr(s1 * sx, 7) - asr(c1 * sy, 7)) & 0xFFFF;
                y = (uint32_t)(asr(c1 * sx, 7) + asr(s1 * sy, 7)) & 0xFFFF;
                for (int j = 0; j < 2; j++)
                    lfsr = ((lfsr << 1) & 0xFFFF) | (((lfsr >> 15) ^ (lfsr >> 13) ^ (lfsr >> 12) ^ (lfsr >> 10)) & 1);
            }
        }
        s->i++;
        if (s->i <= WARM) continue;
        uint32_t ax = (x & 0x8000) ? ((uint32_t)(-(int)x) & 0xFFFF) : x;
        uint32_t ay = (y & 0x8000) ? ((uint32_t)(-(int)y) & 0xFFFF) : y;
        int sh = fam == 3 ? 13 : 14;
        uint32_t dx = ((ax * SX) >> sh) & 0x1FF, dy = ((ay * SY) >> sh) & 0x1FF;
        uint32_t col = ((x & 0x8000) ? GW / 2 - dx : GW / 2 + dx) & 0x3FF;
        uint32_t row = ((y & 0x8000) ? GH / 2 - dy : GH / 2 + dy) & 0x3FF;
        if (row < GH && col < GW) {
            s->on++;
            int f = (int)((row >> 2) * 120 + (col >> 2));
            if (!s->fine[f]) { s->fine[f] = 1; s->nf++; }
            int g = (int)((row >> 3) * 60 + (col >> 3));
            if (!s->coarse[g]) { s->coarse[g] = 1; s->nc++; }
        }
        if (s->i == WARM + NPTS) {
            s->x = (uint16_t)x; s->y = (uint16_t)y; s->lfsr = (uint16_t)lfsr;
            finish(s);
            start(s);
            x = s->x; y = s->y; lfsr = s->lfsr;
        }
    }
    s->x = (uint16_t)x; s->y = (uint16_t)y; s->lfsr = (uint16_t)lfsr;
}
