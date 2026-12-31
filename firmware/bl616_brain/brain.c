// The per-frame "brain": drift, modulation, the activity governor, the curator and the music couplings (see brain.h).
// See the wiki page Brain.
#include "brain.h"
#include "brain_tables.h"
#include "nv_mode.h"
_Static_assert(N_ENT <= BRAIN_MAXENT, "drift table larger than BRAIN_MAXENT (brain.h)");
#include "music.h"
#include <stdlib.h>
#include <string.h>

enum { R_RESEED = 1, R_DRIFT = 61, R_GOV = 6, R_GOV_LO = 7, R_GOV_HI = 8, R_GOV_RATE = 9,
       R_LOR = 24, R_LFO1 = 25, R_LFO2 = 26, R_AUDIO = 57, R_SAFE = 68, R_TRU = 23, R_TURB2 = 74, R_ATTR_AB = 79, R_ATTR_CD = 80, R_ATTR_M = 85,
       NREGS_FPGA = 96, R_OSC = 77, R_CAF = 86, R_CAG = 87, R_FORM = 89, ATTR_A = 56 /* drift table: attr_a..d */, R_PQ_HEAD = 0xA0, R_PQ_DATA = 0xA1 };
// external control (tools/panel_fields.py; unused in this release): hold after the last touch, queue entries per
// frame, macros
#define HOLD (20 * 30)
#define PANEL_MAX 16
enum { M_NEXT_LOOK = 0x60, M_FREEZE = 0x61, M_LIKE = 0x62, M_SKIP = 0x63 };
#define LOUD_OFF 24                   // drift one step faster while the tone pulls up this far
#define LMAX 2048
#define RHO  57344

// modulation targets: register, shift, width, kind (w wrap/slew, s signed clamp, u unsigned clamp,
// n noise), route shift, lo, hi
typedef struct { uint8_t reg, sh, wd; char kind; uint8_t rsh; uint8_t lo, hi; } target_t;
static const target_t TGT[19] = {
    {0x11, 0, 8, 'w', 0, 0, 255}, {0x10, 0, 8, 'w', 0, 0, 255}, {0x14, 0, 8, 'w', 0, 0, 255},
    {0x15, 0, 8, 'w', 0, 0, 255}, {0x16, 0, 8, 'w', 0, 0, 255}, {0x05, 0, 16, 'n', 0, 0, 0},
    {0x03, 0, 6, 'u', 5, 1, 48},  {0x02, 0, 5, 'u', 4, 2, 16},
    {0x0E, 0, 8, 's', 0, 0, 0}, {0x0F, 0, 8, 's', 0, 0, 0}, {27, 0, 8, 's', 0, 0, 0}, {28, 0, 8, 's', 0, 0, 0},
    {30, 0, 8, 's', 0, 0, 0}, {31, 0, 8, 's', 0, 0, 0},
    {62, 0, 8, 'u', 2, 0, 255}, {83, 0, 8, 'u', 0, 0, 255}, {69, 0, 8, 'u', 0, 0, 255},
    {73, 0, 8, 'u', 0, 0, 255}, {74, 8, 8, 's', 0, 0, 0}};

// Lockstep guard: the lowest cyclic threshold that doesn't lock every
// cell into advancing each generation (frozen static, whole-screen colour flashing), by shape, radius 1..3,
// states 2..16
static const uint8_t CA_TMIN[4][3][15] = {
    {{3, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1}, {5, 4, 3, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1},
     {9, 6, 5, 4, 3, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2}},
    {{4, 3, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1}, {9, 6, 5, 3, 3, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2},
     {18, 12, 9, 7, 6, 5, 4, 4, 3, 3, 3, 3, 3, 3, 2}},
    {{3, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1}, {4, 3, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1},
     {6, 4, 3, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1}},
    {{4, 3, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1}, {8, 5, 4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1},
     {13, 9, 7, 5, 4, 4, 3, 3, 3, 3, 2, 2, 2, 2, 2}}};

static int ca_tmin(uint16_t r58, int states) {
    int rad = r58 & 3, n = states < 2 ? 2 : states > 16 ? 16 : states;
    return CA_TMIN[(r58 >> 2) & 3][(rad ? rad : 1) - 1][n - 2];
}
static const uint8_t ROUTE_REG[19] = {32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 66, 67, 72, 75, 76};
#define NSTATUS 13
// marker, generation, activity (2 words), audio, structure, brightness, tempo, external-control queue head
static const uint8_t STATUS[NSTATUS] = {0x80, 0x81, 0x82, 0x83, 0x92, 0x93, 0x94, 0x95, 0x97, 0x98, 0x99, 0xA0, 0x9D};   // (+ attractor points drawn)
enum { AB_MAX = 768 };   // the attractor light's boost for points not drawn: at most 3x

static int s8(int v) { v &= 0xFF; return (v & 0x80) ? v - 256 : v; }
static void mc_reset(brain_t *b);
static int sat8(int v) { return v > 127 ? 127 : v < -128 ? -128 : v; }
static int clampi(int v, int lo, int hi) { return v < lo ? lo : v > hi ? hi : v; }
static int tri8(uint16_t p) {
    int t = (p & 0x8000) ? (~(p >> 7)) & 0xFF : (p >> 7) & 0xFF;
    return s8(t ^ 0x80);
}
static uint32_t xrand(brain_t *b) {            // xorshift32
    uint32_t x = b->rng;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    return b->rng = x;
}
static int randint(brain_t *b, int lo, int hi) { return lo + (int)(xrand(b) % (uint32_t)(hi - lo + 1)); }

static void sh_write(brain_t *b, uint8_t a, uint16_t v) {     // drift: a held register stays as set by hand
    if (b->held[a]) return;
    if (b->shadow[a] != v) { b->shadow[a] = v; b->dirty[a] = 1; }
}
static void sh_set(brain_t *b, uint8_t a, uint16_t v, int hold) {   // by hand
    if (b->shadow[a] != v) { b->shadow[a] = v; b->dirty[a] = 1; }
    if (hold && b->held[a] < hold) b->held[a] = (uint16_t)hold;
}
static int is_target_or_route(uint8_t a) {
    for (int i = 0; i < 19; i++) if (TGT[i].reg == a || ROUTE_REG[i] == a) return 1;
    return a == R_DRIFT || a == R_GOV || a == R_ATTR_AB || a == R_ATTR_CD || a == R_ATTR_M;
}
static void board_write(brain_t *b, uint8_t a, uint16_t v) {
    if (b->board_known[a] && b->board[a] == v) return;
    b->io.write(a, v);
    b->board[a] = v; b->board_known[a] = 1;
    b->writes++;
}

// ------------------------------------------------------------------ drift
static int ent_field(const drift_ent_t *e, uint16_t cur) {
    int raw = (cur >> e->sh) & ((1 << e->wd) - 1);
    return (e->sgn && (raw >> (e->wd - 1)) & 1) ? raw - (1 << e->wd) : raw;   // (signed: any width)
}
static int group_on(uint16_t cfg, int g) {
    static const uint8_t bit[6] = {1, 2, 3, 4, 5, 11};
    return (cfg >> bit[g]) & 1;
}
// ------------------------------------------------------------------ energy
enum { P_QUIET = 60 /* silence: no portrait */, QUIET_S = 60, E_QUIET = 128, E_HOLD_MIN = 180, E_HOLD_MAX = 480, E_START = 160, R_DIVR = 0x04, E_FILTER = 50, E_TURB = 47, E_TURB_SCALE = 48 };
static const uint8_t E_TOWARD0[] = {2, 8, 9, 10, 11, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 46, 49, 51, 52,
                                    53, 62, 73, 80};
