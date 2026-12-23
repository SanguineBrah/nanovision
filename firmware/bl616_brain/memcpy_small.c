// A compact memcpy in place of the SDK's unrolled one (~1.1 KB of image; the brain copies at most a few KB a
// frame). Linked in with -Wl,--wrap=memcpy (CMakeLists.txt). Words when both ends are aligned, else bytes.
#include <stddef.h>
#include <stdint.h>

__attribute__((optimize("no-tree-loop-distribute-patterns")))   // (else GCC turns the loop back into a memcpy call)
void *__wrap_memcpy(void *dst, const void *src, size_t n) {
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    if ((((uintptr_t)d | (uintptr_t)s) & 3) == 0) {
        for (; n >= 4; n -= 4, d += 4, s += 4) *(uint32_t *)d = *(const uint32_t *)s;
    }
    while (n--) *d++ = *s++;
    return dst;
}
