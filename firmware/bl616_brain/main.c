// nanovision per-frame brain on the Tang Nano 20K's onboard BL616 (standalone only).
//
// Flashed at 0x40000 next to Sipeed's partner (debugger) firmware at 0x0, which starts it only when
// the board powers up without a USB host; with a PC attached the debugger runs as always and this
// image does not start. See the wiki pages Brain and Programming.
//
// Talks to the FPGA over UART1 (GPIO11 TX, GPIO13 RX: the FPGA's control link, src/ctrl_regs.v)
// with the 4-byte register protocol, and runs brain.c 30 times a second.
#include <stddef.h>
#include "bflb_gpio.h"
#include "bflb_mtimer.h"
#include "bflb_sec_trng.h"
#include "bflb_uart.h"
#include "bflb_wdg.h"
#include "board.h"
#include "brain.h"

#define FPGA_BAUD   115200           // src/ctrl_regs.v (BAUD in top.v)
#define XTAL_FIX(b) (b)              // the Nano 20K's BL616 has a 40 MHz crystal, as bl616dk assumes
                                     // (GLB_XTAL_40M), so no 40/26 baud correction (that is for boards
                                     // with a 26 MHz crystal; here it breaks the FPGA link).
#define FAST_BAUD   2000000          // after start-up ('B' command, src/ctrl_regs.v): the FPGA's bit
#define FAST_DIV    37               // time 74.25 MHz / 37 = 2.007 Mbaud (0.3% off); the FPGA returns
                                     // to 115200 by itself after ~2 s without commands
#define FRAME_US    33333            // 30 frames a second
#define REPLY_US    20000            // a register read must answer within this
#define R_SAFE_REG  68               // reduced-flash mode ([0] on)

// Nothing reads the debug console (UART0): the start-up banner and every printf / puts are no-ops (~4 KB saved),
// all wrapped through the linker (CMakeLists.txt: -Wl,--wrap).
int __wrap_printf(const char *fmt, ...) { (void)fmt; return 0; }
int __wrap_puts(const char *s) { (void)s; return 0; }
void __wrap_bl_show_component_version(void) {}
void __wrap_bl_show_chipinfo(void) {}
void __wrap_bl_show_flashinfo(void) {}
// No heap: nothing allocates (the brain's memory is static; checked: no caller of malloc / kmalloc), so the SDK's
// heap set-up does nothing and the TLSF allocator (~2.9 KB) drops out (CMakeLists.txt: -Wl,--wrap). kfree_size
// answers non-zero: the board's heap init traps on an empty heap.
int __wrap_mem_manager_init(void) { return 0; }
int __wrap_mm_register_heap(void) { return 0; }
int __wrap_mm_heap_set_any_alloc_order(const uint32_t *heap_list, size_t count) { (void)heap_list; (void)count; return 0; }
size_t __wrap_kfree_size(uint32_t heap_id) { (void)heap_id; return 1; }
// The start-up banner's chip info (bl_show_chipinfo, same file as its caller: not wrappable) reads the efuse
// device info for printing only (printf is a no-op; the PSRAM code that also reads it is not linked: CONFIG_PSRAM
// off) -- a stub drops the efuse reader and its device table (~1.2 KB).
#include "bflb_efuse.h"
void __wrap_bflb_efuse_get_device_info(bflb_efuse_device_info_type *device_info) {
    for (unsigned i = 0; i < sizeof *device_info; i++) ((uint8_t *)device_info)[i] = 0;
}

static struct bflb_device_s *uart1, *gpio, *wdg;
static uint32_t link_baud = FPGA_BAUD;

static int rx_byte(uint64_t deadline) {
    while (bflb_mtimer_get_time_us() < deadline) {
        int c = bflb_uart_getchar(uart1);
        if (c >= 0) return c;
    }
    return -1;
}
// straight into the TX FIFO: the SDK's putchar reads the millisecond clock per byte -- a 64-bit divide by 1000,
// which our div64.c does by shift-subtract (hundreds of cycles) once the microsecond count passes 2^32 (71.6 min)
#include "hardware/uart_reg.h"
static void tx4(uint8_t c, uint8_t a, uint16_t v) {
    uint8_t m[4] = {c, a, (uint8_t)(v >> 8), (uint8_t)v};
    for (int i = 0; i < 4; i++) {
        while (!(getreg32(uart1->reg_base + UART_FIFO_CONFIG_1_OFFSET) & UART_TX_FIFO_CNT_MASK)) {}
        putreg8(m[i], uart1->reg_base + UART_FIFO_WDATA_OFFSET);
    }
}
static void rx_flush(void) { while (bflb_uart_getchar(uart1) >= 0) {} }

