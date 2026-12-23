// Compact 64-bit division in place of libgcc's __udivdi3 / __divdi3 (~1.8 KB smaller). Linked
// in with -Wl,--wrap (CMakeLists.txt), so every 64-bit division -- ours and the SDK's -- comes here. Exact, as
// C's: quotients truncate toward zero. A 32-bit fast path uses the hardware divider; otherwise shift-subtract
// (a few hundred cycles: the brain divides 64-bit a few times a frame). test/test_div64.c checks it.
#include <stdint.h>

uint64_t __wrap___udivdi3(uint64_t n, uint64_t d) {
    if (d == 0) return ~(uint64_t)0;                 // (undefined in C; all ones, as the hardware's divu)
    if (!(n >> 32) && !(d >> 32)) return (uint32_t)n / (uint32_t)d;
    if (n < d) return 0;
    int sh = 0;
    while (!(d >> 63) && (d << 1) <= n) { d <<= 1; sh++; }
    uint64_t q = 0;
    for (; sh >= 0; sh--) {
        q <<= 1;
        if (n >= d) { n -= d; q |= 1; }
        d >>= 1;
    }
    return q;
}

int64_t __wrap___divdi3(int64_t a, int64_t b) {
    uint64_t ua = a < 0 ? (uint64_t)0 - (uint64_t)a : (uint64_t)a;
    uint64_t ub = b < 0 ? (uint64_t)0 - (uint64_t)b : (uint64_t)b;
    uint64_t q = __wrap___udivdi3(ua, ub);
    return ((a < 0) != (b < 0)) ? (int64_t)((uint64_t)0 - q) : (int64_t)q;
}
