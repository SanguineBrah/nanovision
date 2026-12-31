// Attractor search: integer only, so it matches its Python reference model exactly (checked during development).
// Simulates src/attractor.v's fixed-point map in the background
// and keeps, per map family, a small library of parameter sets that draw well; drift walks a..d
// towards them (brain.c walk()).
#pragma once
#include <stdint.h>

#define AS_LIB_N 8
#define AS_NFAM 6       // libraries: map families 0 .. 3, the flames (families 5, 6) as 4, 5
// the library for the drawn family: form = R_FORM, m = the family's bit 2 (4 and 7, the mandala: the map families')
static inline int as_lib_of(int form, int m) { int f = form & 3; return (m && (f == 1 || f == 2)) ? 3 + f : f; }

typedef struct { int score; int p[4]; } as_entry_t;

typedef struct {
    uint32_t rng;
    uint16_t lfsr, x, y;
    as_entry_t lib[AS_NFAM][AS_LIB_N];
    int      nlib[AS_NFAM];
    uint32_t k, tested, kept;
    int      fam, p[4];
    int      i, on, nf, nc;
    uint8_t  fine[120 * 68], coarse[60 * 34];
} attr_search_t;

void attr_search_init(attr_search_t *s);
void attr_search_run(attr_search_t *s, int steps);      // once per frame (AS_BUDGET steps)
#define AS_BUDGET 256
