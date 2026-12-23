// Compact single-precision logf / log1pf / log2f / expf / atan2f for the brain (newlib's pull in ~3 KB, some of it
// double-precision helpers). Exact range reduction in integers / bits, short polynomials: about one ulp, at least
// as close as the float arithmetic around them. beat.c and spectral.c call them through mathf.h (so the PC tests
// run the same code as the BL616); test/test_mathf.c compares them with the C library.
#include <stdint.h>
#include "mathf.h"
#define TURN_SINCOS_BODY
#include "turn_sincos.h"

typedef union { float f; uint32_t u; } fu_t;
#define LN2_HI 6.93145752e-1f                // ln 2, split so k ln2 is exact for |k| < 2^10
#define LN2_LO 1.42860677e-6f

float nv_logf(float x) {
    fu_t v = {x};
    if (!(x > 0.0f)) return x == 0.0f ? -3.4e38f : 0.0f / 0.0f;
    int e = (int)((v.u >> 23) & 255);
    if (e == 0) { v.f = x * 8388608.0f; e = (int)((v.u >> 23) & 255) - 23; }   // (subnormal)
    if (e == 255) return x;
    e -= 127;
    v.u = (v.u & 0x007FFFFFu) | 0x3F800000u;                 // m in [1, 2)
    if (v.f > 1.41421356f) { v.f *= 0.5f; e++; }             // m in [sqrt 1/2, sqrt 2)
    float f = v.f - 1.0f, s = f / (2.0f + f), z = s * s;
    float r = z * (0.666666667f + z * (0.400000006f + z * (0.285714287f + z * (0.222222224f + z * 0.181818187f))));
    float hf = 0.5f * f * f;
    return (float)e * LN2_HI - ((hf - (s * (hf + r) + (float)e * LN2_LO)) - f);
}

float nv_log1pf(float x) {
    float u = 1.0f + x;
    if (u == 1.0f) return x;
    return nv_logf(u) * (x / (u - 1.0f));                    // (corrects the rounding of 1 + x)
}

float nv_log2f(float x) { return nv_logf(x) * 1.44269504f; }

float nv_expf(float x) {
    if (x > 88.7f) return 3.4e38f;
    if (x < -103.0f) return 0.0f;
    int k = (int)(x * 1.44269504f + (x < 0 ? -0.5f : 0.5f));
    float r = (x - (float)k * LN2_HI) - (float)k * LN2_LO;   // |r| <= ln2 / 2
    float p = 1.0f + (r + r * r * (0.5f + r * (1.66666672e-1f + r * (4.16666679e-2f + r * (8.33333377e-3f + r * (1.38888892e-3f + r * 1.98412701e-4f))))));
    if (k < -126) { p *= 5.9604645e-8f; k += 24; }           // (into the subnormals)
    fu_t s; s.u = (uint32_t)(k + 127) << 23;
    return p * s.f;
}

static float atan01(float t) {                               // atan on [0, 1]
    const float T8 = 0.414213562f;                           // tan(pi / 8)
    float base = 0.0f;
    if (t > T8) { t = (t - 1.0f) / (t + 1.0f); base = 0.785398163f; }   // atan t = pi/4 + atan((t - 1) / (t + 1))
    float z = t * t;
    return base + t * (1.0f + z * (-0.333333343f + z * (0.200000003f + z * (-0.142857149f + z * (0.111111112f + z * -0.0909090936f)))));
}

float nv_atan2f(float y, float x) {
    if (x == 0.0f && y == 0.0f) return 0.0f;
    float ax = x < 0 ? -x : x, ay = y < 0 ? -y : y;
    float a = ay <= ax ? atan01(ay / ax) : 1.57079633f - atan01(ax / ay);
    if (x < 0) a = 3.14159265f - a;
    return y < 0 ? -a : a;
}

// a smooth table from its packed second differences (zigzag LEB128 bytes; tools/gen_gp_tables.py's delta2_bytes)
void nv_undelta2(const uint8_t *z, uint16_t *o, int n) {
    int v = 0, d = 0;
    while (n--) {
        uint32_t u = 0;
        int s = 0, b;
        do { b = *z++; u |= (uint32_t)(b & 127) << s; s += 7; } while (b & 128);
        d += (int)(u >> 1) ^ -(int)(u & 1);
        v += d;
        *o++ = (uint16_t)v;
    }
}
