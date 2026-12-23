// The per-frame "brain" (drift, modulation, activity governor, curator, music analysis, the geometry director) --
// portable C, checked frame by frame against a Python reference model during development. The platform supplies
// register access; brain_frame() is called 30x a second. See the wiki page Brain.
#pragma once
#include "gp_dir.h"
#include <stdint.h>
#include "music.h"
#include "audio.h"
#include "attr_search.h"
#include "spectral.h"
#include "tone.h"
#include "beat.h"
#include "metre.h"
#include "ca_search.h"
#include "osc.h"

typedef struct {
    uint16_t (*read)(uint8_t addr);
    void     (*write)(uint8_t addr, uint16_t value);
    // read n registers in one exchange (out[i] = value of addrs[i]); returns 0 on success
    int      (*read_many)(const uint8_t *addrs, int n, uint16_t *out);
    // the audio sample stream ('S', src/audio_tap.v): take up to max waiting samples into buf; returns how many,
    // or -1 on a link error; *drops = the board's count of samples lost (wraps at 256). NULL: the bitstream has
    // no stream (the audio status words come from the FPGA's own analysis)
    int      (*samples)(int16_t *buf, int max, int *drops);
} brain_io_t;

#define BRAIN_NREG 128
#define CUR_ARCHIVE 8                 // curator: remembered good states
#define CUR_NREG 96                   // registers a snapshot keeps (the FPGA's control registers; 78 / 90 / 91: the mirror)
#define CUR_MAXQ 32                   // discrete restores pending
#define BRAIN_MAXENT 192              // room for drift entries (N_ENT in brain_tables.h; brain.c checks at compile time
                                      // that N_ENT fits, as goal_act / goal_tgt are sized by it)

