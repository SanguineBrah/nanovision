// See gp_dir.h. Step for step the same as tools/host_gp.py.
#include "gp_dir.h"
#include "nv_mode.h"
#include "mathf.h"
#if defined(NV_LCD)
#include "gp_tables_lcd.h"
#else
#include "gp_tables.h"
#endif
_Static_assert(GP_MAX_NWALK <= GPD_MAXWALK, "a program walks more parameters than gpd_walk_t holds");

#define GLIDE 9
#define A_TABLE 768    // (768-word programs, as tools/gp_load.py)
#define FLOOR_MAG 8    // floor, flash-safe mode: the near ground stretches the picture at most 8 x (host_gp.py FLOOR_MAG)
#define A_PARAM 1024
#define A_ENTRY 1056
#define A_CTL 1059

static const uint16_t *g_sh, *g_bd;
static const uint8_t *g_kn;
static int fv(int i) {
    const gp_field_t *f = &GP_FIELD[i];
    uint16_t r = g_kn[f->reg] ? g_bd[f->reg] : g_sh[f->reg];
    int v = (r >> f->sh) & ((1 << f->wd) - 1);
    return (f->sgn && (v >> (f->wd - 1)) & 1) ? v - (1 << f->wd) : v;
}
static uint32_t pick(gpd_t *g, uint32_t n) {
    uint32_t x = g->rs;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    g->rs = x;
    return x % n;
}

// the programs' words, unpacked from GPZ at start (tools/gen_gp_tables.py's pack_words; branch targets relative)
static uint32_t gp_w[GP_NWORDS];
static uint16_t GPH[GP_NHALF][128];                             // the tables' halves (GPHZ unpacked)
static void unpack(void) {
    nv_undelta2(GPHZ, GPH[0], GP_NHALF * 128);
    const uint8_t *p = GPZ;
    uint32_t *o = gp_w;
    while (o < gp_w + GP_NWORDS) {
        unsigned h = *p++;
        if (h >= 0xE0) {                                       // a copy of 2 .. 33 earlier words
            unsigned off = *p++;
            if (off & 0x80) off = (off & 0x7F) << 8 | *p++;
            for (unsigned k = (h & 31) + 2; k; k--, o++) *o = o[-(int)off];
        } else {                                               // a word: op, rd / ra, then 0 .. 3 bytes of rb / imm
            unsigned c = h >> 5, nb = c > 3 ? c - 3 : c;
            uint32_t w = (uint32_t)(h & 31) << 27 | (uint32_t)*p++ << 19, x = 0;
            while (nb--) x = x << 8 | *p++;
            if (c > 3) x = (x >> 4) | (x & 15) << 15;          // (rotated: imm << 4 | rb)
            *o++ = w | x;
        }
    }
}

void gpd_init(gpd_t *g) {
    unpack();
    for (unsigned i = 0; i < sizeof *g; i++) ((uint8_t *)g)[i] = 0;
    g->rows = GP_ROWS_PLAIN; g->cols = GP_COLS_PLAIN; g->lrows = 255;
    g->rs = 0x9E3779B9u;
    g->bint = 15 << 8; g->blen = 4; g->esc = 256 << 8;
}

