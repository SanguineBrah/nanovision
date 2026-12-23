// See osc.h. Step for step the same as tools/oscillators.py.
#include "osc.h"
#include "brain_tables.h"              // osc_sin (Q14, 256 steps a turn)

static int sat8(int v) { return v > 127 ? 127 : v < -128 ? -128 : v; }
static int64_t iabs64(int64_t v) { return v < 0 ? -v : v; }

void osc_init(osc_t *o) {
    for (int i = 0; i < OSC_N; i++) o->th[i] = (uint16_t)(i * (65536 / OSC_N));
    o->prev_beat = 0;
    o->out[0] = o->out[1] = o->out[2] = 0;
}

void osc_step(osc_t *o, uint16_t cfg, int beat) {
    int b = cfg & 15, s = (cfg >> 4) & 15, k = (cfg >> 8) & 15, kick = (cfg >> 12) & 1;
    int64_t w0 = 36 * (1 + b), C = 0, S = 0;
    for (int i = 0; i < OSC_N; i++) {
        C += osc_sin((o->th[i] >> 8) + 64);
        S += osc_sin(o->th[i] >> 8);
    }
    int onset = kick && beat >= 128 && o->prev_beat < 128;
    o->prev_beat = beat;
    for (int i = 0; i < OSC_N; i++) {
        int64_t si = osc_sin(o->th[i] >> 8), ci = osc_sin((o->th[i] >> 8) + 64);
        int64_t c = (S * ci - C * si) >> 17;            // (arithmetic shifts: floor, as Python's >>)
        int64_t d = w0 + ((w0 * s * (2 * i - 7)) >> 7) + ((c * k) >> 11);
        if (onset) d -= si >> 4;
        o->th[i] = (uint16_t)(o->th[i] + d);
    }
    int64_t ac = iabs64(C), as = iabs64(S);
    int64_t r = ((ac > as ? ac : as) + ((ac > as ? as : ac) >> 1)) >> 10;
    o->out[0] = sat8((int)(C >> 10));
    o->out[1] = r > 127 ? 127 : (int)r;
    o->out[2] = sat8(osc_sin(o->th[0] >> 8) >> 7);
}
