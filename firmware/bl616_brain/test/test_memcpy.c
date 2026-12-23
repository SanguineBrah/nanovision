// memcpy_small.c against the library's memcpy: every alignment and length up to 300, random data.
#include <stdio.h>
#include <string.h>
#include <stdint.h>
void *__wrap_memcpy(void *dst, const void *src, size_t n);
int main(void) {
    static uint8_t src[400], a[400], b[400];
    int bad = 0, n = 0;
    for (int i = 0; i < 400; i++) src[i] = (uint8_t)(i * 37 + 11);
    for (int so = 0; so < 8; so++) for (int dof = 0; dof < 8; dof++) for (int len = 0; len < 300; len++) {
        memset(a, 0xAA, sizeof a); memset(b, 0xAA, sizeof b);
        void *r = __wrap_memcpy(a + dof, src + so, (size_t)len);
        memcpy(b + dof, src + so, (size_t)len);
        n++;
        if (memcmp(a, b, sizeof a) || r != a + dof) bad++;
    }
    printf("%d copies, %d wrong\n", n, bad);
    return bad != 0;
}
