// sin / cos of 2 pi k / n for integers k, n (the FFT twiddles and windows' start-up tables in beat.c and
// spectral.c), without sinf / cosf (~3.7 KB of libm). The angle is reduced exactly
// in integers to [0, pi/4]; there short Taylor polynomials are good to ~1e-9, below float's resolution --
// at least as accurate as cosf of the rounded float angle it replaces.
#pragma once

void turn_sincos(int k, int n, float *s, float *c);   // (one copy, in mathf.c, shared by beat.c and spectral.c)
#ifdef TURN_SINCOS_BODY
void turn_sincos(int k, int n, float *s, float *c) {
    k %= n; if (k < 0) k += n;
    int q = (4 * k) / n, rem = 4 * k - q * n;           // angle = pi/2 x (q + rem / n)
    int swap = 2 * rem > n;
    if (swap) rem = n - rem;                            // (the complement, <= pi/4)
    float x = (float)rem * (1.57079632679f / (float)n), x2 = x * x;
    float sv = x * (1.0f - x2 / 6.0f * (1.0f - x2 / 20.0f * (1.0f - x2 / 42.0f * (1.0f - x2 / 72.0f))));
    float cv = 1.0f - x2 / 2.0f * (1.0f - x2 / 12.0f * (1.0f - x2 / 30.0f * (1.0f - x2 / 56.0f * (1.0f - x2 / 90.0f))));
    if (swap) { float t = sv; sv = cv; cv = t; }
    switch (q) {                                        // the quadrant
        case 0:  *s = sv;  *c = cv;  break;
        case 1:  *s = cv;  *c = -sv; break;
        case 2:  *s = -sv; *c = -cv; break;
        default: *s = -cv; *c = sv;  break;
    }
}
#endif
static inline float turn_sin(int k, int n) { float s, c; turn_sincos(k, n, &s, &c); return s; }
static inline float turn_cos(int k, int n) { float s, c; turn_sincos(k, n, &s, &c); return c; }
