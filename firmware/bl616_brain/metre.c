// Bar model (see metre.h).
#include "metre.h"

enum { METRE_D = 4 };              // frames from the (early) beat event to the beat: BEAT_LEAD 130 ms

void metre_init(metre_t *m) {
    for (int i = 0; i < 3; i++) { m->a3[i] = 0; m->mean[i] = 256; m->win[i] = 0; }
    for (int i = 0; i < 4; i++) m->a4[i] = 0;
    m->k = -1; m->wd = 0; m->wn = 4; m->wk = -1;
    m->metre = 4; m->phi = 0; m->conf = 0; m->stable = 0;
    m->bar = 0; m->anchor = 1;
}

static void close_beat(metre_t *m) {
    if (m->wk < 0 || m->wn < 4) return;
    int32_t j = m->wk, n[3];
    for (int c = 0; c < 3; c++) {
        m->mean[c] += ((m->win[c] << 8) - m->mean[c]) >> 4;
        n[c] = (m->win[c] << 16) / (m->mean[c] + 1);           // (both positive: truncation = floor)
    }
    int32_t d = n[0] + n[1] - n[2];
    m->a3[j % 3] += (d - m->a3[j % 3]) >> 4;
    m->a4[j % 4] += (d - m->a4[j % 4]) >> 4;
    int32_t mx3 = m->a3[0], sm3 = 0, p3 = 0, mx4 = m->a4[0], sm4 = 0, p4 = 0;
    for (int i = 0; i < 3; i++) { sm3 += m->a3[i]; if (m->a3[i] > mx3) { mx3 = m->a3[i]; p3 = i; } }
    for (int i = 0; i < 4; i++) { sm4 += m->a4[i]; if (m->a4[i] > mx4) { mx4 = m->a4[i]; p4 = i; } }
    int32_t s3 = (mx3 * 2 - (sm3 - mx3)) * 30, s4 = (mx4 * 3 - (sm4 - mx4)) * 32;   // (4's weighted 32 / 30, ~x 1.07)
    // hysteresis: the other metre by 25 %, another downbeat position by a margin
    int32_t cur = m->metre == 4 ? s4 : s3, oth = m->metre == 4 ? s3 : s4;
    int32_t mt = (oth * 4 <= cur * 5) ? m->metre : (m->metre == 4 ? 3 : 4);
    const int32_t *a = mt == 4 ? m->a4 : m->a3;
    int32_t best = mt == 4 ? p4 : p3, phi = best;
    if (mt == m->metre) { int32_t ac = a[m->phi], mg = (ac < 0 ? -ac : ac) >> 3; if (a[best] - ac <= mg + 64) phi = m->phi; }
    if (mt == m->metre && phi == m->phi) { if (m->stable < 255) m->stable++; }
    else { m->metre = mt; m->phi = phi; m->stable = 0; }
    m->conf = mt == 4 ? s4 : s3;
}

void metre_frame(metre_t *m, int beat, int kick, int bass_on, int change, int section, int *down, int *phrase) {
    *down = *phrase = 0;
    if (section) m->anchor = 1;
    if (beat) {
        close_beat(m);
        m->k++;
        *down = (m->k % m->metre) == m->phi;
        if (*down) {
            if (m->anchor) { m->bar = 0; m->anchor = 0; }
            else m->bar = (m->bar + 1) & 3;
            *phrase = m->bar == 0;
        }
        m->win[0] = m->win[1] = m->win[2] = 0; m->wd = METRE_D; m->wn = 0; m->wk = m->k;
    }
    if (m->wd) m->wd--;
    else if (m->wn < 4) {
        int v[3] = {kick, bass_on, change};
        for (int c = 0; c < 3; c++) if (v[c] > m->win[c]) m->win[c] = v[c];
        m->wn++;
    }
}
