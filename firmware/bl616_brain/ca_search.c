// See ca_search.h. Step for step the same as the Python reference model.
#include "ca_search.h"
#include <string.h>

#define CELLS (CS_GW * CS_GH)
#define GENS 240
#define WIN 80
#define LIB_PER 8

static int iabs(int v) { return v < 0 ? -v : v; }
static int imax(int a, int b) { return a > b ? a : b; }
static int imin(int a, int b) { return a < b ? a : b; }

static uint32_t rnd(ca_search_t *s) {
    uint32_t x = s->rng;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    return s->rng = x;
}

static int offsets(int shape, int r, int8_t (*out)[2]) {
    int n = 0;
    for (int dy = -r; dy <= r; dy++)
        for (int dx = -r; dx <= r; dx++) {
            if (dx == 0 && dy == 0) continue;
            if ((shape == 0 && iabs(dx) + iabs(dy) <= r) || shape == 1 || (shape == 2 && (dx == 0 || dy == 0))
                || (shape == 3 && dx * dx + dy * dy <= r * r + r)) {
                if (out) { out[n][0] = (int8_t)dy; out[n][1] = (int8_t)dx; }
                n++;
            }
        }
    return n;
}

static void random_rule(ca_search_t *s, int *r) {
    int fam = s->gen_ok ? (int)(rnd(s) & 1) : 0;
    int shape = (int)(rnd(s) % 4), radius = 1 + (int)(rnd(s) % 3);
    int k = offsets(shape, radius, 0);
    memset(r, 0, 8 * sizeof(int));
    r[0] = fam; r[1] = shape; r[2] = radius;
    if (fam == 0) {
        r[3] = 3 + (int)(rnd(s) % 14);
        r[4] = 1 + (int)(rnd(s) % (uint32_t)imax(1, k / 2));
        return;
    }
    r[3] = 5 + (int)(rnd(s) % 12);              // (5+: few-state generations run flat on the board)
    r[4] = 1 + (int)(rnd(s) % (uint32_t)imax(1, k / 4));
    r[5] = imin(k, r[4] + (int)(rnd(s) % (uint32_t)imax(1, k / 4)));
    r[6] = (int)(rnd(s) % (uint32_t)(k / 2 + 1));
    r[7] = r[6] + (int)(rnd(s) % (uint32_t)(k - r[6] + 1));
}

static void mutate(ca_search_t *s, const int *src, int *r) {
    memcpy(r, src, 8 * sizeof(int));
    int fam = r[0];
    int f = 1 + (int)(rnd(s) % (fam == 0 ? 4u : 7u));
    int d = (rnd(s) & 1) ? 1 : -1;
    if (f == 1) r[1] = (r[1] + d) & 3;
    else if (f == 2) r[2] = imax(1, imin(3, r[2] + d));
    else if (f == 3) r[3] = imax(fam == 0 ? 3 : 5, imin(16, r[3] + d));
    else r[f] += d;
    int k = offsets(r[1], r[2], 0);
    r[4] = imax(1, imin(k, r[4]));
    if (fam == 1) {
        r[5] = imax(r[4], imin(k, r[5]));
        r[6] = imax(0, imin(k, r[6]));
        r[7] = imax(r[6], imin(k, r[7]));
    }
}

static int twin(const int *p, const int *q) {
    if (p[0] != q[0] || p[1] != q[1] || p[2] != q[2]) return 0;
    int d = 0;
    for (int i = 3; i < 8; i++) d += iabs(p[i] - q[i]);
    return d <= 2;
}

static void start(ca_search_t *s) {
    if (s->nlib && (rnd(s) & 1)) mutate(s, s->lib[rnd(s) % (uint32_t)s->nlib].r, s->rule);
    else random_rule(s, s->rule);
    uint32_t n = (uint32_t)s->rule[3];
    for (int y = 0; y < CS_GH; y++)
        for (int x = 0; x < CS_GW; x++) s->g[y][x] = (int8_t)(rnd(s) % n);
    memcpy(s->g1, s->g, sizeof s->g);
    s->noffs = offsets(s->rule[1], s->rule[2], s->offs);
    s->gen = 0;
    s->ch = s->eq = s->p2 = 0;
    memset(s->hist, 0, sizeof s->hist);
}