static uint16_t reg_read(uint8_t a) {
    uint16_t v = 0;
    rx_flush();
    tx4('R', a, 0);
    uint64_t dl = bflb_mtimer_get_time_us() + REPLY_US;
    int r0 = rx_byte(dl), r1 = rx_byte(dl), hi = rx_byte(dl), lo = rx_byte(dl);
    if (r0 == 'r' && r1 == a && hi >= 0 && lo >= 0) v = (uint16_t)((hi << 8) | lo);
    return v;
}
static void reg_write(uint8_t a, uint16_t v) { tx4('W', a, v); }
// (at most 8 requests in flight: their 32 reply bytes fill the RX FIFO, which nothing drains while the requests go
// out; more would overrun it and lose replies)
static int reg_read_many(const uint8_t *addrs, int n, uint16_t *out) {
    rx_flush();
    for (int i0 = 0; i0 < n; i0 += 8) {
        int m = n - i0 < 8 ? n - i0 : 8;
        for (int i = i0; i < i0 + m; i++) tx4('R', addrs[i], 0);
        uint64_t dl = bflb_mtimer_get_time_us() + REPLY_US + m * 400;
        for (int i = i0; i < i0 + m; i++) {
            int r0 = rx_byte(dl), r1 = rx_byte(dl), hi = rx_byte(dl), lo = rx_byte(dl);
            if (r0 != 'r' || r1 != addrs[i] || hi < 0 || lo < 0) return -1;
            out[i] = (uint16_t)((hi << 8) | lo);
        }
    }
    return 0;
}

// diagnostics for the beat LED (main loop): the last sample read's result, and failures in a row
static int s_last = 0, s_fails = 0;
static int samples_raw(int16_t *buf, int max, int *drops);
static int samples(int16_t *buf, int max, int *drops) {
    int n = samples_raw(buf, max, drops);
    s_last = n;
    s_fails = n < 0 ? s_fails + 1 : 0;
    return n;
}

// the audio sample stream ('S', src/ctrl_regs.v): 's' drops khi klo, then k samples, high byte first
static int samples_raw(int16_t *buf, int max, int *drops) {
    rx_flush();
    tx4('S', 0, (uint16_t)max);
    uint64_t dl = bflb_mtimer_get_time_us() + REPLY_US;
    int r0 = rx_byte(dl), r1 = rx_byte(dl), hi = rx_byte(dl), lo = rx_byte(dl);
    if (r0 != 's' || r1 < 0 || hi < 0 || lo < 0) return -1;
    int n = (hi << 8) | lo;
    if (n > max) return -1;
    *drops = r1;
    for (int i = 0; i < n; i++) {                   // (a lost byte: give up after 2 ms of silence, not ~180 ms)
        dl = bflb_mtimer_get_time_us() + 2000;      // (2 bytes: 10 us at 2 Mbaud, 174 at 115200)
        int h = rx_byte(dl), l = rx_byte(dl);
        if (h < 0 || l < 0) return -1;
        buf[i] = (int16_t)((h << 8) | l);
    }
    return n;
}
// does the bitstream send samples? (a bitstream with no stream replies 's' with zero samples; only bitstreams that
// predate the 'S' command stay silent)
static int has_stream(void) {
    rx_flush();
    tx4('S', 0, 0);
    uint64_t dl = bflb_mtimer_get_time_us() + REPLY_US;
    int r0 = rx_byte(dl), r1 = rx_byte(dl), hi = rx_byte(dl), lo = rx_byte(dl);
    return r0 == 's' && r1 >= 0 && hi == 0 && lo == 0;
}

// (one answer right after the move to the fast link can be lost, and with it the audio for the whole run: so a few
// tries here, and later probes from the main loop)
static int probe_stream(void) {
    for (int i = 0; i < 10; i++) {
        if (has_stream()) return 1;
        bflb_mtimer_delay_ms(50);
    }
    return 0;
}

static void set_baud(uint32_t b) {
    bflb_uart_feature_control(uart1, UART_CMD_SET_BAUD_RATE, XTAL_FIX(b));
    link_baud = b;
}

