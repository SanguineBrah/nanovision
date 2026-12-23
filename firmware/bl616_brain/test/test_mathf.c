// mathf.c against the C library: the largest relative / absolute error over wide sweeps.
#include <stdio.h>
#include <math.h>
float nv_logf(float x); float nv_log1pf(float x); float nv_log2f(float x); float nv_expf(float x); float nv_atan2f(float y, float x);
static double ulps(float a, double ref) { double d = fabs((double)a - ref); double u = fabs(ref) * 5.96e-8; return u > 0 ? d / u : d; }
int main(void) {
    double wl = 0, wl1 = 0, wl2 = 0, we = 0, wa = 0;
    for (float x = 1e-30f; x < 1e30f; x *= 1.0003f) { double r = log((double)x); if (fabs(r) > 1e-3) { double u = ulps(nv_logf(x), r); if (u > wl) wl = u; } double r2 = log2((double)x); if (fabs(r2) > 1e-3) { double u = ulps(nv_log2f(x), r2); if (u > wl2) wl2 = u; } }
    for (float x = -0.9f; x < 1e6f; x = x < 0 ? x + 1e-4f : x * 1.0007f + 1e-7f) { double u = ulps(nv_log1pf(x), log1p((double)x)); if (u > wl1) wl1 = u; }
    for (float x = -80.0f; x < 80.0f; x += 0.00731f) { double u = ulps(nv_expf(x), exp((double)x)); if (u > we) we = u; }
    for (float y = -3.0f; y <= 3.0f; y += 0.0137f) for (float x = -3.0f; x <= 3.0f; x += 0.0131f) { double d = fabs((double)nv_atan2f(y, x) - atan2((double)y, (double)x)); if (d > wa) wa = d; }
    printf("worst: logf %.2f ulp, log1pf %.2f ulp, log2f %.2f ulp, expf %.2f ulp, atan2f %.2e rad\n", wl, wl1, wl2, we, wa);
    return !(wl < 3 && wl1 < 4 && wl2 < 4 && we < 3 && wa < 1.2e-6);
}