static void finish(ca_search_t *s) {
    s->tested++;
    int64_t tot = (int64_t)CELLS * WIN;
    int64_t a = 1000 * s->ch / tot, sq = 0;
    for (int i = 0; i < 16; i++) sq += s->hist[i] * s->hist[i];
    int64_t chance = sq * 1000 / (tot * tot);
    int64_t eq = 1000 * s->eq / (2 * tot);
    int64_t den = 1000 - chance; if (den < 1) den = 1;
    int64_t num = (eq - chance) * 1000;
    // (floored division, as the reference model's; a negative structure is rejected below either way)
    int64_t st = num >= 0 ? num / den : -((-num + den - 1) / den);
    int64_t p2 = 1000 * s->p2 / tot;
    if (a < 5 || a > 600 || chance > 900 || st < 150 || (p2 > 990 && a > 20)) return;
    int score = (int)(st * (a < 150 ? a : 150) / 150);
    if (score <= 0) return;
    for (int e = 0; e < s->nlib; e++)
        if (twin(s->lib[e].r, s->rule)) {
            if (score > s->lib[e].score) { s->lib[e].score = score; s->kept++; }
            return;
        }
    int mine = 0, lo = -1;
    for (int e = 0; e < s->nlib; e++)
        if (s->lib[e].r[0] == s->rule[0]) { mine++; if (lo < 0 || s->lib[e].score < s->lib[lo].score) lo = e; }
    if (mine < LIB_PER) {
        s->lib[s->nlib].score = score; memcpy(s->lib[s->nlib].r, s->rule, sizeof s->rule); s->nlib++;
        s->kept++;
        return;
    }
    if (score > s->lib[lo].score) { s->lib[lo].score = score; memcpy(s->lib[lo].r, s->rule, sizeof s->rule); s->kept++; }
}

// wrapped indices for -3 .. size + 2 (offsets reach radius 3): no divides in the step (the BL616 has none fast)
#define WR 3
static uint8_t xw[CS_GW + 2 * WR], yw[CS_GH + 2 * WR];

// the grid with a wrapped margin of WR cells (the torus unrolled): a neighbour is one fixed offset away, so the
// step's inner loop is a load and a compare (rather than two table lookups and a multiply: ~3x faster)
#define PW (CS_GW + 2 * WR)
#ifdef __riscv
#define CA_RAM __attribute__((section(".wifi_ram.ca")))
#else
#define CA_RAM
#endif
static int8_t pg[(CS_GH + 2 * WR) * PW] CA_RAM;
static void pad(const int8_t (*g)[CS_GW]) {
    for (int y = 0; y < CS_GH; y++) {
        int8_t *d = pg + (y + WR) * PW;
        const int8_t *r = g[y];
        for (int x = 0; x < CS_GW; x++) d[WR + x] = r[x];
        for (int i = 0; i < WR; i++) { d[i] = r[CS_GW - WR + i]; d[WR + CS_GW + i] = r[i]; }
    }
    for (int i = 0; i < WR * PW; i++) { pg[i] = pg[CS_GH * PW + i]; pg[(WR + CS_GH) * PW + i] = pg[WR * PW + i]; }
}

static void step(ca_search_t *s) {
    if (!xw[0]) {
        for (int i = 0; i < CS_GW + 2 * WR; i++) xw[i] = (uint8_t)((i - WR + CS_GW) % CS_GW);
        for (int i = 0; i < CS_GH + 2 * WR; i++) yw[i] = (uint8_t)((i - WR + CS_GH) % CS_GH);
    }
    int fam = s->rule[0], n = s->rule[3], thr = s->rule[4], bhi = s->rule[5], slo = s->rule[6], shi = s->rule[7];
    int no = s->noffs;
    int16_t off[48];
    for (int k = 0; k < no; k++) off[k] = (int16_t)(-(s->offs[k][0] * PW + s->offs[k][1]));
    pad(s->g);
    for (int y = 0; y < CS_GH; y++)
        for (int x = 0; x < CS_GW; x++) {
            const int8_t *c = pg + (y + WR) * PW + WR + x;
            int g = *c, cnt = 0, v;
            if (fam == 0) {
                int nx = g + 1 >= n ? 0 : g + 1;
                for (int k = 0; k < no; k++) cnt += c[off[k]] == nx;
                v = cnt >= thr ? nx : g;
            } else {
                for (int k = 0; k < no; k++) cnt += c[off[k]] == 1;
                if (g == 0) v = (cnt >= thr && cnt <= bhi) ? 1 : 0;
                else if (g == 1) v = (cnt >= slo && cnt <= shi) ? 1 : (n > 2 ? 2 : 0);
                else v = g + 1 >= n ? 0 : g + 1;
            }
            s->nw[y][x] = (int8_t)v;
        }
    s->gen++;
    if (s->gen > GENS - WIN) {
        int32_t ch = 0, eq = 0, p2 = 0, h[16] = {0};          // (one step's counts fit 32 bits: no carries in the loop)
        for (int y = 0; y < CS_GH; y++)
            for (int x = 0; x < CS_GW; x++) {
                int v = s->nw[y][x];
                ch += v != s->g[y][x];
                eq += (v == s->nw[y][xw[x - 1 + WR]]) + (v == s->nw[yw[y - 1 + WR]][x]);
                p2 += v == s->g1[y][x];
                h[v]++;
            }
        s->ch += ch; s->eq += eq; s->p2 += p2;
        for (int i = 0; i < 16; i++) s->hist[i] += h[i];
    }
    memcpy(s->g1, s->g, sizeof s->g);
    memcpy(s->g, s->nw, sizeof s->g);
}

void ca_search_init(ca_search_t *s, int gen_ok) {
    memset(s, 0, sizeof *s);
    s->gen_ok = gen_ok;
    s->rng = 0x2545F491u;
    start(s);
}

void ca_search_run(ca_search_t *s, int gens) {
    for (int i = 0; i < gens; i++) {
        step(s);
        if (s->gen == GENS) { finish(s); start(s); }
    }
}