static uint32_t en_rand(brain_t *b) {
    uint32_t x = b->en_rng;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    return b->en_rng = x;
}
static void sh_write(brain_t *b, uint8_t a, uint16_t v);
static void en_apply(brain_t *b) {
    int e = b->en_eff;
    b->en_calm = e < 128 ? (128 - e) * 2 : 0;
    int div = e >= 128 ? 0 : e >= 96 ? 1 : e >= 64 ? 3 : e >= 32 ? 7 : 15;
    b->en_jscale = e >= 128 ? 1 : 2;             // (calm: scene changes at most halved)
    b->en_spd = e >= 128 ? 0 : e >= 64 ? 1 : 2;
    b->en_gov_f = 2 * e < 256 ? 2 * e : 256;
    b->cur_q_dull = 10 - (e < 128 ? (128 - e) / 32 : 0);
    b->nov_kicks_ok = e >= 64;
    uint16_t cur = b->shadow[R_DIVR];                       // (sh_write keeps a register held by hand)
    uint16_t nw = (uint16_t)((cur & ~0x1FF) | 0x100 | div);
    if (nw != cur) sh_write(b, R_DIVR, nw);
}
static void en_second(brain_t *b) {
    if (b->en_on) {
        if (--b->en_hold <= 0) {
            b->en_tgt = (int)(en_rand(b) & 0xFF);
            b->en_hold = E_HOLD_MIN + (int)(en_rand(b) % (uint32_t)(E_HOLD_MAX - E_HOLD_MIN + 1));
            b->en_targets++;
        }
        int t = b->tone.quiet >= QUIET_S && b->en_tgt < E_QUIET ? E_QUIET : b->en_tgt;   // no music: no calm chapters
        b->en_e += (t > b->en_e) - (t < b->en_e);
        int f = b->en_e + b->tone.off;                       // + the music's tone (tone.c)
        b->en_eff = f < 0 ? 0 : f < 255 ? f : 255;
    } else b->en_eff = 255;
    en_apply(b);
}
static void en_frame(brain_t *b) {
    if (++b->en_fcnt < 30) return;
    b->en_fcnt = 0;
    en_second(b);
}
// a walker's random target for drift entry i, pulled toward calm
static int en_bias(brain_t *b, int i, const drift_ent_t *e, int tgt) {
    int c = b->en_calm;
    if (!c) return tgt;
    int t0 = i == E_TURB_SCALE;
    for (unsigned k = 0; k < sizeof E_TOWARD0; k++) if (E_TOWARD0[k] == i) t0 = 1;
    if (t0) {
        int base = (e->lo <= 0 && 0 <= e->hi) ? 0 : e->lo, d = tgt - base;
        int m = ((d < 0 ? -d : d) * (256 - c)) >> 8;
        return base + (d >= 0 ? m : -m);
    }
    if (i == E_FILTER) {
        if ((int)(en_rand(b) & 0xFF) < c && tgt < 0) return -tgt < e->hi ? -tgt : e->hi;   // the blur side (+)
        return tgt;
    }
    if (i == E_TURB) {
        if ((int)(en_rand(b) & 0xFF) < c) return tgt > e->hi / 4 ? tgt : e->hi / 4;      // on
        return tgt;
    }
    return tgt;
}
// the mix blend (fb_mode 0) with a short decay runs flat: while mix is on, fb_decay is kept at MIX_DECAY
// or more (as tools/host_drift.py)
enum { DECAY_ENT = 7, MIX_DECAY = 180, MIX_LIFT = 70 };
static void walk(brain_t *b, int w, uint16_t cfg) {
    int mix = !((b->shadow[0x0B] >> 1) & 7);
    if (!b->walker_act[w]) {
        int dv = b->shadow[13] & 0xFF, dw = 0;
        for (int k = 0; k < 4; k++) if (b->walker_act[k] && b->walker_idx[k] == DECAY_ENT) dw = 1;
        if (mix && dv < MIX_DECAY && !b->goal_act[DECAY_ENT] && !dw) { b->goal_act[DECAY_ENT] = 1; b->goal_tgt[DECAY_ENT] = dv + MIX_LIFT; }
        for (int g = 0; g < N_ENT; g++) {               // the curator's goals first, in index order
            if (!b->goal_act[g] || !group_on(cfg, ENT[g].grp) || b->held[ENT[g].reg]) continue;
            int taken = 0;
            for (int k = 0; k < 4; k++) if (b->walker_act[k] && b->walker_idx[k] == g) taken = 1;
            if (taken) continue;
            b->walker_idx[w] = g; b->walker_tgt[w] = b->goal_tgt[g]; b->walker_act[w] = 1; b->goal_act[g] = 0;
            return;
        }
        int cand = randint(b, 0, N_ENT - 1);
        const drift_ent_t *e = &ENT[cand];
        if (!group_on(cfg, e->grp)) return;
        for (int k = 0; k < 4; k++) if (b->walker_act[k] && b->walker_idx[k] == cand) return;
        if (b->held[e->reg]) return;
        // an attractor parameter: mostly a whole set that draws well (the search's library, for the
        // current family); the other three parameters become goals, walked next
        if (b->drift_on && cand >= ATTR_A && cand <= ATTR_A + 3) {
            int f = as_lib_of(b->shadow[R_FORM], b->shadow[R_ATTR_M] & 0x10), n = b->attr.nlib[f];
            if (n && xrand(b) % 4) {
                const as_entry_t *p = &b->attr.lib[f][xrand(b) % (uint32_t)n];
                for (int j = 0; j < 4; j++)
                    if (ATTR_A + j != cand) { b->goal_act[ATTR_A + j] = 1; b->goal_tgt[ATTR_A + j] = p->p[j]; }
                b->walker_idx[w] = cand; b->walker_tgt[w] = p->p[cand - ATTR_A]; b->walker_act[w] = 1;
                return;
            }
        }
        b->walker_idx[w] = cand; b->walker_tgt[w] = en_bias(b, cand, e, randint(b, e->lo, e->hi)); b->walker_act[w] = 1;
        return;
    }
    if (mix && b->walker_idx[w] == DECAY_ENT && b->walker_tgt[w] < MIX_DECAY) b->walker_tgt[w] += MIX_LIFT;
    const drift_ent_t *e = &ENT[b->walker_idx[w]];
    uint16_t cur = b->shadow[e->reg];
    int val = ent_field(e, cur), tgt = b->walker_tgt[w];
    if (val == tgt || !group_on(cfg, e->grp) || (e->z && val == 0 && tgt < 0) || b->held[e->reg]) { b->walker_act[w] = 0; return; }
    int st = e->step;
    int nv = (tgt - val > st) ? val + st : (tgt - val < -st) ? val - st : tgt;
    if (e->z && nv < 0) nv = 0;
    uint16_t mask = (uint16_t)((1u << e->wd) - 1);
    sh_write(b, e->reg, (uint16_t)((cur & ~(mask << e->sh)) | ((nv & mask) << e->sh)));
}
static uint8_t mreg(int i) { return i < 5 ? 0x20 + i : i < 11 ? 0x23 + i : i < 13 ? 55 + i : 62 + i; }
static void jump(brain_t *b, uint16_t cfg);              // (novelty's choice among jump_raw candidates, below)
static void jump_kind(brain_t *b, uint16_t cfg, int jk);
static void jump_raw(brain_t *b, uint16_t cfg) { jump_kind(b, cfg, (int)(xrand(b) & 7)); }
static void jump_kind(brain_t *b, uint16_t cfg, int jk) {      // (tools/host_drift.py _jump(jk))
    uint32_t jv = xrand(b) & 0xFFFF;
#define BIT(lo, n) ((int)((jv >> (lo)) & ((1u << (n)) - 1)))
    static const int8_t grp_of[8] = {4, 5, 1, 0, 2, 3, 5, 2};
    if (!group_on(cfg, grp_of[jk])) return;
    if (jk == 0) {                              // a rule: cyclic or generations (cyclic_ca.v family 1)
        int shape, radius, states, thr;
        if (b->drift_on && b->ca.nlib && xrand(b) % 4 == 0) {   // a quarter of the time a discovered rule (ca_search.c)
            const int *r = b->ca.lib[xrand(b) % (uint32_t)b->ca.nlib].r;
            shape = r[1]; radius = r[2]; states = r[3]; thr = r[4];
            if (r[0] == 0) sh_write(b, R_CAF, (uint16_t)(b->shadow[R_CAF] & ~0x40));
            else {
                sh_write(b, R_CAF, (uint16_t)(0x40 | r[5]));
                sh_write(b, R_CAG, (uint16_t)((r[7] << 8) | r[6]));
            }
            sh_write(b, 58, (uint16_t)((b->shadow[58] & 0xFFF0) | (shape << 2) | radius));
            sh_write(b, 0x02, (uint16_t)states);
            sh_write(b, 0x03, (uint16_t)thr);
            return;
        }
        int k = randint(b, 0, N_RULE + (b->gen_ok ? N_GRULE : 0) - 1);
        if (k < N_RULE) {
            const rule_t *r = &RULE[k];
            shape = r->shape; radius = r->radius; states = r->states; thr = r->thr;
            sh_write(b, R_CAF, (uint16_t)(b->shadow[R_CAF] & ~0x40));
        } else {
            const grule_t *g = &GRULE[k - N_RULE];
            shape = g->shape; radius = g->radius; states = g->states; thr = g->thr;
            sh_write(b, R_CAF, (uint16_t)(0x40 | g->bhi));
            sh_write(b, R_CAG, (uint16_t)((g->shi << 8) | g->slo));
        }
        sh_write(b, 58, (uint16_t)((b->shadow[58] & 0xFFF0) | (shape << 2) | radius));
        sh_write(b, 0x02, (uint16_t)states);
        sh_write(b, 0x03, (uint16_t)thr);
        return;
    }
    uint8_t reg;
    switch (jk) {
        case 1: reg = BIT(15, 1) ? 83 : 69; break;
        case 2: reg = 0x0B; break;
        case 3: reg = 0x13; break;
        case 4: reg = 52; break;
        case 6: reg = BIT(15, 1) ? 84 : 71; break;
        case 7: reg = 64; break;
        default: { int i = BIT(0, 4); reg = mreg(i > 14 ? i - 8 : i); }
    }
    uint16_t cur = b->shadow[reg], nw;
    switch (jk) {
        case 1:
            if (BIT(15, 1)) nw = BIT(12, 1) ? (uint16_t)((cur & 0x3CFF) | (BIT(8, 2) << 14) | (BIT(6, 2) << 8))
                                           : (uint16_t)(cur ^ (1u << (10 + BIT(2, 2))));
            else nw = BIT(12, 1) ? (uint16_t)((cur & 0xFCFF) | (BIT(4, 2) << 8))            // (band; [14] / [11:10]
                                 : (uint16_t)(cur ^ (1u << (BIT(2, 2) == 2 ? 15 : 12 + BIT(2, 2))));   // are unused)
            break;
        case 2: { int m = BIT(0, 2); nw = (uint16_t)((cur & 0xFFF0) | ((m >= 2 ? m + 2 : m) << 1) | (BIT(5, 3) ? 1 : 0)); break; }   /* modes 0 1 4 5 */
        case 6:
            if (BIT(15, 1)) {
                int x = BIT(14, 1) ? ((BIT(8, 6) << 2) | BIT(0, 2)) : 0, c3 = BIT(0, 3), px = BIT(3, 3);
                if (px > 4) px -= 4;                            // (pixel blocks 32 px at most: wider ones look like broken lines)
                nw = (uint16_t)((x << 8) | (BIT(6, 2) << 6) | (px << 3) | (c3 > 5 ? 0 : c3));
            } else {
                int d = BIT(3, 3), a = BIT(0, 3);
                nw = (uint16_t)((cur & 0xFF00) | (BIT(6, 2) << 6) | ((d > 5 ? 0 : d) << 3) | (a > 4 ? 0 : a));
            }
            break;
        case 7: nw = BIT(8, 1) ? (uint16_t)(cur ^ 0x0004) : (uint16_t)((cur & 0xFFFC) | BIT(9, 2)); break;
        case 3: { int f = BIT(0, 2) ? BIT(0, 2) : 1, s = BIT(4, 2), sh = s == 0 ? 0 : s == 1 ? 4 : 8;
                  nw = (uint16_t)((cur & ~(0xF << sh)) | (f << sh)); break; }
        case 4:
            if (BIT(11, 1)) { int s = BIT(12, 2); nw = (uint16_t)((cur & 0xFCFF) | ((s == 3 ? 0 : s) << 8)); }
            else { int k = BIT(8, 3); nw = (uint16_t)(cur ^ (1u << (k == 3 ? 0 : k))); }
            break;
        default: { int i = BIT(8, 4); i = i > 14 ? i - 8 : i; if (i >= N_MSRC) i = N_MSRC - 1;
                   if (b->io.samples && BIT(12, 1)) nw = (uint16_t)((cur & 0xFFE0) | (21 + BIT(4, 3)));   // spectral sources
                   else if (BIT(13, 1) && BIT(14, 1)) nw = (uint16_t)((cur & 0xFFE0) | (29 + BIT(4, 2) % 3));   // coupled oscillators
                   else nw = (uint16_t)((cur & 0xFFE0) | MSRC[i]);
                   // motion follows the beat phase, not a level envelope (tools/host_drift.py MOTION_ROUTES / FAST_ENV)
                   if (reg >= 40 && reg <= 45) {
                       int s = nw & 0x1F;
                       if ((s >= 9 && s <= 13) || s == 20 || (s >= 25 && s <= 27)) nw = (uint16_t)((nw & 0xFFE0) | (16 + BIT(15, 1)));
                   } }
    }
#undef BIT
    sh_write(b, reg, nw);
}
// portrait steered by the music's tone: {low-pass, manual} per level, boundaries
static const uint8_t P_STEER[4][2] = {{3, 0}, {1, 0}, {1, 1}, {0, 0}};
static const int P_T[3] = {16, 28, 40};               // on 64 - tonality
enum { P_HYS = 3, R_ATTR_L = 65, P_NZ = 97, P_NZH = 8, P_BEAT = 100 };   // (hysteresis, noisiness window, beat flash)
enum { BAR_WAIT = 150, PHRASE_WAIT = 450, BAR_STABLE = 16 };   // bars and phrases (as tools/host_drift.py)
enum { BEAT_STEADY = 4 };   // evenly spaced beats in a row before a beat moves anything
enum { GP_QUIET = 10 };   // silence (s) before the geometry drops its music-only programs
enum { GL_MIN = 180, GL_MAX = 480, GL_ODDS = 4 };   // glitch seasons
#if defined(NV_LCD) || defined(NV_HD720)
enum { LCD_LAG = 3 };   // (hops, 30 ms: the LCD and 720p paths show each frame one frame later -- src/lcd_out.v, hd_out.v)
#else
enum { LCD_LAG = 0 };
#endif
enum { BEAT_WAIT = 30, BEAT_LOCK = 8, TR_PULSE = 4, BEAT_LEAD = 13 + LCD_LAG };   // frames a jump may wait for its beat (1 s); lock that counts; beat reported this many
                                                                                   // hops early (130 ms on HDMI: pipeline + display latency)