// the program's parameters from the fields (host_gp.Director.params): into p[], marking have
static void params(gpd_t *g, int name, int safe, int32_t *p, uint32_t *have) {
#define SETP(k, v) do { p[k] = (v); *have |= 1u << (k); } while (0)
    int cam = fv(GF_DR_SPEED) * 32;
    if (safe) cam = cam < -64 ? -64 : cam > 64 ? 64 : cam;
    cam *= NV_C4;                                                             // (rows / cells x 256 a frame: on screen as at 4 px)
    int axis = fv(GF_DR_AXIS) * NV_GH / 256;
    static const int RAD[4] = {135, 115, 95, 74}, TIL[4] = {2, 3, 4, 4};
    switch (name) {
    case GP_VLENS:                                                            // (host_gp: the row program's light in m13; not radial's)
        SETP(20, g->rows == GP_RADIAL ? 0 : 1);
        break;
    case GP_WATER2: {                                                         // (host_gp: perspective water)
        static const int R2[4] = {768, 1536, 2048, 3072}, L2[4] = {20000, 14000, 10000, 7000}, W2[4] = {24, 32, 40, 56};
        static const int X2[4] = {80, 96, 110, 120}, C2[4] = {13333, 9333, 6667, 4667}, H2[4] = {50, 64, 80, 96};
        int rp = fv(GF_DR_RIPPLE), ln = fv(GF_DR_RIPPLE_LEN);
        SETP(0, axis); SETP(2, R2[rp] * NV_C4 * NV_H / 1080); SETP(3, L2[ln]);   // (sizes: the same share of the screen in either mode)
        SETP(5, fv(GF_DR_DARK) ? 150 : 200); SETP(7, W2[rp] * NV_W / 1920);
        SETP(1, X2[rp]); SETP(4, C2[ln]); SETP(6, H2[ln] * NV_GW / 480); SETP(14, fv(GF_DR_SIDE) ? 900 : -900);   // (the cross ripple)
        break;
    }
    case GP_FLOOR: {
        int k = 7500 << fv(GF_DR_DEPTH), hz = fv(GF_DR_AXIS) * NV_H / 256, dm = NV_H - hz, k2;
        k = (k > 65535 ? 65535 : k) * NV_H / 1080 * NV_H / 1080 * NV_C4; if (k > 65535) k = 65535;
        if (fv(GF_DR_CORRIDOR) && hz > dm) dm = hz;             /* the nearest line's d */
        if (safe) {                                             /* (flash-safe mode only; host_gp.py's FLOOR_MAG: */
            k2 = (NV_GH * 8 / 9) * dm / FLOOR_MAG; if (k < k2) k = k2;  /*  the near ground stretches the picture */
            k2 = dm * dm / (NV_CELL * FLOOR_MAG); if (k < k2) k = k2;     /*  at most that much) */
        }
        if (k > 65535) k = 65535;
        SETP(0, hz); SETP(1, k); SETP(2, cam);
        SETP(4, 150 * NV_H / 1080); SETP(5, 24 * NV_H / 1080); SETP(6, fv(GF_DR_CORRIDOR));
        break;
    }
    case GP_DRUM: case GP_GLASS: {
        int t = fv(GF_DR_TRAVEL), at = t < 0 ? -t : t;
        SETP(0, axis); SETP(1, RAD[fv(GF_DR_DEPTH)] * NV_GH / 270); SETP(2, cam);
        SETP(3, at <= 2 ? 0 : (t > 0 ? 1 : -1) * ((at - 2) * 96 * NV_GH / 270));   // (3 (|t| - 2) / 8 rows a frame, as dispread.v's)
        break;
    }
    case GP_VDRUM: case GP_VGLASS: {                                          // (drum's, in px: host_gp)
        static const int VRAD[4] = {540, 460, 380, 296};
        int t = fv(GF_DR_TRAVEL), at = t < 0 ? -t : t;
        SETP(16, fv(GF_DR_AXIS) * NV_W / 256); SETP(17, VRAD[fv(GF_DR_DEPTH)] * NV_H / 1080); SETP(18, cam * 4 / NV_C4);
        SETP(19, at <= 2 ? 0 : (t > 0 ? 1 : -1) * ((at - 2) * 384 * NV_W / 1920));
        SETP(name == GP_VDRUM ? 20 : 21, g->rows == GP_RADIAL ? 0 : 1);     // (the row program's light in m13, as vlens's)
        break;
    }
    case GP_TILES:
        SETP(0, TIL[fv(GF_DR_DEPTH)]); SETP(1, fv(GF_DR_SIDE)); SETP(2, cam);   // (1: plain / mirrored copies)
        break;
    case GP_MIRROR: {
        int strip = safe ? 0 : fv(GF_MIRROR_STRIP);
        int S = (strip == 0 ? 2048 : strip * 16) * NV_W / 1920;   // (px sizes: the mode's, C's / truncating as host_gp's tdiv)
        int tilt = fv(GF_MIRROR_TILT) * 4 * (fv(GF_MIRROR_TILT_DIR) ? -1 : 1);
        SETP(16, fv(GF_MIRROR_AXIS) * 8 * NV_W / 1920); SETP(17, S); SETP(18, fv(GF_MIRROR_PHASE) * S / 4); SETP(19, fv(GF_MIRROR_SHIFT) * 16 * NV_W / 1920);
        SETP(20, tilt); SETP(21, fv(GF_MIRROR_WAVE) * 16 * NV_W / 1920); SETP(22, 300); SETP(23, (fv(GF_MIRROR_WAVE_FREQ) + 1) * 65536 / 4 / NV_H);
        { int a = fv(GF_MIRROR_PHASE_AMP) * S / 8, c = 40 * (32 << fv(GF_MIRROR_PHASE_PERIOD)) / 63;   /* (capped: lines part by <= ~4 px) */
          SETP(24, fv(GF_MIRROR)); SETP(25, a < c ? a : c); SETP(26, 65536 >> (fv(GF_MIRROR_PHASE_PERIOD) + 5)); }
        SETP(27, fv(GF_MIRROR_PHASE_SHAPE) * 16); SETP(28, fv(GF_MIRROR_PHASE_SCROLL) * 64);   // (27 in 16ths: it glides)
        break;
    }
    default: break;
    }
#undef SETP
}

