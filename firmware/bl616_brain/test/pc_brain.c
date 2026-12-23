// The firmware's brain (brain.c and its modules) running on a Windows PC against the real board over its serial
// port -- the same C code and register protocol the BL616 uses, without flashing anything.
//   build: python -m ziglang cc -O2 -o test/pc_brain.exe test/pc_brain.c brain.c music.c audio.c attr_search.c spectral.c
//          ca_search.c osc.c tone.c beat.c metre.c gp_dir.c mathf.c -I .
//   run:   pc_brain.exe <COM port> [minutes] [engine]   (engine: the director on even without the bitstream's mark)
// The link moves to 2 Mbaud ('B', as the BL616 does), and with a bitstream that has the audio
// sample stream the brain analyses the audio itself (audio.c).
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../brain.h"

static HANDLE port;

static int rx(uint8_t *buf, int n, DWORD timeout_ms) {
    COMMTIMEOUTS t = {0};
    t.ReadTotalTimeoutConstant = timeout_ms;
    SetCommTimeouts(port, &t);
    DWORD got = 0, total = 0;
    while (total < (DWORD)n) {
        if (!ReadFile(port, buf + total, n - total, &got, NULL) || got == 0) break;
        total += got;
    }
    return (int)total;
}
static void tx(const uint8_t *buf, int n) { DWORD w; WriteFile(port, buf, n, &w, NULL); }

static uint16_t reg_read(uint8_t a) {
    uint8_t m[4] = {'R', a, 0, 0}, r[4];
    PurgeComm(port, PURGE_RXCLEAR);
    tx(m, 4);
    if (rx(r, 4, 100) != 4 || r[0] != 'r' || r[1] != a) return 0;
    return (uint16_t)((r[2] << 8) | r[3]);
}
static void reg_write(uint8_t a, uint16_t v) { uint8_t m[4] = {'W', a, (uint8_t)(v >> 8), (uint8_t)v}; tx(m, 4); }
static int reg_read_many(const uint8_t *addrs, int n, uint16_t *out) {
    uint8_t m[64], r[64];
    PurgeComm(port, PURGE_RXCLEAR);
    for (int i = 0; i < n; i++) { m[4 * i] = 'R'; m[4 * i + 1] = addrs[i]; m[4 * i + 2] = m[4 * i + 3] = 0; }
    tx(m, 4 * n);
    if (rx(r, 4 * n, 200) != 4 * n) return -1;
    for (int i = 0; i < n; i++) {
        if (r[4 * i] != 'r' || r[4 * i + 1] != addrs[i]) return -1;
        out[i] = (uint16_t)((r[4 * i + 2] << 8) | r[4 * i + 3]);
    }
    return 0;
}

static int samples(int16_t *buf, int max, int *drops) {
    uint8_t m[4] = {'S', 0, (uint8_t)(max >> 8), (uint8_t)max}, h[4];
    static uint8_t raw[2 * 4096];
    PurgeComm(port, PURGE_RXCLEAR);
    tx(m, 4);
    if (rx(h, 4, 200) != 4 || h[0] != 's') return -1;
    int n = (h[2] << 8) | h[3];
    if (n > max || rx(raw, 2 * n, 300) != 2 * n) return -1;
    for (int i = 0; i < n; i++) buf[i] = (int16_t)((raw[2 * i] << 8) | raw[2 * i + 1]);
    *drops = h[1];
    return n;
}
static int has_stream(void) {
    uint8_t m[4] = {'S', 0, 0, 0}, h[4];
    PurgeComm(port, PURGE_RXCLEAR);
    tx(m, 4);
    return rx(h, 4, 200) == 4 && h[0] == 's' && h[2] == 0 && h[3] == 0;
}
static void set_rate(DWORD baud) {
    DCB d = {0}; d.DCBlength = sizeof d; GetCommState(port, &d);
    d.BaudRate = baud; SetCommState(port, &d);
}
// 'B': the board answers at the current rate, then runs at 74.25 MHz / 37 = 2.007 Mbaud
static int link_fast(void) {
    uint8_t m[4] = {'B', 0, 0, 37}, r[4];
    PurgeComm(port, PURGE_RXCLEAR);
    tx(m, 4);
    if (rx(r, 4, 200) != 4 || r[0] != 'b' || r[3] != 37) return 0;
    Sleep(2);
    set_rate(2000000);
    if (reg_read(0x80) == 0x4E56) return 1;
    set_rate(115200); Sleep(2500);               // (the board falls back by itself)
    return 0;
}

