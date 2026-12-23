// Compact single-precision maths (mathf.c) in place of the C library's, by name (beat.c, spectral.c).
#pragma once
#include <stdint.h>
float nv_logf(float x);
float nv_log1pf(float x);
float nv_log2f(float x);
float nv_expf(float x);
float nv_atan2f(float y, float x);
void nv_undelta2(const uint8_t *z, uint16_t *o, int n);   // (packed smooth tables: gp_dir.c, beat.c)
#define logf nv_logf
#define log1pf nv_log1pf
#define log2f nv_log2f
#define expf nv_expf
#define atan2f nv_atan2f