static void put(gpd_write_fn wr, uint16_t a, uint32_t d) {
    wr(63, a); wr(81, (uint16_t)d); wr(82, (uint16_t)(d >> 16));
}
static void put_params(gpd_write_fn wr, const uint16_t *v, uint32_t mask) {   // runs of consecutive numbers
    int last = -2;
    for (int n = 0; n < 32; n++) {
        if (!(mask >> n & 1)) continue;
        if (n != last + 1) wr(63, (uint16_t)(A_PARAM + n));
        wr(81, v[n]); wr(82, 0);
        last = n;
    }
}

// load the composition of the row and column programs (gp_load.load)
static void load(gpd_t *g, gpd_write_fn wr, const uint16_t *pv, uint32_t pmask) {
    const gp_mod_t *R = &GP_MOD[g->rows], *C = &GP_MOD[g->cols];
    int base = R->n, end = R->n + C->n;
    put(wr, A_CTL, 0);
    wr(63, 0);
    for (int i = 0; i < R->n; i++) {
        uint32_t w = gp_w[R->w + i];
        int op = (int)(w >> 27), rg = 3;                   // (its handler: the entry at or before it)
        if ((op >= 23 && op <= 27) || op == 29) w = (w & ~0x3FFu) | ((w + (uint32_t)i) & 0x3FF);   // (relative: gp_w)
        for (int h = 0; h < 3; h++) if (R->entry[h] >= 0 && R->entry[h] <= i && (rg == 3 || R->entry[h] > R->entry[rg])) rg = h;
        if (op == 28 && rg < 3 && C->entry[rg] >= 0) w = (27u << 27) | (uint32_t)((base + C->entry[rg]) & 0x3FF);
        wr(81, (uint16_t)w); wr(82, (uint16_t)(w >> 16));
    }
    for (int i = 0; i < C->n; i++) {
        uint32_t w = gp_w[C->w + i];
        int op = (int)(w >> 27);
        if ((op >= 23 && op <= 27) || op == 29) w = (w & ~0x3FFu) | ((w + (uint32_t)(base + i)) & 0x3FF);
        wr(81, (uint16_t)w); wr(82, (uint16_t)(w >> 16));
    }
    wr(81, 0); wr(82, (uint16_t)((28u << 27) >> 16));          // the shared END
    const gp_mod_t *TM = R->table_n ? R : C;                // (the table: in 128-word halves, shared ones stored once)
    if (TM->table_n) {
        wr(63, A_TABLE);
        for (int i = 0; i < TM->table_n; i++) { wr(81, i < 128 ? GPH[TM->t0][i] : GPH[TM->t1][i - 128]); wr(82, 0); }
    }
    uint16_t v[32]; uint32_t m = 0;
    for (int i = 0; i < R->np; i++) { v[GPPN[R->p + i]] = GPPV[R->p + i]; m |= 1u << GPPN[R->p + i]; }
    for (int i = 0; i < C->np; i++) { v[GPPN[C->p + i]] = GPPV[C->p + i]; m |= 1u << GPPN[C->p + i]; }
    for (int n = 0; n < 32; n++) if (pmask >> n & 1) { v[n] = pv[n]; m |= 1u << n; }
    put_params(wr, v, m);
    for (int e = 0; e < 3; e++)
        put(wr, (uint16_t)(A_ENTRY + e), (uint32_t)(R->entry[e] >= 0 ? R->entry[e] : C->entry[e] >= 0 ? base + C->entry[e] : end));
    if (g->rows != g->lrows) put(wr, A_TABLE + 255, 0);     // (a new row program: table 255 is no program's mark -- the
    g->lrows = g->rows;                                     //  table-keeping ones start afresh; host_gp.Director)
    put(wr, A_CTL, 1u | ((R->rows || C->rows) ? 2u : 0u));
}