typedef struct {
    brain_io_t io;
    int      gen_ok;                  // the bitstream has the automaton's generations family
    uint16_t shadow[BRAIN_NREG];      // the host's view of every control register (bases, routes ...)
    uint8_t  dirty[BRAIN_NREG];
    uint16_t board[BRAIN_NREG];       // what was last written to the board
    uint8_t  board_known[BRAIN_NREG];
    uint16_t drift_cfg;               // R_DRIFT as found (restored by brain_hand_back)
    int      drift_on;
    // drift
    int      walker_idx[4], walker_tgt[4], walker_act[4];
    int      fcnt, jcnt;
    int      sections, last_sections, loud;   // music link (from music below)
    music_t  music;                    // tempo, novelty, sections, energy
    audio_t  audio;                    // audio features from the sample stream
    attr_search_t attr;                // attractor search: parameter sets drift walks a..d towards
    tone_t   tone;                     // calm .. intense music (tone.c)
    spectral_t spec;                   // spectral music features (sources 21..28), with the sample stream
    ca_search_t ca;                    // CA rule discovery: rules drift's rule jumps draw from
    int      spec_on, spec_src[SP_NSRC];
    beat_t  *beat;                     // beat tracker (state in Wi-Fi RAM on the BL616: brain.c) from the raw audio (beat.c), with the sample stream
    int      bt_on;
    int      bs_n, bs_int, bs_run;   // beat steadiness: frames since a beat, interval (x 256), evenly spaced beats in a row
    int      beat_ok, beat_now, jsec, jtim, jwait, bprev;   // drift's jumps wait for the beat: pending from section changes / the timer
    metre_t  metre;                    // bars and phrases (metre.c; fed while the beat tracker runs)
    int      bar_ok, down_now, phrase_now, mt_bass, jstats[4];   // bars usable, downbeat / phrase start now, bass; jump counts
    int      dS, dL, d_quiet, d_armed, d_cool, drops;            // musical drops (brain.c drop_watch)
    int      tr_pulse, tr_onb;                 // Truchet width pulse on the beat
    uint32_t g_rng; int g_t, g_v, g_dir, gust_b;   // turbulence gusts (gust_b < 0: none)
    int mc_n, mc_int, mc_ph, mc_par, mc_env, mc_sp, mc_ax;   // music camera (mc_sp / mc_ax < 0: none)
    int      p_lvl, p_on;                      // portrait steering level (calm .. intense), active
    int      p_env, p_lf, p_ls, p_nz, p_short, p_lvl_in, p_tn;   // its onset envelope, loudness fast / slow, noisiness, window, tonality
    int      ab, ab_got;   // the attractor light's boost (x 256) and the points drawn last frame (status 0x9D)
    int      audio_drops;
    uint32_t rng;
    // modulation
    int32_t  lx, ly, lz;
    uint16_t ph1, ph2;
    osc_t    osc;                     // coupled oscillators (osc.c): sources 29..31
    uint8_t  out_w[BRAIN_NREG];       // last output of the wrap (palette) targets
    uint8_t  out_known[BRAIN_NREG];
    // activity governor
    int      gov_level, t_off, sat_cnt;
    int      t_up, hi_cnt, gsig_known;    // the generations guard (brain.c gen_guard)
    uint32_t gsig;
    int      last_gen, have_gen;
    // external control (src/panel.v; unused in this release): registers set by hand stay put for held[] frames;
    // mailbox cache
    uint16_t held[BRAIN_NREG];
    int      drift_enabled, frozen, run_before_freeze, panel_present;
    uint16_t mb[16];
    uint8_t  mb_known[16];
    // curator: restarts exploration from remembered good states when the picture stalls
    int      cur_on;
    uint32_t cur_rng;
    int      cur_fcnt, cur_qsum, cur_rsum, cur_ssum, cur_dull, cur_good, cur_good_qsum, cur_cool, cur_since_store, cur_flat, cur_last_escape;
    int      cur_n, cur_next_id, cur_returned_to, cur_since_return;     // returned_to -1: none
    struct { uint16_t regs[CUR_NREG]; int q, id; } cur_arch[CUR_ARCHIVE];
    uint8_t  cur_qreg[CUR_MAXQ];
    uint16_t cur_qval[CUR_MAXQ];
    int      cur_qn, cur_qtick;
    uint8_t  goal_act[BRAIN_MAXENT];  // drift goals set by a return (walked before random targets)
    int      goal_tgt[BRAIN_MAXENT];
    uint32_t cur_escapes, cur_returns, cur_stores, cur_forgotten;
    // novelty: jumps away from recently visited settings, kicks out of a stuck look
    int      nov_on, nov_n, nov_since, nov_fcnt, nov_stuck, nov_cool, nov_has_anchor;
    int      nov_sum[4], nov_anchor[4], nov_ssum;
    uint16_t nov_arch[16][28];        // (NOV_N x the curator's discrete registers)
    uint16_t nov_sh0[BRAIN_NREG], nov_shc[3][BRAIN_NREG];   // (the NOV_K candidates)
    uint8_t  nov_d0[BRAIN_NREG], nov_dc[3][BRAIN_NREG];
    uint32_t nov_jumps, nov_kicks;
    // the learned map: per hashed register + value, the deviation of
    // the picture's quality from the overall mean (1/16 contrast) and how often it was seen
    int      lrn_on, lrn_gm, lrn_gm_set, lrn_settle, lrn_fade;
    int16_t  lrn_dev[1024];
    uint8_t  lrn_cnt[1024];
    uint32_t lrn_vetoes, lrn_learned, lrn_skips;
    int      cur_q_dull, nov_kicks_ok;     // (set by energy)
    // energy: calm .. intense chapters
    int      en_on, en_e, en_tgt, en_hold, en_eff, en_calm, en_fcnt, en_gov_f, en_jscale, en_spd, en_jskip;
    uint32_t en_rng, en_targets;
    uint32_t gl_rng; int gl_t, gl_open;   // glitch seasons
    // counters
    uint32_t frames, writes, errors;
    int      engine;                  // a geometry-engine bitstream (status 0x9E bit 15, main.c): the director runs
    gpd_t    gpd;                     // the geometry director (gp_dir.c)
} brain_t;

// read every control register into the shadow; returns 0 on success
int  brain_init(brain_t *b, const brain_io_t *io, uint32_t seed, int drift_on);
// switch off the FPGA's own drift, governor and modulation routes (the brain owns them now);
// force_safe: also put the board into reduced-flash mode (the BL616 runs standalone, and the
// FPGA counts any talking device as a host, which would switch its automatic reduced flash off)
void brain_take_over(brain_t *b, int force_safe);
void brain_hand_back(brain_t *b);
// one frame; returns the number of register writes, or -1 on a link error
int  brain_frame(brain_t *b);
// a setting changed by hand: the shadow takes it, a walker on it lets go, and with hold > 0 drift
// leaves it alone for that many frames (the external-control interface)
void brain_host_write(brain_t *b, uint8_t a, uint16_t v, int hold);
