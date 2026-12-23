// CA rule discovery: integer only, so it matches its Python reference model exactly (checked during
// development). Simulates candidate cyclic_ca.v rules on a 96 x 64 torus in the background and keeps,
// per family, 8 rules with lasting structured activity; drift's rule jumps take 1 in 4 of their rules
// from it (brain.c jump_kind()).
#pragma once
#include <stdint.h>

#define CS_GW 96
#define CS_GH 64
#define CS_LIB 16                      // 8 per family

typedef struct { int score; int r[8]; } cs_entry_t;   // r: fam, shape, radius, states, thr, bhi, slo, shi

typedef struct {
    int      gen_ok;
    uint32_t rng;
    cs_entry_t lib[CS_LIB];
    int      nlib;
    uint32_t tested, kept;
    int      rule[8];
    int      noffs;
    int8_t   offs[48][2];
    int8_t   g[CS_GH][CS_GW], g1[CS_GH][CS_GW], nw[CS_GH][CS_GW];
    int      gen;
    int64_t  ch, eq, p2, hist[16];
} ca_search_t;

void ca_search_init(ca_search_t *s, int gen_ok);
void ca_search_run(ca_search_t *s, int gens);   // once per frame (2 generations)