// P13: the beat's phase (low byte) and a pulse on each confident beat (high byte: 192, 255 on a downbeat, decaying);
// programs detect beats from this pulse -- host_gp.Director.beat_clock
static int beat_clock(gpd_t *g, int beat, int down, int period) {
    g->bn++;
    if (beat) {
        if (!period && g->bn >= 7 && g->bn <= 60) g->bint += ((g->bn << 8) - g->bint) >> 2;
        g->bn = 0;
        int d = (((0 - g->bph) + 32768) & 0xFFFF) - 32768;
        g->bph = (g->bph + (d >> 1)) & 0xFFFF;
        g->benv = down ? 255 : 192;
    } else g->benv -= (g->benv >> 3) + (g->benv ? 1 : 0);
    if (period) g->bint = period;                               // (the brain's interval from every beat: host_gp)
    g->bph = (g->bph + (65536 << 8) / g->bint) & 0xFFFF;
    return (g->benv << 8) | (g->bph >> 8);
}

// P9: the phase through the bar (0 .. 255 a bar) -- host_gp.Director.bar_clock (after beat_clock: its phase)
static int bar_clock(gpd_t *g, int beat, int down) {
    if (down) {
        if (g->bk + 1 >= 2 && g->bk + 1 <= 8) g->blen = g->bk + 1;
        g->bk = 0;
    } else if (beat) g->bk = g->bk + 1 < g->blen ? g->bk + 1 : 0;
    return (((g->bk << 16) + g->bph) / g->blen) >> 8;
}

// P10: the level's short average against its long one (128 steady; host_gp.Director.tension)
static int tension(gpd_t *g, const int *src) {
    int lv = (src ? src[9] : 0) << 8;
    g->tS += (lv - g->tS) >> 4;
    g->tL += (lv - g->tL) >> 9;
    int d = g->tS - g->tL, ad = d < 0 ? -d : d;
    int t = (ad << 7) / (g->tL > 256 ? g->tL : 256);
    int v = d >= 0 ? 128 + t : 128 - t;
    return v < 0 ? 0 : v > 255 ? 255 : v;
}

