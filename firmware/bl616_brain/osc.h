// Coupled oscillators (Kuramoto) as modulation sources 29..31: C port of tools/oscillators.py, step
// for step (integer only, so the two are equal).
#pragma once
#include <stdint.h>

#define OSC_N 8

typedef struct {
    uint16_t th[OSC_N];
    int      prev_beat;
    int      out[3];                   // 29 osc_wave, 30 osc_sync, 31 osc_voice
} osc_t;

void osc_init(osc_t *o);
void osc_step(osc_t *o, uint16_t cfg, int beat);   // once per frame; cfg: register 77