static brain_t brain;

int main(int argc, char **argv) {
    char name[64];
    if (argc < 2) { fprintf(stderr, "usage: pc_brain.exe <COM port> [minutes] [engine]\n"); return 2; }
    snprintf(name, sizeof name, "\\\\.\\%s", argv[1]);
    double minutes = argc > 2 ? atof(argv[2]) : 2.0;
    port = CreateFileA(name, GENERIC_READ | GENERIC_WRITE, 0, NULL, OPEN_EXISTING, 0, NULL);
    if (port == INVALID_HANDLE_VALUE) { printf("cannot open %s\n", name); return 1; }
    DCB d = {0}; d.DCBlength = sizeof d; GetCommState(port, &d);
    d.BaudRate = 115200; d.ByteSize = 8; d.Parity = NOPARITY; d.StopBits = ONESTOPBIT; d.fBinary = 1;
    d.fOutxCtsFlow = d.fOutxDsrFlow = 0; d.fDtrControl = DTR_CONTROL_ENABLE; d.fRtsControl = RTS_CONTROL_ENABLE;
    SetCommState(port, &d);
    if (reg_read(0x80) != 0x4E56) { printf("no FPGA on %s\n", name); return 2; }
    int fast = link_fast();
    brain_io_t io = {reg_read, reg_write, reg_read_many, has_stream() ? samples : NULL};
    printf("link at %s; audio %s\n", fast ? "2 Mbaud" : "115200 baud",
           io.samples ? "from the sample stream (audio.c)" : "from the FPGA's status words");
    brain_init(&brain, &io, GetTickCount() | 1, 1);
    brain.engine = (reg_read(0x9E) >> 15) & 1;     // a geometry-engine bitstream: the director runs (main.c)
    if (argc > 3 && !strcmp(argv[3], "engine")) brain.engine = 1;   // (forced: for engine bitstreams without the mark)
    if (brain.engine) printf("geometry engine found: the director runs (gp_dir.c)\n");
    brain_take_over(&brain, 1);
    printf("C brain running against the board (reduced-flash mode on)\n");
    LARGE_INTEGER f, t0, t; QueryPerformanceFrequency(&f); QueryPerformanceCounter(&t0);
    double next = 0, frame = 1.0 / 30;
    int late = 0, errs = 0;
    for (;;) {
        QueryPerformanceCounter(&t);
        double now = (double)(t.QuadPart - t0.QuadPart) / f.QuadPart;
        if (now > minutes * 60) break;
        if (now < next) { Sleep(1); continue; }
        if (now > next + frame) late++;
        if (brain_frame(&brain) < 0) errs++;
        next += frame;
        if (now > next + 0.5) next = now;
        if (brain.engine && brain.frames % 300 == 0)
            printf("  [%u] geometry: rows %d cols %d amounts %d %d, switches %u\n", brain.frames, brain.gpd.rows, brain.gpd.cols,
                   brain.gpd.amt[0], brain.gpd.amt[1], brain.gpd.switches);
        if (brain.frames % 1800 == 0)
            printf("%u frames, %.1f writes/frame, late %d, link errors %d, governor %d / -%d, tempo period %u lock %u, "
                   "audio samples %u (drops %d)\n",
                   brain.frames, (double)brain.writes / brain.frames, late, errs, brain.gov_level, brain.t_off,
                   brain.music.period, brain.music.lock, brain.audio.n, brain.audio_drops);
        if (brain.frames % 300 == 0)
            printf("  [%u] samples %u drops %d, audio beat %d, tracker beats %d lock %d, tone quiet %d off %d, spec onsets %d %d %d\n",
                   brain.frames, brain.audio.n, brain.audio_drops, brain.audio.beat, (int)brain.beat->beats, (int)brain.beat->lock,
                   brain.tone.quiet, brain.tone.off, brain.spec_src[4], brain.spec_src[5], brain.spec_src[6]);
    }
    brain_hand_back(&brain);
    if (fast) { uint8_t m[4] = {'B', 0, 0, 0}; tx(m, 4); Sleep(2); set_rate(115200); }
    printf("done: %u frames, link errors %d; board handed back\n", brain.frames, errs);
    CloseHandle(port);
    return 0;
}