static int fam_distinct(int fam) {                            // (more than one program in the family)
    for (int i = 1; i < GP_FAMN[fam]; i++) if (GP_FAM[fam][i] != GP_FAM[fam][0]) return 1;
    return 0;
}

static int g_quiet;                                           // (this frame: silence, no music-only programs)
static int g_energy, g_cur;                                   // (this frame's energy; the side's program now: calm-only ones)
static int g_rows_ok;                                         // (feedback on or reduced flash: the engine's rows work)
static int g_other;                                           // (the other side's program: two column-list writers never pair)
static int g_side;                                            // (0 rows, 1 columns: which side is being chosen)
static int pair_ok(int r, int c) {                             // (host_gp.pair_ok: and the two in the program memory)
    return !(GP_CLW[r] && GP_CLW[c]) && !(GP_SOLO[r] && c != GP_COLS_PLAIN) && !(GP_NOPAIR[r] >> (c - GP_COLS_PLAIN) & 1)
           && GP_MOD[r].n + GP_MOD[c].n + 1 <= 768;
}
static int fam_pair(int fam, int i) { int p = GP_FAM[fam][i]; return g_side ? pair_ok(g_other, p) : pair_ok(p, g_other); }
static int fam_calm(int p) { return !GP_CALM_ONLY[p] || g_energy < (p == g_cur ? GP_CALM_KEEP : GP_CALM_E); }
static int fam_ok(int fam, int i) { return (!g_quiet || !GP_MUSIC_ONLY[GP_FAM[fam][i]]) && fam_calm(GP_FAM[fam][i]) && fam_pair(fam, i); }
// the family's choice now (host_gp): those allowed (no music-only in silence, a pair that can run); else those
// that can pair; else the side's plain program alone (level 3)
static int fam_level(int fam) {
    int a = 0, b = 0;
    for (int i = 0; i < GP_FAMN[fam]; i++) { a += fam_ok(fam, i); b += fam_pair(fam, i); }
    return a ? 1 : b ? 2 : 3;
}
static int fam_in(int fam, int i, int lv) { return lv == 1 ? fam_ok(fam, i) : fam_pair(fam, i); }
static int fam_n(int fam) {                                   // (how many to choose from)
    int lv = fam_level(fam), n = 0;
    if (lv == 3) return 1;
    for (int i = 0; i < GP_FAMN[fam]; i++) n += fam_in(fam, i, lv);
    return n;
}
static int in_family(int fam, int prog) {
    for (int i = 0; i < GP_FAMN[fam]; i++) if (GP_FAM[fam][i] == prog) return 1;
    return 0;
}
static int in_allowed(int fam, int prog) {                    // (one of the family's choice now)
    int lv = fam_level(fam);
    if (lv == 3) return prog == (g_side ? GP_COLS_PLAIN : GP_ROWS_PLAIN);
    for (int i = 0; i < GP_FAMN[fam]; i++) if (GP_FAM[fam][i] == prog && fam_in(fam, i, lv)) return 1;
    return 0;
}

static int mw(const int *src, int k) { int v = 2 * (src ? src[k] : 0); return v < 0 ? 0 : v > 255 ? 255 : v; }

int gpd_rows_on(const gpd_t *g) { return g->loaded && g->rows != GP_ROWS_PLAIN; }