static void drift_tick(brain_t *b) {
    uint16_t cfg = (uint16_t)(b->drift_cfg | 0x003E | 0x0800);
    int speed = (cfg >> 8) & 7, jumps = (cfg >> 12) & 15, music = (cfg >> 7) & 1;
    if (music && b->loud && speed != 7) speed++;              // twice the speed when loud
    int period = 1 << (7 - speed + b->en_spd);
    b->jcnt = (b->jcnt + 1) & 1023;                         // (10 bits, counting while jumps are off too)
    if (music && b->last_sections >= 0 && b->sections != b->last_sections && b->jsec + b->jtim < 2) b->jsec++;   // section change
    b->last_sections = b->sections;
    if (jumps && b->jcnt >= jumps * 64) { b->jcnt = 0; if (++b->en_jskip >= b->en_jscale) { b->en_jskip = 0; if (b->jsec + b->jtim < 2) b->jtim++; } }
    if (b->jsec || b->jtim) {
        int fire;
        if (b->bar_ok) {                                    // a section's jump on a downbeat, a timer's on a phrase start
            int lim = b->jsec ? BAR_WAIT : PHRASE_WAIT, ok = b->jsec ? b->down_now : b->phrase_now;
            fire = ok || (b->jwait >= lim && b->beat_now) || b->jwait >= lim + BEAT_WAIT;
        } else fire = b->beat_now || !b->beat_ok || b->jwait >= BEAT_WAIT;   // on the beat (or at once without one)
        if (fire) {
            b->jstats[b->phrase_now ? 1 : b->down_now ? 0 : b->beat_now ? 2 : 3]++;
            if (b->jsec) b->jsec--; else b->jtim--;
            b->jwait = 0; jump(b, cfg);
        } else b->jwait++;
    }
    if (++b->fcnt >= period) { b->fcnt = 0; for (int w = 0; w < 4; w++) walk(b, w, cfg); }
}

// ------------------------------------------------------------------ curator
#define Q_DULL 10
#define Q_GOOD 15
enum { DULL_S = 10, GOOD_S = 6, COOL_S = 20, COOL_RET = 40, STORE_GAP = 30, FAIL_S = 60, STAGGER = 15, FPS = 30 };
enum { Q_FLAT = 0, FLAT_S = 5 };                        // blank (raw contrast 0): intervene at once
// registers drift's jumps change (restored whole); from index 13 on, modulation routes
static const uint8_t CUR_DISC[] = {58, 86, 87, 0x02, 0x03, 83, 69, 0x0B, 0x13, 52, 84, 71, 64,
    0x20, 0x21, 0x22, 0x23, 0x24, 0x28, 0x29, 0x2A, 0x2B, 0x2C, 0x2D, 66, 67, 75, 76};