// Move the link to FAST_BAUD: the FPGA answers 'b' at the current rate, then switches. If the
// fast link does not answer, go back to 115200 and wait for the FPGA's own fallback.
static void link_fast(void) {
    rx_flush();
    tx4('B', 0, FAST_DIV);
    uint64_t dl = bflb_mtimer_get_time_us() + REPLY_US;
    int r0 = rx_byte(dl), r1 = rx_byte(dl), hi = rx_byte(dl), lo = rx_byte(dl);
    if (r0 != 'b' || r1 != 0 || hi != 0 || lo != FAST_DIV) return;
    bflb_mtimer_delay_us(200);                  // (the reply's stop bit is out; the FPGA switched)
    set_baud(FAST_BAUD);
    rx_flush();
    int ok = 0;                                 // (2 of 3: one answer right after the switch can be lost)
    for (int i = 0; i < 3; i++) ok += reg_read(0x80) == 0x4E56;
    if (ok < 2) {
        set_baud(FPGA_BAUD);
        bflb_mtimer_delay_ms(2500);
        rx_flush();
    }
}

// The full-flash jumper (FPGA 85 to GND: J6 pin 4 wired to a GND pin): status 0x85 bit 15. Fitted, standalone runs without
// forcing reduced-flash mode on. The FPGA needs 8 frames after configuration to settle it, so wait a little first;
// bitstreams without the jumper input read 0 there (reduced flash).
static int full_flash(void) {
    bflb_mtimer_delay_ms(500);
    int n = 0;
    for (int i = 0; i < 3; i++) n += (reg_read(0x85) >> 15) & 1;
    return n >= 2;
}

// A geometry-engine bitstream: status 0x9E bit 15 (the engine's status word; 0 without the engine) -- the brain's
// director then drives the engine (gp_dir.c)
static int is_engine(void) {
    int n = 0;
    for (int i = 0; i < 3; i++) n += (reg_read(0x9E) >> 15) & 1;
    return n >= 2;
}

// Find the FPGA (at whichever rate the link is in) and start the brain from its registers.
static void link_up(void) {
    while (reg_read(0x80) != 0x4E56) {
        bflb_wdg_reset_countervalue(wdg);
        if (link_baud != FPGA_BAUD) set_baud(FPGA_BAUD);   // FPGA reprogrammed / fell back
        bflb_mtimer_delay_ms(200);
    }
    // the fast link, a few tries (at 115200 the audio stream can't keep up: a few frames a second)
    for (int i = 0; i < 3 && link_baud == FPGA_BAUD; i++) {
        bflb_wdg_reset_countervalue(wdg);
        link_fast();
    }
}

// The watchdog: a brain that stops running its frames (a hang, a fault) restarts after 8 s instead of leaving the
// picture frozen. The 32 kHz clock / 32: 1 ms a count.
static void init_wdg(void) {
    struct bflb_wdg_config_s cfg = {.clock_source = WDG_CLKSRC_32K, .clock_div = 31, .comp_val = 8000,
                                    .mode = WDG_MODE_RESET};
    wdg = bflb_device_get_by_name("watchdog0");
    bflb_wdg_stop(wdg);
    bflb_wdg_init(wdg, &cfg);
    bflb_wdg_start(wdg);
}

static void init_uart(void) {
    gpio = bflb_device_get_by_name("gpio");
    // JTAG lines to the FPGA (GPIO10, 12, 14, 16) left floating: the FPGA must not see stray edges
    const uint8_t jtag[4] = {GPIO_PIN_10, GPIO_PIN_12, GPIO_PIN_14, GPIO_PIN_16};
    for (int i = 0; i < 4; i++) bflb_gpio_init(gpio, jtag[i], GPIO_INPUT | GPIO_FLOAT | GPIO_SMT_EN);
    bflb_gpio_uart_init(gpio, GPIO_PIN_11, GPIO_UART_FUNC_UART1_TX);
    bflb_gpio_uart_init(gpio, GPIO_PIN_13, GPIO_UART_FUNC_UART1_RX);
    struct bflb_uart_config_s cfg = {
        .baudrate = XTAL_FIX(FPGA_BAUD),
        .direction = UART_DIRECTION_TXRX,
        .data_bits = UART_DATA_BITS_8,
        .stop_bits = UART_STOP_BITS_1,
        .parity = UART_PARITY_NONE,
        .bit_order = UART_LSB_FIRST,
        .flow_ctrl = 0,
        .tx_fifo_threshold = 7,
        .rx_fifo_threshold = 7,
    };
    uart1 = bflb_device_get_by_name("uart1");
    bflb_uart_init(uart1, &cfg);
}