void gpd_frame(gpd_t *g, gpd_write_fn wr, const uint16_t *shadow, const uint16_t *board, const uint8_t *known, int safe, int beat,
               const int *src, int down, int phrase, int energy, int quiet, int period) {
    g_sh = shadow; g_bd = board; g_kn = known;
    int mode = fv(GF_DR_MODE), kind = fv(GF_DR_KIND);
    static const uint8_t RT[4] = {GO_ROWS_PLAIN, GO_WATER, GO_FLOOR, GO_DRUM};
    int want[2];
    g_quiet = quiet;
    g_energy = energy;
    g_rows_ok = (shadow[0x0B] & 1) || safe;   // (else rows_plain only: host_gp); drift's value, not the board's (brain.c holds it on)
    want[0] = (mode == 3 && kind) ? GO_TILES : RT[mode];
    want[1] = fv(GF_MIRROR) ? GO_MIRROR : GO_COLS_PLAIN;
    int reload = !g->loaded;
    if (g->loaded && g->cols == GP_MIRROR && want[1] == GO_MIRROR && fv(GF_MIRROR) != g->mside)
        g->redraw_c = 1;                                         // (the mirror's side changed: glide it out and in)
    if (phrase && g->amt[0] == 256 && fam_distinct(want[0]) && in_family(want[0], g->rows) && pick(g, 4) == 0)
        g->redraw = 1;                                           // (a phrase: now and then another of the family)
    if (phrase && g->amt[1] == 256 && fam_distinct(want[1]) && in_family(want[1], g->cols) && pick(g, 4) == 0)
        g->redraw_c = 1;                                         // (the columns too, on their own draw)
    for (int s = 0; s < 2; s++) {
        int cur = s ? g->cols : g->rows;
        g_other = s ? g->rows : g->cols;
        g_side = s;
        g_cur = cur;
        int rows_only_plain = (s == 0 && !g_rows_ok);
        if ((rows_only_plain ? cur != GP_ROWS_PLAIN : !in_allowed(want[s], cur)) || (s ? g->redraw_c : g->redraw)) {
            if (g->amt[s] > 0) g->amt[s] = (int16_t)(g->amt[s] > GLIDE ? g->amt[s] - GLIDE : 0);   // glide out first
            else {
                int fa = want[s], n = fam_n(fa), lv = fam_level(fa), name = 0;
                if (rows_only_plain) { pick(g, 1); name = GP_ROWS_PLAIN; }
                else if (lv == 3) { pick(g, 1); name = s ? GP_COLS_PLAIN : GP_ROWS_PLAIN; }
                else {
                    int k = (int)pick(g, (uint32_t)n);
                    for (int i = 0; i < GP_FAMN[fa]; i++)
                        if (fam_in(fa, i, lv)) { if (k-- == 0) { name = GP_FAM[fa][i]; break; } }
                }
                const gp_mod_t *M = &GP_MOD[name];
                g->nwalk[s] = M->nwalk;
                for (int k = 0; k < M->nwalk; k++) {                 // walked parameters: a random start
                    gpd_walk_t *w = &g->walk[s][k];
                    const int16_t *K = GPK[M->k + k];
                    w->n = K[0]; w->lo = K[1]; w->hi = K[2]; w->step = K[3];
                    w->v = w->t = (int16_t)(w->lo + (int)pick(g, (uint32_t)(w->hi - w->lo + 1)));
                }
                if (s) { g->cols = (uint8_t)name; g->redraw_c = 0; } else { g->rows = (uint8_t)name; g->redraw = 0; }
                reload = 1;
                g->switches++;
            }
        } else if (g->amt[s] < 256) g->amt[s] = (int16_t)(g->amt[s] + GLIDE > 256 ? 256 : g->amt[s] + GLIDE);   // glide in
    }
    // the walks: random targets, step by step; busy music walks them faster, up to twice the pace (host_gp)
    int kick = mw(src, 25), hats = mw(src, 27);
    int hc = src ? src[28] : 0;                                   // a chord change: every walk heads somewhere new
    if (g->hc_rest) g->hc_rest--;
    if (hc > 64 && !g->hc_hi && !g->hc_rest) {                    // (host_gp.HC_ON)
        g->hc_rest = 60;
        for (int s = 0; s < 2; s++)
            for (int k = 0; k < g->nwalk[s]; k++) {
                gpd_walk_t *w = &g->walk[s][k];
                if (w->step) w->t = (int16_t)(w->lo + (int)pick(g, (uint32_t)(w->hi - w->lo + 1)));
            }
    }
    g->hc_hi = hc > 64;
    g->od += ((kick > hats ? kick : hats) - g->od) >> 4;
    g->wacc += g->od;
    int reps = 1 + (g->wacc >> 8);
    g->wacc &= 255;
    for (int r = 0; r < reps; r++)
        for (int s = 0; s < 2; s++)
            for (int k = 0; k < g->nwalk[s]; k++) {
                gpd_walk_t *w = &g->walk[s][k];
                if (!w->step) continue;
                if (w->v == w->t) w->t = (int16_t)(w->lo + (int)pick(g, (uint32_t)(w->hi - w->lo + 1)));
                else { int d = w->t - w->v; w->v = (int16_t)(w->v + (d > w->step ? w->step : d < -w->step ? -w->step : d)); }
            }
    int32_t p[32]; uint32_t have = 0;
    for (int s = 0; s < 2; s++)
        for (int k = 0; k < g->nwalk[s]; k++) { p[g->walk[s][k].n] = g->walk[s][k].v; have |= 1u << g->walk[s][k].n; }
    params(g, g->rows, safe, p, &have);
    params(g, g->cols, safe, p, &have);
    if (g->cols == GP_MIRROR) {                                  // the mirror's settings glide (host_gp MIRROR_GLIDE)
        static const uint8_t MG[10] = {16, 17, 18, 19, 20, 21, 23, 25, 26, 27};
        if (reload) g->mside = (uint8_t)p[24];
        else p[24] = g->mside;                                   // (the side held until it glides out)
        for (int i = 0; i < 10; i++) {
            int k = MG[i], d = p[k] - g->mg[k], st = ((d < 0 ? -d : d) + 15) >> 4;
            g->mg[k] = reload ? p[k] : g->mg[k] + (d < 0 ? -st : st);
            p[k] = g->mg[k];
        }
    }
    p[13] = beat_clock(g, beat, down, period); have |= 1u << 13;
    p[10] = tension(g, src); have |= 1u << 10;
    p[9] = bar_clock(g, beat, down); have |= 1u << 9;
    p[12] = (mw(src, 10) << 8) | mw(src, 12); p[11] = (mw(src, 25) << 8) | mw(src, 27); have |= (1u << 12) | (1u << 11);   // the music
    p[8] = (mw(src, 26) << 8) | mw(src, 21); have |= 1u << 8;     // snare onsets / timbre (host_gp)
    g->esc += ((160 << 8) + energy * 96 - g->esc) >> 5;          // the energy axis: 62 % calm .. 100 % intense (host_gp)
    {   // (not the mirrored / projected programs: a part amount folds and stretches them -- host_gp FULL_AMOUNT)
        int fr = g->rows == GP_FLOOR || g->rows == GP_KALEIDO || g->rows == GP_RADIAL || g->rows == GP_PRISM || g->rows == GP_GLASS;
        int fc = g->cols == GP_VGLASS;
        p[15] = g->amt[0] * (fr ? 256 : g->esc >> 8) >> 8; p[31] = g->amt[1] * (fc ? 256 : g->esc >> 8) >> 8;
        have |= (1u << 15) | (1u << 31);
    }
    uint16_t pv[32];
    for (int n = 0; n < 32; n++) pv[n] = (uint16_t)p[n];
    if (reload) {
        load(g, wr, pv, have);
        g->loaded = 1;
        for (int n = 0; n < 32; n++) g->sent[n] = pv[n];
        g->sent_known = have;
        return;
    }
    uint32_t ch = 0;
    for (int n = 0; n < 32; n++)
        if ((have >> n & 1) && !((g->sent_known >> n & 1) && g->sent[n] == pv[n])) ch |= 1u << n;
    if (ch) {
        put_params(wr, pv, ch);
        for (int n = 0; n < 32; n++) if (ch >> n & 1) g->sent[n] = pv[n];
        g->sent_known |= ch;
    }
}