#define N_DISC ((int)sizeof CUR_DISC)
// ------------------------------------------------------------------ novelty
enum { NOV_K = 3, NOV_N = 16, NOV_GAP = 20, STUCK_S = 60, STUCK_D = 3, NOV_COOL = 30 };
static void nov_key(const brain_t *b, uint16_t *k) {      // discrete settings; modulation routes by source only
    for (int i = 0; i < N_DISC; i++) k[i] = (uint16_t)(b->shadow[CUR_DISC[i]] & (i >= 13 ? 0x1F : 0xFFFF));
}
static int nov_score(const brain_t *b) {
    uint16_t k[N_DISC];
    nov_key(b, k);
    int best = -1;
    for (int e = 0; e < b->nov_n; e++) {
        int s = 0;
        for (int i = 0; i < N_DISC; i++) if (k[i] != b->nov_arch[e][i]) s++;
        if (best < 0 || s < best) best = s;
    }
    return best < 0 ? 0 : best;
}
// static counts as dull: the quality fades to 0 as the roughness rises to NOISE_HI
#ifndef BRAIN_STRUCT_K8
#define BRAIN_STRUCT_K8 0          // quality from min(contrast, K8/8 x block structure) (0: contrast alone)
#endif
enum { NOISE_HI = 120, NOISE_W = 12, TRU_ROUGH = 100, STRUCT_K8 = BRAIN_STRUCT_K8 };
static int quality(int contrast, int rough) { return contrast * clampi(NOISE_HI - rough, 0, NOISE_W) / NOISE_W; }
// the learned map
enum { LRN_T = 1024, LRN_RATE = 4, GM_RATE = 8, LRN_MIN = 8, LRN_FADE = 64, LRN_SETTLE = 5, Q_MAX = 24, LRN_VETO = 4 * 16 };
static int lrn_idx(int i, uint16_t v) { return (int)(((uint32_t)i * 40503u + (uint32_t)v * 2654435761u) >> 22); }
static int lrn_predict(const brain_t *b) {
    uint16_t k[N_DISC];
    nov_key(b, k);
    int s = 0;
    for (int i = 0; i < N_DISC; i++) { int j = lrn_idx(i, k[i]); if (b->lrn_cnt[j] >= LRN_MIN) s += b->lrn_dev[j]; }
    return s;
}
static void lrn_second(brain_t *b, int quality) {
    int q = (quality < Q_MAX ? quality : Q_MAX) * 16;
    if (!b->lrn_gm_set) { b->lrn_gm = q; b->lrn_gm_set = 1; }
    int d = q - b->lrn_gm;
    b->lrn_gm += (q - b->lrn_gm) >> GM_RATE;
    uint16_t k[N_DISC];
    nov_key(b, k);
    for (int i = 0; i < N_DISC; i++) {
        int j = lrn_idx(i, k[i]);
        b->lrn_dev[j] = (int16_t)(b->lrn_dev[j] + ((d - b->lrn_dev[j]) >> LRN_RATE));
        if (b->lrn_cnt[j] < 255) b->lrn_cnt[j]++;
    }
    b->lrn_learned++;
}
// external control's skip: the current values half way to -JUDGE_D, known at once (a like steers nothing)
#define JUDGE_D (8 * 16)
static void nov_skip(brain_t *b) {
    uint16_t k[N_DISC];
    nov_key(b, k);
    int t = -JUDGE_D;
    for (int i = 0; i < N_DISC; i++) {
        int j = lrn_idx(i, k[i]);
        b->lrn_dev[j] = (int16_t)(b->lrn_dev[j] + ((t - b->lrn_dev[j]) >> 1));
        if (b->lrn_cnt[j] < LRN_MIN) b->lrn_cnt[j] = LRN_MIN;
    }
    b->lrn_skips++;
}
// of NOV_K candidate jumps, those the learned map does not expect to be clearly worse than the best, the most novel
static void jump(brain_t *b, uint16_t cfg) {
    b->lrn_settle = LRN_SETTLE;
    int nov = b->nov_on && b->nov_n;
    if (!nov && !b->lrn_on) { jump_raw(b, cfg); return; }
    memcpy(b->nov_sh0, b->shadow, sizeof b->shadow); memcpy(b->nov_d0, b->dirty, sizeof b->dirty);
    int ns[NOV_K], pr[NOV_K], top = 0;
    for (int k = 0; k < NOV_K; k++) {
        jump_raw(b, cfg);
        ns[k] = nov ? nov_score(b) : 0;
        pr[k] = b->lrn_on ? lrn_predict(b) : 0;
        if (!k || pr[k] > top) top = pr[k];
        memcpy(b->nov_shc[k], b->shadow, sizeof b->shadow); memcpy(b->nov_dc[k], b->dirty, sizeof b->dirty);
        memcpy(b->shadow, b->nov_sh0, sizeof b->shadow); memcpy(b->dirty, b->nov_d0, sizeof b->dirty);
    }
    int best = -1, any = -1;
    for (int k = 0; k < NOV_K; k++) {
        if (any < 0 || ns[k] > ns[any]) any = k;
        if (pr[k] >= top - LRN_VETO && (best < 0 || ns[k] > ns[best])) best = k;
    }
    if (best != any) b->lrn_vetoes++;
    memcpy(b->shadow, b->nov_shc[best], sizeof b->shadow); memcpy(b->dirty, b->nov_dc[best], sizeof b->dirty);
    b->nov_jumps++;
}
static uint32_t cur_rand(brain_t *b) {
    uint32_t x = b->cur_rng;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    return b->cur_rng = x;
}
static uint16_t drift_cfg_now(brain_t *b) { return (uint16_t)(b->drift_cfg | 0x003E | 0x0800); }
static void cur_escape(brain_t *b) {
    memset(b->goal_act, 0, sizeof b->goal_act);
    b->cur_qn = 0;
    uint16_t cfg = drift_cfg_now(b);
    jump(b, cfg); jump(b, cfg);
    for (int k = 0; k < 4; k++) b->walker_act[k] = 0;
    b->cur_escapes++;
}
static void cur_store(brain_t *b, int score) {
    if (b->cur_n >= CUR_ARCHIVE) {
        memmove(&b->cur_arch[0], &b->cur_arch[1], sizeof b->cur_arch[0] * (CUR_ARCHIVE - 1));
        b->cur_n--;
    }
    memcpy(b->cur_arch[b->cur_n].regs, b->shadow, sizeof b->cur_arch[0].regs);
    b->cur_arch[b->cur_n].q = score; b->cur_arch[b->cur_n].id = b->cur_next_id++;
    b->cur_n++;
    b->cur_since_store = b->cur_good = b->cur_good_qsum = 0;
    b->cur_stores++;
}
static void cur_ret(brain_t *b, int k) {
    const uint16_t *regs = b->cur_arch[k].regs;
    b->cur_qn = 0;
    for (int i = 0; i < N_DISC; i++) if (b->shadow[CUR_DISC[i]] != regs[CUR_DISC[i]]) {
        b->cur_qreg[b->cur_qn] = CUR_DISC[i]; b->cur_qval[b->cur_qn] = regs[CUR_DISC[i]]; b->cur_qn++;
    }
    b->cur_qtick = 0;
    for (int i = 0; i < N_ENT; i++) {
        int want = ent_field(&ENT[i], regs[ENT[i].reg]);
        b->goal_act[i] = ent_field(&ENT[i], b->shadow[ENT[i].reg]) != want;
        b->goal_tgt[i] = want;
    }
    for (int w = 0; w < 4; w++) b->walker_act[w] = 0;
    b->cur_returned_to = b->cur_arch[k].id; b->cur_since_return = 0;
    b->cur_returns++;
}
static void cur_intervene(brain_t *b) {
    b->cur_dull = b->cur_flat = 0; b->cur_cool = COOL_S;
    if (b->cur_returned_to >= 0) {                  // the last return went dull again: forget it
        for (int k = 0; k < b->cur_n; k++) if (b->cur_arch[k].id == b->cur_returned_to) {
            memmove(&b->cur_arch[k], &b->cur_arch[k + 1], sizeof b->cur_arch[0] * (b->cur_n - k - 1));
            b->cur_n--; b->cur_forgotten++;
            break;
        }
        b->cur_returned_to = -1;
    }
    uint32_t r = cur_rand(b);
    if (b->cur_n && (r & 1)) { cur_ret(b, (int)((r >> 1) % (uint32_t)b->cur_n)); b->cur_cool = COOL_RET; b->cur_last_escape = 0; }
    else { cur_escape(b); b->cur_last_escape = 1; }
}
static void cur_second(brain_t *b, int q, int con) {
    if (b->cur_cool) b->cur_cool--;
    b->cur_since_store++;
    if (b->cur_returned_to >= 0 && ++b->cur_since_return > FAIL_S) b->cur_returned_to = -1;
    b->cur_dull = q <= b->cur_q_dull ? b->cur_dull + 1 : 0;
    b->cur_flat = con <= Q_FLAT ? b->cur_flat + 1 : 0;
    if (q >= Q_GOOD) { b->cur_good++; b->cur_good_qsum += q; }
    else b->cur_good = b->cur_good_qsum = 0;
    if (b->cur_good >= GOOD_S && b->cur_since_store >= STORE_GAP && !b->cur_qn) cur_store(b, b->cur_good_qsum / b->cur_good);
    if ((b->cur_dull >= DULL_S && !b->cur_cool) || (b->cur_flat >= FLAT_S && (!b->cur_cool || b->cur_last_escape))) cur_intervene(b);
}
static void nov_second(brain_t *b, const int *v, int contrast) {
    if (b->nov_cool) b->nov_cool--;
    if (b->lrn_settle) b->lrn_settle--;
    else if (b->lrn_on) lrn_second(b, contrast);
    if (++b->lrn_fade >= LRN_FADE) {
        b->lrn_fade = 0;
        for (int j = 0; j < LRN_T; j++) { b->lrn_dev[j] = (int16_t)(b->lrn_dev[j] - (b->lrn_dev[j] >> 4)); b->lrn_cnt[j] -= b->lrn_cnt[j] >> 4; }
    }
    if (++b->nov_since >= NOV_GAP) {
        b->nov_since = 0;
        if (b->nov_n >= NOV_N) { memmove(b->nov_arch[0], b->nov_arch[1], sizeof b->nov_arch[0] * (NOV_N - 1)); b->nov_n--; }
        nov_key(b, b->nov_arch[b->nov_n++]);
    }
    int d = 0;
    for (int i = 0; i < 4; i++) d += abs(v[i] - b->nov_anchor[i]);
    if (!b->nov_has_anchor || d > STUCK_D) {
        memcpy(b->nov_anchor, v, sizeof b->nov_anchor); b->nov_has_anchor = 1; b->nov_stuck = 0;
        return;
    }
    if (++b->nov_stuck >= STUCK_S && b->nov_on && b->nov_kicks_ok && !b->nov_cool && !(b->cur_on && b->cur_cool)) {
        uint16_t cfg = drift_cfg_now(b);
        jump(b, cfg); jump(b, cfg);
        b->nov_has_anchor = 0; b->nov_stuck = 0; b->nov_cool = NOV_COOL;
        b->nov_kicks++;
    }
}
static void nov_frame(brain_t *b, int contrast, int rough, int bright, int act, int st) {
    b->nov_sum[0] += contrast; b->nov_sum[1] += rough; b->nov_sum[2] += bright; b->nov_sum[3] += act;
    b->nov_ssum += st;
    if (++b->nov_fcnt < FPS) return;
    int v[4], bl = 0, a = b->nov_sum[3] / FPS;
    while (a) { bl++; a >>= 1; }
    int con = b->nov_sum[0] / FPS, cq = con;
    if (STRUCT_K8) { int sc = STRUCT_K8 * b->nov_ssum / (8 * FPS); if (sc < cq) cq = sc; }
    int qn = quality(cq, b->nov_sum[1] / FPS);
    b->nov_ssum = 0;
    v[0] = con >> 2; v[1] = (b->nov_sum[1] / FPS) >> 2; v[2] = (b->nov_sum[2] / FPS) >> 4; v[3] = bl;
    b->nov_fcnt = 0; memset(b->nov_sum, 0, sizeof b->nov_sum);
    nov_second(b, v, qn);
}
static void cur_frame(brain_t *b, int contrast, int rough, int st) {
    if (b->cur_qn && ++b->cur_qtick >= STAGGER) {   // staggered restore of discrete settings
        b->cur_qtick = 0;
        sh_write(b, b->cur_qreg[0], b->cur_qval[0]);
        memmove(&b->cur_qreg[0], &b->cur_qreg[1], (size_t)(b->cur_qn - 1));
        memmove(&b->cur_qval[0], &b->cur_qval[1], sizeof(uint16_t) * (size_t)(b->cur_qn - 1));
        b->cur_qn--;
    }
    b->cur_qsum += contrast; b->cur_rsum += rough; b->cur_ssum += st;
    if (++b->cur_fcnt < FPS) return;
    int con = b->cur_qsum / FPS, cq = con;
    if (STRUCT_K8) { int sc = STRUCT_K8 * b->cur_ssum / (8 * FPS); if (sc < cq) cq = sc; }   // (fine texture alone is not quality)
    int q = quality(cq, b->cur_rsum / FPS);
    b->cur_fcnt = b->cur_qsum = b->cur_rsum = b->cur_ssum = 0;
    cur_second(b, q, con);
}