static brain_t brain;

#ifdef NV_PAD_KB
// (a size test: NV_PAD_KB=64 in the environment links this much constant data into the image; the brain halts at
// start-up unless its first and last bytes read back, so a running padded image proves the secondary boot loaded
// the whole image)
__attribute__((used)) static const volatile uint8_t nv_pad[NV_PAD_KB * 1024] = {0x5A, [NV_PAD_KB * 1024 - 1] = 0xA5};
#endif
// the brain's seed: the security engine's true random generator, mixed with the timer (its value alone at this point
// varies little from one power-up to the next); the timer alone if the generator fails
static uint32_t boot_seed(void) {
    uint32_t t = 0;
    if (bflb_trng_readlen((uint8_t *)&t, sizeof t) != 0) t = 0;
    return (t ^ (uint32_t)bflb_mtimer_get_time_us()) | 1;
}
// Find the FPGA and start the brain from its registers. Reduced-flash mode goes on the moment the link is up; the
// jumper is read afterwards (the FPGA needs a few frames to settle it), and fitted, the register goes back as it was.
// Returns whether reduced flash is forced on.
static int start_brain(brain_io_t *io) {
    link_up();
    uint16_t s0 = reg_read(R_SAFE_REG);
    reg_write(R_SAFE_REG, s0 | 1);
    io->samples = probe_stream() ? samples : 0;
    bflb_wdg_reset_countervalue(wdg);
    brain_init(&brain, io, boot_seed(), 1);
    brain.engine = is_engine();
    bflb_wdg_reset_countervalue(wdg);
    int force = !full_flash();
    if (!force) { brain.shadow[R_SAFE_REG] = s0; reg_write(R_SAFE_REG, s0); }
    brain_take_over(&brain, force);             // standalone: reduced-flash mode on, unless the jumper is fitted
    return force;
}

int main(void) {
#ifdef NV_PAD_KB
    if (nv_pad[0] != 0x5A || nv_pad[NV_PAD_KB * 1024 - 1] != 0xA5) for (;;) {}   // (the pad not loaded: never start)
#endif
    // (no board_init(): this SDK runs the board set-up through SYSINIT before main; board_init() is
    // only a deprecation notice)
    init_wdg();
    init_uart();
    // wait for the FPGA (it configures itself from its flash at power-up), then the fast link
    brain_io_t io = {reg_read, reg_write, reg_read_many, 0};
    int force = start_brain(&io);
    uint64_t next = bflb_mtimer_get_time_us();
    int fails = 0, probes = 0, safe_n = 0;
    while (1) {
        bflb_wdg_reset_countervalue(wdg);
        if (brain_frame(&brain) < 0) {
            // link lost (FPGA reprogrammed?): wait for it, then start over from its registers
            if (++fails > 30) {
                force = start_brain(&io);                          // (the bitstream may have changed)
                fails = 0;
            }
        } else fails = 0;
        // reduced flash: written again every second (a write that got lost, an FPGA that reloaded unnoticed)
        if (force && ++safe_n >= 30) {
            safe_n = 0;
            reg_write(R_SAFE_REG, brain.shadow[R_SAFE_REG] | 1);
        }
        // the beat LED (mailbox 0x70 high byte, bit 7) as a diagnostic while the audio is not flowing:
        // slow blink = no stream, fast blink = sample reads failing, steady = stream but no samples
        {
            static uint32_t fr = 0; fr++;
            int on = -1;
            if (!brain.io.samples) on = (fr / 15) & 1;
            else if (s_fails > 3) on = (fr / 4) & 1;
            else if (s_last == 0) on = 1;
            if (on >= 0) reg_write(0x70, on ? 0xFF00 : 0);
        }
        if (!brain.io.samples && ++probes >= 150) {                 // no stream yet: look again every ~5 s
            probes = 0;
            if (has_stream()) brain.io.samples = io.samples = samples;
        }
        next += FRAME_US;
        uint64_t now = bflb_mtimer_get_time_us();
        if (now > next + 500000) next = now;     // fell far behind: don't try to catch up
        while (bflb_mtimer_get_time_us() < next) {}
    }
}
