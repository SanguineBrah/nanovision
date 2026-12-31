// The geometry director (as tools/host_gp.py): the display-reader and mirror fields -> families of geometry-engine
// programs (gp_tables.h, composed at run time), walked parameters and a beat clock (P13), gliding between programs
// through their amounts. Engine bitstreams only (status 0x9E bit 15; main.c). See the wiki page Geometry-Engine.
#pragma once
#include <stdint.h>

#define GPD_MAXWALK 12

typedef struct {
    int16_t  n, v, t, lo, hi, step;
} gpd_walk_t;

typedef struct {
    uint8_t  rows, cols, loaded;
    int16_t  amt[2];                  // rows, columns (0 plain .. 256)
    gpd_walk_t walk[2][GPD_MAXWALK];  // the programs' walked parameters
    uint8_t  nwalk[2];
    uint16_t sent[32];
    uint32_t sent_known;
    uint32_t rs;                      // xorshift32 (host_gp.RNG_SEED)
    int      bn, bint, bph, benv;     // the beat clock
    int      tS, tL;                  // tension: the level's short / long averages
    int      bk, blen;                // the bar clock: beats since the downbeat, beats a bar
    int      esc;                     // the energy's scale on the amounts (x 65536, smoothed)
    int      od, wacc;                // onset density (kick / hats, smoothed); the walks' extra steps
    int      hc_hi, hc_rest;          // harmonic change: above the threshold; frames of rest
    uint8_t  redraw, redraw_c;        // a phrase asked for another draw from the family (rows, columns)
    uint16_t switches;
    int32_t  mg[32];                  // the mirror's gliding parameters (as on the board; host_gp MIRROR_GLIDE)
    uint8_t  mside;                   // the mirror's side as loaded (a change glides it out and in)
    uint8_t  sw, swk, swold;          // a swap under way: its side + 1 (0 none), its step, the program before
    uint8_t  st;                      // frames until a loaded pair's ROW and LINE start
    uint8_t  lrows;                   // the row program last loaded (255 none yet): a change spoils the table's mark
} gpd_t;

void gpd_init(gpd_t *g);
typedef void (*gpd_write_fn)(uint8_t a, uint16_t v);
// eff(a): the register as on the board (what the brain wrote, else its shadow); beat: a locked beat this frame
// src: the brain's modulation sources (32; 10 bass, 12 treble, 25 kick, 27 hats -> P12, P11)
// down / phrase: a bar's downbeat / a phrase start this frame (bars held, drift on)
int gpd_rows_on(const gpd_t *g);     // a row program other than plain is loaded (brain.c holds the feedback on)
void gpd_frame(gpd_t *g, gpd_write_fn wr, const uint16_t *shadow, const uint16_t *board, const uint8_t *known, int safe, int beat,
               const int *src, int down, int phrase, int energy, int quiet, int period);