// ------------------------------------------------------------------ modulation sources
static void lorenz(brain_t *b, int steps) {
    for (int k = 0; k < steps; k++) {
        int64_t p_xz = (int64_t)b->lx * (RHO - b->lz), p_xy = (int64_t)b->lx * b->ly, p_bz = (int64_t)b->lz * 2731;
        int64_t dx = (int64_t)(b->ly - b->lx) * 10, dy = (p_xz >> 11) - b->ly, dz = (p_xy >> 11) - (p_bz >> 10);
        int64_t nx = b->lx + (dx >> 8), ny = b->ly + (dy >> 8), nz = b->lz + (dz >> 8);
        b->lx = (int32_t)(nx > 131071 ? 131071 : nx < -131072 ? -131072 : nx);
        b->ly = (int32_t)(ny > 131071 ? 131071 : ny < -131072 ? -131072 : ny);
        b->lz = (int32_t)(nz > 131071 ? 131071 : nz < -131072 ? -131072 : nz);
    }
}
// Generations guard: a generations rule with nearly every cell changing
// (lockstep: the pattern frozen, the screen stepping through the palette; or boiling static) gets its birth
// threshold raised a step after GEN_UP_FIRST generations, then every GEN_UP_EVERY, up to GEN_UP_MAX and never
// past b_hi; held until the rule (86, 87, 58 [3:0]) changes. Called before the governor (it moves last_gen on).
#define CA_CELLS (480 * 270)   // (the RTL reports activity in 1080p cells in every mode: cyclic_ca.v)
#define GEN_HI 9
#define GEN_UP_FIRST 60
#define GEN_UP_EVERY 30
#define GEN_UP_MAX 8
static void gen_guard(brain_t *b, int gen, int act) {
    uint16_t *r = b->shadow;
    uint32_t sig = (uint32_t)(r[R_CAF] & 0x7F) | ((uint32_t)r[R_CAG] << 7) | ((uint32_t)(r[58] & 0xF) << 23);
    if (!b->gsig_known || sig != b->gsig || !(r[R_CAF] & 0x40)) {
        b->gsig = sig; b->gsig_known = 1; b->t_up = 0; b->hi_cnt = 0;
        if (!(r[R_CAF] & 0x40)) return;
    }
    if (b->have_gen && gen == b->last_gen) return;
    if ((int64_t)act * 10 >= (int64_t)CA_CELLS * GEN_HI) {
        if (++b->hi_cnt >= GEN_UP_FIRST) {
            b->hi_cnt = GEN_UP_FIRST - GEN_UP_EVERY;
            if (b->t_up < GEN_UP_MAX) b->t_up++;
        }
    } else b->hi_cnt = 0;
}
static void governor(brain_t *b, int gen, int act) {
    // (the counters compare their old values; t_off is 3 bits -- at 7 it
    // reseeds; last_gen follows the generation every frame)
    uint16_t *r = b->shadow;
    int had = b->have_gen, last = b->last_gen;
    b->last_gen = gen; b->have_gen = 1;
    if (!(r[R_GOV] & 1)) { b->gov_level = b->t_off = b->sat_cnt = 0; return; }
    if (had && gen == last) return;
    int lo = (r[R_GOV_LO] & 0x3FF) * 128, hi = (r[R_GOV_HI] & 0x3FF) * 128;
    if (b->drift_on) lo = lo * b->en_gov_f >> 8;           // calm chapters: a lower minimum (energy)
    int step = (r[R_GOV_RATE] & 0xFF) + (b->gov_level >> 3), thresh = r[0x03] & 0x3F;
    if (act < lo) {
        if (b->gov_level < LMAX) b->gov_level = b->gov_level + step > LMAX ? LMAX : b->gov_level + step;
        else {
            int old = b->sat_cnt; b->sat_cnt = (b->sat_cnt + 1) & 0x7F;
            if (old == 30) {
            b->sat_cnt = 0;
            if (thresh > b->t_off + 1 && b->t_off != 7) b->t_off++;
            else { b->io.write(R_RESEED, 1); b->gov_level = b->t_off = 0; }
            }
        }
    } else if (act > hi) {
        b->sat_cnt = 0;
        if (b->gov_level) b->gov_level = b->gov_level > step ? b->gov_level - step : 0;
        else if (b->t_off) b->t_off--;
    } else if (b->gov_level) {
        b->gov_level = b->gov_level > (step >> 2) + 1 ? b->gov_level - (step >> 2) - 1 : 0;
        b->sat_cnt = 0;
    } else if (b->t_off) {
        int old = b->sat_cnt; b->sat_cnt = (b->sat_cnt + 1) & 0x7F;
        if (old == 90) { b->sat_cnt = 0; b->t_off--; }
    }
}

// ------------------------------------------------------------------ settings by hand, the external-control queue
void brain_host_write(brain_t *b, uint8_t a, uint16_t v, int hold) {
    if (a >= BRAIN_NREG) return;
    sh_set(b, a, v, hold);
    for (int k = 0; k < 4; k++) if (b->walker_act[k] && ENT[b->walker_idx[k]].reg == a) b->walker_act[k] = 0;
    if (a == R_DRIFT) { b->drift_cfg = v; b->drift_enabled = v & 1; }
}
static void panel_entry(brain_t *b, uint16_t head, uint16_t v) {
    int a = head & 0xFF;
    if (head & 0x2000) {                        // 'F': one setting by field number
        if (a >= N_PFIELD || PF_REG[a] == 255) return;
        int reg, sh, wd, lo, hi;
        pfield(a, &reg, &sh, &wd, &lo, &hi);
        int x = (lo < 0 && (v & 0x8000)) ? (int)v - 0x10000 : (int)v;
        uint16_t m = (uint16_t)((1u << wd) - 1);
        x = clampi(x, lo, hi) & m;
        brain_host_write(b, (uint8_t)reg, (uint16_t)((b->shadow[reg] & ~(m << sh)) | (x << sh)), HOLD);
    } else if (a < 0x60) {                      // 'W' to a register (the FPGA wrote it already)
        brain_host_write(b, (uint8_t)a, v, HOLD);
    } else if (a == M_SKIP) {                   // not this: steer away (the learned map), then the next look; M_LIKE
        if (b->drift_on) nov_skip(b);             // is ignored (drift should surprise, not repeat past likes)
        panel_entry(b, M_NEXT_LOOK, 0);
    } else if (a == M_NEXT_LOOK) {              // a fresh start: two jumps, walkers released
        if (b->cur_on) cur_escape(b);
        else if (b->drift_on) {
            uint16_t cfg = drift_cfg_now(b);
            jump(b, cfg); jump(b, cfg);
            for (int k = 0; k < 4; k++) b->walker_act[k] = 0;
        }
    } else if (a == M_FREEZE) {
        if ((v & 1) && !b->frozen) {
            b->frozen = 1; b->run_before_freeze = b->shadow[0x00] & 1;
            brain_host_write(b, 0x00, (uint16_t)(b->shadow[0x00] & ~1), 0);
        } else if (!(v & 1) && b->frozen) {
            b->frozen = 0;
            brain_host_write(b, 0x00, (uint16_t)((b->shadow[0x00] & ~1) | b->run_before_freeze), 0);
        }
    }
}
static void panel(brain_t *b, uint16_t head) {
    b->panel_present = (head >> 15) & 1;
    int n = (head >> 8) & 0x1F;
    if (n > PANEL_MAX) n = PANEL_MAX;
    if (!n) return;
    uint8_t addrs[2 * PANEL_MAX];
    uint16_t vals[2 * PANEL_MAX];
    for (int k = 0; k < n; k++) { addrs[2 * k] = R_PQ_HEAD; addrs[2 * k + 1] = R_PQ_DATA; }
    if (b->io.read_many(addrs, 2 * n, vals)) { b->errors++; return; }   // (the entries are lost)
    for (int k = 0; k < n; k++) panel_entry(b, vals[2 * k], vals[2 * k + 1]);
}
static void mailbox(brain_t *b, const uint16_t *st) {
    uint16_t w[3];
    w[0] = (uint16_t)((st[4] & 0xFF) | ((st[6] & 0xFF) << 8));          // audio level, beat
    w[1] = st[10];                                                         // tempo (status 0x99)
    w[2] = (uint16_t)((b->drift_enabled & 1) | (b->frozen << 1) | ((b->shadow[R_SAFE] & 1) << 2)
                     | (b->cur_on ? (b->cur_n << 8) : 0));
    for (int k = 0; k < 3; k++) if (!b->mb_known[k] || b->mb[k] != w[k]) {
        b->io.write((uint8_t)(0x70 + k), w[k]);
        b->mb[k] = w[k]; b->mb_known[k] = 1;
    }
}

