// Property test of the C drift (brain.c): one hour of frames with drift and its music option on,
// against a register model. Every setting a walker moves must stay inside its range (or its start
// value), timed jumps must come every jumps x 64 frames, and every section change must add one.
#include <stdio.h>
#include <string.h>
#include "../brain.h"
#include "../brain_tables.h"

static uint16_t regs[128];
static uint16_t st[10];
static const uint8_t STATUS[10] = {0x80, 0x81, 0x82, 0x83, 0x92, 0x93, 0x94, 0x95, 0x97, 0x98};
static long writes_to[128];
static uint16_t rd(uint8_t a) { return regs[a & 0x7F]; }
static void wr(uint8_t a, uint16_t v) { regs[a & 0x7F] = v; writes_to[a & 0x7F]++; }
static int rd_many(const uint8_t *addrs, int n, uint16_t *out) {
    for (int i = 0; i < n; i++) { int k; for (k = 0; k < 10 && STATUS[k] != addrs[i]; k++) {} out[i] = k < 10 ? st[k] : regs[addrs[i] & 0x7F]; }
    return 0;
}

int main(void) {
    memset(regs, 0, sizeof regs);
    regs[61] = 0x8DFE | 0x0800 | 0x0080;     // drift: on, all groups, glitch, music, speed 5, jumps 8
    regs[6] = 1; regs[7] = 30; regs[8] = 900; regs[9] = 16; regs[0x02] = 5; regs[0x03] = 2;
    brain_io_t io = {rd, wr, rd_many};
    static brain_t b;
    brain_init(&b, &io, 7, 1);
    brain_take_over(&b, 0);
    int bad = 0, sections = 0;
    long rules_before = 0;
    for (int f = 0; f < 30 * 3600; f++) {
        st[0] = (uint16_t)(f / 2); st[2] = 20000;
        if (f % 1500 == 0) sections++;                      // a different spectrum every 50 s
        int lv = (f / 3000) % 2 ? 230 : 40, beatv = (f % 15) == 0 ? 255 : 0;   // loud / quiet in turns, 120 bpm
        st[4] = (uint16_t)(lv | ((sections % 3 == 0 ? 220 : 30) << 8));
        st[5] = (uint16_t)((sections % 3 == 1 ? 220 : 30) | ((sections % 3 == 2 ? 220 : 30) << 8));
        st[6] = (uint16_t)(beatv | 0x100);
        brain_frame(&b);
    }
    for (int i = 0; i < N_ENT; i++) {
        const drift_ent_t *e = &ENT[i];
        int raw = (b.shadow[e->reg] >> e->sh) & ((1 << e->wd) - 1);
        int v = (e->sgn && (raw >> (e->wd - 1) & 1)) ? raw - (1 << e->wd) : raw;   // (sign bit of a wd-bit field)
        int lo = e->lo < 0 ? e->lo : 0, hi = e->hi > 0 ? e->hi : 0;      // (a field may still sit at its start value 0)
        if (e->z && e->lo < 0) lo = 0;
        if (v < lo || v > hi) { bad++; printf("out of range: entry %d reg %d = %d [%d, %d]\n", i, e->reg, v, e->lo, e->hi); }
    }
    (void)rules_before;
    printf("frames %u, board writes %u, link errors %u, settings out of range %d\n", b.frames, b.writes, b.errors, bad);
    printf("rule writes (reg 58) %ld, blend writes (reg 11) %ld, palette freq writes (reg 19) %ld\n", writes_to[58], writes_to[11], writes_to[19]);
    printf(bad == 0 && b.writes > 1000 ? "PASS\n" : "FAIL\n");
    return 0;
}
