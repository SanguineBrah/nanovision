// div64.c against the compiler's own 64-bit division: edge cases and 20 million random pairs of every size.
#include <stdio.h>
#include <stdint.h>
uint64_t __wrap___udivdi3(uint64_t n, uint64_t d);
int64_t __wrap___divdi3(int64_t a, int64_t b);
static uint64_t s = 88172645463325252ull;
static uint64_t rnd(void) { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s; }
static uint64_t pick(void) { uint64_t v = rnd(); int bits = (int)(rnd() % 65); return bits == 64 ? v : v & ((1ull << bits) - 1); }
int main(void) {
    long bad = 0, n = 0;
    uint64_t edge[] = {0, 1, 2, 3, 0x7FFFFFFF, 0x80000000ull, 0xFFFFFFFFull, 0x100000000ull, 0x7FFFFFFFFFFFFFFFull, 0x8000000000000000ull, ~0ull};
    for (int i = 0; i < 11; i++) for (int j = 0; j < 11; j++) {
        uint64_t a = edge[i], b = edge[j];
        if (b) { n++; if (__wrap___udivdi3(a, b) != a / b) bad++; }
        int64_t sa = (int64_t)a, sb = (int64_t)b;
        if (sb && !(sa == INT64_MIN && sb == -1)) { n++; if (__wrap___divdi3(sa, sb) != sa / sb) bad++; }
    }
    for (long k = 0; k < 20000000; k++) {
        uint64_t a = pick(), b = pick();
        if (!b) continue;
        n += 2;
        if (__wrap___udivdi3(a, b) != a / b) bad++;
        int64_t sa = (int64_t)a, sb = (int64_t)b;
        if (rnd() & 1) sa = -sa;
        if (rnd() & 1) sb = -sb;
        if (sa == INT64_MIN && sb == -1) continue;
        if (__wrap___divdi3(sa, sb) != sa / sb) bad++;
    }
    printf("%ld divisions, %ld wrong\n", n, bad);
    return bad != 0;
}