// the beat tracker's state (~18 KB) lives in the BL616's otherwise unused Wi-Fi RAM: in main RAM it pushes the
// zeroed data past what the secondary boot can start (the debugger firmware hands over without a reset)
static beat_t g_beat BT_RAM;

// a xorshift generator's fixed start mixed with the seed (never 0: xorshift would stay there)
static uint32_t mix_seed(uint32_t v, uint32_t seed) { uint32_t x = v ^ seed; return x ? x : v; }
int brain_init(brain_t *b, const brain_io_t *io, uint32_t seed, int drift_on) {
    memset(b, 0, sizeof *b);
    gpd_init(&b->gpd);
    b->beat = &g_beat;
    b->io = *io;
    b->bs_int = 15 << 8;
    b->p_lvl = 1;                               // portrait steering starts at "livelier rings"
    b->ab = 256;                                // the attractor light's boost (x 256)
    b->p_tn = 48 << 9;
    b->g_rng = 0x9E3779B9u; b->g_t = b->g_v = 256; b->g_dir = 1; b->gust_b = -1;   // turbulence gusts
    mc_reset(b);                                                                    // music camera
    for (int a = 0; a < NREGS_FPGA; a++) b->shadow[a] = b->io.read((uint8_t)a);
    b->io.write(R_CAF, 0x3F);                   // generations family present? (bitstreams without it read 0)
    b->gen_ok = b->io.read(R_CAF) == 0x3F;
    b->io.write(R_CAF, b->shadow[R_CAF]);
    b->drift_cfg = b->shadow[R_DRIFT];
    b->drift_on = drift_on;
    b->cur_on = drift_on;
    b->cur_rng = seed ? seed : 0x2545F491u;
    b->cur_since_store = STORE_GAP;
    b->cur_returned_to = -1;
    b->nov_on = 1;
    tone_init(&b->tone);
    metre_init(&b->metre); b->mt_bass = 0;   // bars and phrases (metre.c)
    b->gl_rng = 0xBB67AE85u; b->gl_open = 1;
    b->en_on = 1; b->en_rng = 0x6A09E667u; b->en_e = b->en_tgt = b->en_eff = E_START; b->en_hold = E_HOLD_MIN;
    b->en_gov_f = 256; b->en_jscale = 1; b->cur_q_dull = Q_DULL; b->nov_kicks_ok = 1;
    b->lrn_on = 1;
    b->nov_since = NOV_GAP;
    b->drift_enabled = 1;
    b->rng = seed ? seed : 0x12345679u;
    b->last_sections = -1;
    music_init(&b->music);
    audio_init(&b->audio);
    attr_search_init(&b->attr);
    ca_search_init(&b->ca, b->gen_ok);
    b->lx = b->ly = b->lz = 2048;
    b->ph1 = 0; b->ph2 = 0x4000;
    osc_init(&b->osc);
    // the side generators' fixed starts mixed with the seed: glitch seasons, gusts and the energy
    // chapters differ from one power-up to the next
    uint32_t sd = seed ? seed : 0x12345679u;
    b->gl_rng = mix_seed(b->gl_rng, sd);
    b->g_rng = mix_seed(b->g_rng, sd * 0x9E3779B1u);
    b->en_rng = mix_seed(b->en_rng, sd * 0x85EBCA6Bu);
    return 0;
}
// A random start, so each power-up begins somewhere new: every drift entry of the groups drift may move to a random
// value in its range (the energy's bias, as a walk's target; the attractor's four parameters keep the bitstream's
// set, which draws), then one jump of each kind. Into the shadow: the first frame writes it.
static void start_shuffle(brain_t *b) {
    if (!b->drift_on) return;
    uint16_t cfg = drift_cfg_now(b);
    for (int i = 0; i < N_ENT; i++) {
        const drift_ent_t *e = &ENT[i];
        if (!group_on(cfg, e->grp) || b->held[e->reg] || (i >= ATTR_A && i <= ATTR_A + 3)) continue;
        int tgt = en_bias(b, i, e, randint(b, e->lo, e->hi));
        if (e->z && tgt < 0) tgt = 0;
        uint16_t mask = (uint16_t)((1u << e->wd) - 1), cur = b->shadow[e->reg];
        sh_write(b, e->reg, (uint16_t)((cur & ~(mask << e->sh)) | ((tgt & mask) << e->sh)));
    }
    for (int jk = 0; jk < 8; jk++) jump_kind(b, cfg, jk);
}
void brain_take_over(brain_t *b, int force_safe) {
    b->io.write(R_DRIFT, (uint16_t)(b->drift_cfg & ~0x0041));
    b->io.write(R_GOV, (uint16_t)(b->shadow[R_GOV] & ~1));
    for (int i = 0; i < 19; i++) b->io.write(ROUTE_REG[i], 0);
    b->io.write(R_ATTR_M, 0);                   // attractor motion: done here too
    if (force_safe) { b->shadow[R_SAFE] |= 1; b->io.write(R_SAFE, b->shadow[R_SAFE]); }
    start_shuffle(b);
}
void brain_hand_back(brain_t *b) {
    for (int a = 0; a < NREGS_FPGA; a++) if (a != R_DRIFT) b->io.write((uint8_t)a, b->shadow[a]);
    b->io.write(R_DRIFT, b->drift_cfg);
}

// turbulence gusts (turb_gust, register 77 [14:13]): the wind (fb_turb_speed) times a factor that wanders
// (Q8, mean +-1), jumps on locked beats and now and then reverses; intense music adds a level. The board's
// value only
static void gust(brain_t *b, int beat, int safe, int loud) {
    int lvl = (b->shadow[R_OSC] >> 13) & 3;
    if (!lvl) { b->g_t = 256; b->g_v = 256; b->g_dir = 1; b->gust_b = -1; return; }
    if (loud && lvl < 3) lvl++;
    b->g_rng = b->g_rng * 1664525u + 1013904223u;
    int n = (int)((b->g_rng >> 16) & 0xFF) - 128;
    if ((int)((b->g_rng >> 5) & 0x7FF) < lvl) b->g_dir = -b->g_dir;      // reversal: ~every 70 s .. 23 s
    b->g_t += ((b->g_dir * 256 - b->g_t) >> 6) + ((n * lvl) >> 2);
    if (beat) b->g_t += b->g_dir * 96 * lvl;
    b->g_t = clampi(b->g_t, -768, 768);
    b->g_v += (b->g_t - b->g_v) >> 3;
    int lim = safe ? 40 : 127;
    b->gust_b = clampi((s8(b->shadow[R_TURB2] & 0xFF) * b->g_v) >> 8, -lim, lim) & 0xFF;
}

// integer sine of p/256 of a turn, parabolic: -256 .. 256
static int psin8(int p) { int x = p & 127, y = (x * (128 - x)) >> 4; return p < 128 ? y : -y; }

static void mc_reset(brain_t *b) {
    b->mc_n = 0; b->mc_int = 15 << 8; b->mc_ph = 0; b->mc_par = 0; b->mc_env = 0;
    b->mc_sp = -1; b->mc_ax = -1;
}

// music camera (dr_music, register 64 [11:10], display reader; the board's values only):
// floor / drum / tiles speed follows the music's intensity (the calm .. intense tone); the mirror axis rides a
// sine over two beats, timed from the beat interval, pulled in on each locked beat, fading when they stop
static void mcam(brain_t *b, int beat, int safe, int loud, int tone) {
    int lvl = (b->shadow[64] >> 10) & 3;
    if (!lvl || !((b->shadow[31] >> 8) & 3)) { mc_reset(b); return; }
    int sp = (b->shadow[31] >> 11) & 31;
    if (sp >= 16) sp -= 32;
    int f = 256 + (tone >= 0 ? tone * lvl : (tone * lvl) >> 1);
    b->mc_sp = clampi((sp * f) >> 8, safe ? -2 : -16, safe ? 2 : 15) & 31;
    if (loud && lvl < 3) lvl++;
    b->mc_n++;
    if (beat) {
        if (b->mc_n >= 8 && b->mc_n <= 60) b->mc_int += ((b->mc_n << 8) - b->mc_int) >> 2;
        b->mc_n = 0;
        b->mc_par ^= 1;
        int d = (((b->mc_par << 15) - b->mc_ph + 32768) & 0xFFFF) - 32768;
        b->mc_ph = (b->mc_ph + (d >> 1)) & 0xFFFF;
        b->mc_env = 256;
    } else b->mc_env -= b->mc_env >> 6;
    b->mc_ph = (b->mc_ph + (32768 << 8) / b->mc_int) & 0xFFFF;
    int sn = (psin8(b->mc_ph >> 8) * b->mc_env) >> 8;
    b->mc_ax = clampi(((b->shadow[24] >> 4) & 0xFF) + ((sn * 6 * lvl) >> 8), 0, 255);
}

// Drops: a breakdown (the level's short average under 55 % of its
// long one for 3 s) arms it; the energy coming back (over 110 %) is the drop -- a fresh look right on it, then
// 10 s of rest.
static void drop_watch(brain_t *b, int level) {
    int lv = level << 8;
    b->dS += (lv - b->dS) >> 3;
    b->dL += (lv - b->dL) >> 8;
    if (b->d_cool) b->d_cool--;
    b->d_quiet = (b->dS * 100 < b->dL * 55) ? b->d_quiet + 1 : 0;
    if (b->d_quiet >= 90) b->d_armed = 900;
    else if (b->d_armed) b->d_armed--;
    if (b->d_armed && !b->d_quiet && b->dS * 100 > b->dL * 110 && b->dS > (20 << 8) && !b->d_cool && b->drift_on) {
        b->d_armed = 0; b->d_cool = 300; b->drops++;
        panel_entry(b, M_NEXT_LOOK, 0);
    }
}

int brain_frame(brain_t *b) {
    uint16_t st[NSTATUS];
    if (b->io.read_many(STATUS, NSTATUS, st)) { b->errors++; return -1; }
    uint16_t *r = b->shadow;
    if (b->io.samples) {
        // audio features from the sample stream (audio.c), in place of the board's audio status words
        static int16_t smp[2048];
        int n = b->io.samples(smp, 2048, &b->audio_drops);
        if (n > 0) { audio_feed(&b->audio, smp, n); spectral_feed(&b->spec, smp, n); }
        else if (n < 0) b->errors++;
        audio_frame(&b->audio, r[R_AUDIO], &st[4]);           // (st[4..6]: status 0x92..0x94)
        if (!b->spec_on) { spectral_init(&b->spec, 74250000.0f / 1536 / 2); b->spec_on = 1; }
        const int *so = spectral_frame(&b->spec);
        for (int i = 0; i < SP_NSRC; i++) b->spec_src[i] = so[i];
        if (!b->bt_on) { beat_init(b->beat, 74250000.0f / 1536 / 2, BEAT_LEAD); b->bt_on = 1; b->music.no_tempo = 1; }
        b->beat->beat = 0;
        if (n > 0) beat_feed(b->beat, smp, n);
        beat_frame_end(b->beat);
    }
    uint32_t w0 = b->writes;
    lorenz(b, r[R_LOR] & 0xF);
    b->ph1 = (uint16_t)(b->ph1 + r[R_LFO1]);
    b->ph2 = (uint16_t)(b->ph2 + r[R_LFO2]);
    osc_step(&b->osc, r[R_OSC], st[6] & 0xFF);              // (st[6]: status 0x94, the beat byte)
    int act = st[2] | ((st[3] & 1) << 16);
    gen_guard(b, st[1], act);
    governor(b, st[1], act);   // (status 0x80 is the fixed 0x4E56 marker; 0x81 counts generations)
    music_tick(&b->music, st[4] & 0xFF, st[4] >> 8, st[5] & 0xFF, st[5] >> 8, st[6] & 0xFF, (st[6] >> 8) & 1);
    b->sections = b->music.sections;
    b->p_lvl_in = st[4] & 0xFF;                               // (the portrait steering's loudness)
    tone_frame(&b->tone, st[4] & 0xFF, st[4] >> 8, st[5] & 0xFF, st[5] >> 8, b->spec_src[1], (st[6] >> 8) & 1);
    b->loud = b->tone.off >= LOUD_OFF;                       // intense music (tone.c), not merely music
    // the beat drift's jumps wait for: the raw-audio tracker (beat.c), else the board's beat byte
    if (b->bt_on) { b->beat_now = b->beat->beat; b->beat_ok = b->beat->lock >= BEAT_LOCK && b->tone.quiet == 0; }
    else {
        int bb = st[6] & 0xFF;
        b->beat_now = bb == 0xFF && b->bprev != 0xFF;
        b->beat_ok = b->music.lock >= BEAT_LOCK && ((st[6] >> 8) & 1);
        b->bprev = bb;
    }
    b->bs_n++;                                               // beat steadiness
    if (b->beat_now) {
        int d = (b->bs_n << 8) - b->bs_int;
        int tol = b->bs_int >> 3 > 384 ? b->bs_int >> 3 : 384;   // (1/8 of the interval, or 1.5 frames)
        b->bs_run = (d < 0 ? -d : d) <= tol ? (b->bs_run < 15 ? b->bs_run + 1 : 15) : 0;
        if (b->bs_n >= 7 && b->bs_n <= 60) b->bs_int += d >> 2;   // (7 frames: 257 BPM, above the tracker's 250)
        b->bs_n = 0;
    }
    if (b->bs_run < BEAT_STEADY) b->beat_ok = 0;             // (doubtful beats move nothing; the metre hears every beat)
    if (b->beat_now && b->beat_ok) b->tr_pulse = TR_PULSE;
    // bars and phrases (metre.c): drift's jumps land on them while the model holds
    int down = 0, phr = 0;
    if (b->bt_on) {
        int bass = st[4] >> 8, bon = bass - b->mt_bass;
        metre_frame(&b->metre, b->beat->beat, b->spec_src[4], bon > 0 ? bon : 0, b->spec_src[7], b->music.section, &down, &phr);
        b->mt_bass = bass;
    }
    b->bar_ok = b->bt_on && b->beat_ok && b->metre.stable >= BAR_STABLE;
    b->down_now = down; b->phrase_now = phr;
#ifdef BRAIN_TEST_BARS
    {   static int tb_n = -1;                                   // (test builds only: a bar every 4 beats)
        if (b->beat_now) tb_n++;
        b->bar_ok = b->beat_ok; b->down_now = b->beat_now && tb_n % 4 == 0; b->phrase_now = b->beat_now && tb_n % 16 == 0; }
#endif
    for (int a = 0; a < BRAIN_NREG; a++) if (b->held[a]) b->held[a]--;
    panel(b, st[11]);
    b->ab_got = st[12];                                        // (status 0x9D: attractor points drawn last frame)
    if (b->panel_present || b->io.samples) mailbox(b, st);   // (with the stream: the board's audio status, beat LED)
    if (b->drift_on) { attr_search_run(&b->attr, AS_BUDGET); ca_search_run(&b->ca, 2); }
    if (b->drift_on && b->drift_enabled && !b->frozen) {
        drift_tick(b);
        // feedback Mode 7's horizon from its tilt: a floor's at the top, a ceiling's at the bottom
        sh_write(b, 13, (uint16_t)((b->shadow[13] & 0xFF) | ((b->shadow[12] >> 8) >= 128 ? 0xFF00 : 0)));
        // (Truchet's fine weave reads as static to the roughness measure: capped while it is on)
        int rough = st[7] >> 8;
        if ((b->shadow[R_TRU] & 3) && rough > TRU_ROUGH) rough = TRU_ROUGH;
        if (b->cur_on) cur_frame(b, st[7] & 0xFF, rough, st[9] >> 9);    // composite contrast, roughness (status 0x95), block structure (0x98)
        nov_frame(b, st[7] & 0xFF, rough, st[9] & 0xFF, act, st[9] >> 9);   // + roughness, feedback brightness, activity, structure
        en_frame(b);
    }
    b->frames++;

    // sources
    int src[32];
    int o = st[7], lv = st[8];
    int ramp = b->bt_on ? b->beat->ramp : b->music.ramp, wave = b->bt_on ? b->beat->wave : b->music.wave;   // beat phase
    int bright = st[9] & 0xFF;                                                     // feedback brightness (0x98)
    src[0] = 0; src[1] = sat8(b->lx >> 9); src[2] = sat8(b->ly >> 9); src[3] = sat8((b->lz - 49152) >> 8);
    src[4] = tri8(b->ph1); src[5] = tri8(b->ph2); src[6] = sat8((act >> 9) - 128);
    src[7] = sat8((b->gov_level >> 3) - 128); src[8] = sat8(bright - 128);
    src[9] = (st[4] & 0xFF) >> 1; src[10] = (st[4] >> 8) >> 1; src[11] = (st[5] & 0xFF) >> 1;
    src[12] = (st[5] >> 8) >> 1; src[13] = (st[6] & 0xFF) >> 1;
    src[14] = (o >> 8) >> 1; src[15] = (o & 0xFF) >> 1; src[16] = ramp; src[17] = wave;
    src[18] = b->music.novelty >> 1; src[19] = b->music.energy >> 1; src[20] = (lv & 0xFF) >> 1;
    for (int i = 0; i < SP_NSRC; i++) src[21 + i] = b->spec_on ? b->spec_src[i] : 0;   // spectral (spectral.c)
    for (int i = 0; i < 3; i++) src[29 + i] = b->osc.out[i];                              // coupled oscillators (osc.c)
    int safe = r[R_SAFE] & 1;
    gust(b, b->beat_now && b->beat_ok, safe, b->loud);
    mcam(b, b->beat_now && b->beat_ok, safe, b->loud, b->tone.off);

    drop_watch(b, src[9]);
    // glitch seasons: may the glitches show for the next GL_MIN..GL_MAX s (1 in GL_ODDS)?
    if (b->gl_t > 0) b->gl_t--;
    else {
        uint32_t x = b->gl_rng;
        x ^= x << 13; x ^= x >> 17; x ^= x << 5;
        b->gl_rng = x;
        b->gl_open = x % GL_ODDS == 0;
        b->gl_t = 30 * (GL_MIN + (int)((x >> 8) % (GL_MAX - GL_MIN + 1)));
    }
    // targets (the threshold, 6, waits for the states, 7: the lockstep guard needs the final states)
    int thr_v = 0; uint16_t thr_w = 0;
    for (int ti = 0; ti < 19; ti++) {
        const target_t *t = &TGT[ti];
        uint16_t route = r[ROUTE_REG[ti]];
        int s = src[route & 0x1F];
        int m = (s * s8(route >> 8)) >> 7;
        uint32_t mask = (1u << t->wd) - 1;
        int base = (r[t->reg] >> t->sh) & mask, v;
        if (t->kind == 'n') v = clampi(base + (m << 8) + b->gov_level, 0, 65535);
        else if (t->kind == 'w') {
            int nv = (base + (m >> t->rsh)) & 0xFF;
            int cur = b->out_known[t->reg] ? b->out_w[t->reg] : base;
            if (safe) {
                int d = (nv - cur) & 0xFF;
                nv = (d < 128 && d > 3) ? (cur + 3) & 0xFF : (d >= 128 && d < 0xFD) ? (cur - 3) & 0xFF : nv;
            }
            v = nv; b->out_w[t->reg] = (uint8_t)nv; b->out_known[t->reg] = 1;
        } else if (t->kind == 's') v = clampi(s8(base) + (m >> t->rsh), -128, 127) & 0xFF;
        else {
            int b0 = base;
            if (ti == 6) b0 = base > b->t_off ? base - b->t_off : 0;
            v = clampi(b0 + (m >> t->rsh), t->lo, t->hi);
            if (ti == 6 && b->t_up) {                                  // threshold: the generations guard's raise, not past b_hi
                int bh = r[R_CAF] & 0x3F, cap = v > bh ? v : bh;
                v = v + b->t_up < cap ? v + b->t_up : cap;
            }
        }
        if ((ti == 15 || ti == 16) && !b->gl_open && b->drift_on && !b->held[t->reg]) v = 0;   // (a closed glitch season)
        uint16_t word = (uint16_t)((r[t->reg] & ~(mask << t->sh)) | (((uint32_t)v & mask) << t->sh));
        if (t->reg == R_TURB2 && b->gust_b >= 0) word = (uint16_t)((word & 0xFF00) | b->gust_b);
        if (t->reg == 31 && b->mc_sp >= 0) word = (uint16_t)((word & 0x07FF) | (b->mc_sp << 11));
        if (ti == 6) { thr_v = v; thr_w = word; continue; }
        if (ti == 7) {
            if (!(r[R_CAF] & 0x40)) {                                  // cyclic: the lockstep guard (CA_TMIN)
                int tm = ca_tmin(r[58], v);
                if (thr_v < tm) thr_w = (uint16_t)((thr_w & ~0x3F) | tm);
            }
            board_write(b, 0x03, thr_w);
        }
        board_write(b, t->reg, word);
    }
    if (b->mc_ax >= 0) board_write(b, 24, (uint16_t)((r[24] & ~(0xFF << 4)) | (b->mc_ax << 4)));
    // attractor motion (top.v amov): a, b, c, d + Lorenz x, y, z, LFO1 x depth / 8, saturated
    {
        int dep = r[R_ATTR_M] & 7;
        uint16_t ab = r[R_ATTR_AB], cd = r[R_ATTR_CD];
#define AMOV(p, s) ((uint16_t)(clampi(s8(p) + (((s) * dep) >> 3), -128, 127) & 0xFF))
        board_write(b, R_ATTR_AB, (uint16_t)(AMOV(ab & 0xFF, src[1]) | (AMOV(ab >> 8, src[2]) << 8)));
        board_write(b, R_ATTR_CD, (uint16_t)(AMOV(cd & 0xFF, src[3]) | (AMOV(cd >> 8, src[4]) << 8)));
#undef AMOV
    }
    // other registers drift changed
    int trp = b->tr_pulse || b->tr_onb;                       // Truchet width pulse
    int tfix = ((r[R_TRU] >> 11) & 3) == 1 && (r[R_TRU] & 0x100);   // feedback-picked tiles: no checkerboard
    int pst = (r[R_FORM] & 4) && b->tone.quiet == 0;          // portrait steering (P_STEER)
    int sil = (r[R_FORM] & 4) && b->tone.quiet >= P_QUIET;    // silence: no portrait (P_QUIET)
    uint16_t mbit = r[R_ATTR_M] & 0x10;                      // attractor family bit 2 (mandala, flames), drift's: passed to the board
    // feedback held on while the geometry engine runs a row program (the engine fetches rows only from the stored
    // frames): drift's "off" waits on the board until the director has glided the rows out
    uint16_t fbw = (uint16_t)(r[0x0B] | ((b->engine && gpd_rows_on(&b->gpd)) ? 1 : 0));
    for (int a = 0; a < NREGS_FPGA; a++) if (b->dirty[a]) {
        b->dirty[a] = 0;
        if (!is_target_or_route((uint8_t)a) && !(a == 24 && b->mc_ax >= 0) && !((trp || tfix) && a == R_TRU) && !((pst || b->p_on) && a == R_FORM) && a != R_ATTR_L && !(sil && a == R_FORM))
            board_write(b, (uint8_t)a, a == 0x0B ? fbw : r[a]);
    }
    if (trp) {
        uint16_t w = r[R_TRU];
        if (b->tr_pulse && (w & 3) && !safe) { int wd = ((w >> 4) & 3) + 1; if (wd > 3) wd = 3; w = (uint16_t)((w & ~0x30) | (wd << 4)); }
        board_write(b, R_TRU, tfix ? (uint16_t)(w & ~0x100) : w);
        b->tr_onb = b->tr_pulse > 0;
        if (b->tr_pulse) b->tr_pulse--;
    } else if (tfix) board_write(b, R_TRU, (uint16_t)(r[R_TRU] & ~0x100));
    if (pst) {
        b->p_tn += ((b->spec_src[3] << 9) - b->p_tn) >> 9;   // (~17 s)
        int o = ((64 << 9) - b->p_tn) >> 9;
        while (b->p_lvl < 3 && o > P_T[b->p_lvl] + P_HYS) b->p_lvl++;
        while (b->p_lvl > 0 && o < P_T[b->p_lvl - 1] - P_HYS) b->p_lvl--;
        board_write(b, R_FORM, (uint16_t)((r[R_FORM] & ~0xC8) | (P_STEER[b->p_lvl][1] << 3) | (P_STEER[b->p_lvl][0] << 6)));
        const int *sp = b->spec_src;
        int on = sp[4] > sp[5] ? sp[4] : sp[5]; if (sp[6] > on) on = sp[6];
        if (b->beat_now && b->beat_ok && P_BEAT > on) on = P_BEAT;   // (a locked beat flashes too)
        int e = b->p_env - (b->p_env >> 3) - 1; if (on > e) e = on; if (e < 0) e = 0;
        b->p_env = e;
        int lvl = b->p_lvl_in;
        b->p_lf += ((lvl << 4) - b->p_lf) >> 2;
        b->p_ls += ((lvl << 8) - b->p_ls) >> 8;
        b->p_nz += ((sp[1] << 7) - b->p_nz) >> 7;          // (~4 s)
        if (b->p_short && b->p_nz > (P_NZ + P_NZH) << 7) b->p_short = 0;
        else if (!b->p_short && b->p_nz < (P_NZ - P_NZH) << 7) b->p_short = 1;
        int L = r[R_ATTR_L] & 0xFF, Dn = r[R_ATTR_L] >> 8;
        L = safe ? (L >> 1) + ((L * b->p_env) >> 8) : (L >> 2) + ((L * b->p_env) >> 6); if (L > 255) L = 255;
        int64_t q = ((int64_t)(b->p_lf << 4) << 8) / (b->p_ls + 1), q2 = q * q; if (q2 > (1 << 20)) q2 = 1 << 20;
        int dq = (int)(((int64_t)Dn * q2) >> 16); if (dq > 255) dq = 255; if (dq < (Dn >> 3)) dq = Dn >> 3;
        board_write(b, R_ATTR_L, (uint16_t)((dq << 8) | L));
        board_write(b, R_ATTR_M, (uint16_t)((b->p_short ? 8 : 0) | mbit));
        b->p_on = 1;
    } else if (b->p_on) {
        board_write(b, R_FORM, sil ? (uint16_t)(r[R_FORM] & ~8) : r[R_FORM]);   // drift's values again (the light: below)
        board_write(b, R_ATTR_M, mbit);
        b->p_on = 0;
    }
    {   // the attractor's light follows the points it drew
        int L = r[R_ATTR_L] & 0xFF, Dn = r[R_ATTR_L] >> 8, got = b->ab_got;
        int tgt = 256;
        if (L && Dn && got) { tgt = (int)(((int32_t)Dn << 16) / got); if (tgt > AB_MAX) tgt = AB_MAX; if (tgt < 256) tgt = 256; }
        b->ab += (tgt - b->ab) >> 3;
        if (!b->p_on) {
            if (L && b->ab > 256) { int L2 = ((((48 + (L >> 1)) * b->ab) >> 8) - 48) << 1; if (L2 > L) L = L2; if (L > 255) L = 255; }
            board_write(b, R_ATTR_L, (uint16_t)((Dn << 8) | L));
        }
    }
    if (!b->p_on) board_write(b, R_ATTR_M, mbit);   // (the motion bits stay 0: the brain moves a..d itself)
    if (sil) board_write(b, R_FORM, (uint16_t)(r[R_FORM] & ~4));    // (silence: no portrait, the attractor's map)
    board_write(b, 0x0B, fbw);                                 // (the hold began or ended with drift's value unchanged)
    if (b->engine) gpd_frame(&b->gpd, b->io.write, b->shadow, b->board, b->board_known, safe, b->beat_now && b->beat_ok, src,
                               b->drift_on && b->bar_ok && b->down_now, b->drift_on && b->bar_ok && b->phrase_now,
                               b->drift_on ? b->en_eff : 255, b->tone.quiet >= GP_QUIET, b->bs_int);   // the geometry engine
    return (int)(b->writes - w0);
}
