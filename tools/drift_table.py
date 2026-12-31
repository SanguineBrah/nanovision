"""The drift table: the settings the walkers glide (continuous), the curated automaton rules and the
modulation sources a jump may pick. tools/host_drift.py and tools/gen_brain_tables.py (which writes
firmware/bl616_brain/brain_tables.h) read it from here; the two brains share it.

ENTRIES: (zero_clamp, group, signed, register, shift, width, step, lo, hi), one per setting, by index.
Groups: 0 colour, 1 feedback, 2 texture, 3 motion, 4 rule, 5 glitch. Zero-clamp: an unsigned setting whose
range starts below 0 rests at 0 while its target is below it (the glitch amount: off about half the time).
Register fields: tools/regfields.py. Append only: the brains and tools refer to entries by index.
"""

ENTRIES = [
    (0, 0, 0, 16, 0, 8, 1, 8, 90),               # 0: pal_step
    (0, 0, 0, 17, 0, 8, 1, 0, 255),              # 1: pal_offset
    (0, 0, 1, 18, 0, 8, 1, -3, 3),               # 2: pal_speed
    (0, 0, 0, 20, 0, 8, 1, 0, 255),              # 3: pal_phase_r
    (0, 0, 0, 21, 0, 8, 1, 0, 255),              # 4: pal_phase_g
    (0, 0, 0, 22, 0, 8, 1, 0, 255),              # 5: pal_phase_b
    (0, 1, 0, 12, 0, 8, 1, 60, 230),             # 6: fb_mix
    (0, 1, 0, 13, 0, 8, 1, 140, 250),            # 7: fb_decay
    (0, 1, 1, 14, 0, 8, 1, -30, 20),             # 8: fb_zoom
    (0, 1, 1, 15, 0, 8, 1, -30, 30),             # 9: fb_rot
    (0, 1, 1, 27, 0, 8, 1, -20, 20),             # 10: fb_tx
    (0, 1, 1, 28, 0, 8, 1, -20, 20),             # 11: fb_ty
    (0, 1, 0, 29, 0, 8, 1, 0, 8),                # 12: fb_shift
    (0, 1, 1, 30, 0, 8, 1, -80, 80),             # 13: fb_cx
    (0, 1, 1, 31, 0, 8, 1, -80, 80),             # 14: fb_cy
    (0, 2, 0, 46, 0, 8, 1, 0, 255),              # 15: nf_w64
    (0, 2, 0, 47, 0, 8, 1, 0, 200),              # 16: nf_w32
    (0, 2, 0, 48, 0, 8, 1, 0, 150),              # 17: nf_w16
    (0, 2, 0, 49, 0, 8, 1, 0, 100),              # 18: nf_w8
    (0, 2, 0, 50, 0, 8, 1, 0, 80),               # 19: nf_white
    (0, 2, 0, 51, 0, 8, 1, 5, 120),              # 20: nf_drift
    (0, 2, 0, 53, 0, 8, 1, 0, 220),              # 21: nf_gate
    (0, 2, 1, 54, 0, 8, 1, -100, 100),           # 22: nf_thresh
    (0, 2, 1, 55, 0, 8, 1, -120, 120),           # 23: nf_mix
    (0, 2, 1, 56, 0, 8, 1, -60, 60),             # 24: nf_decay
    (0, 2, 0, 5, 0, 16, 4, 0, 600),              # 25: noise
    (1, 2, 0, 62, 0, 8, 1, -100, 60),            # 26: pic_weight (rests at 0 ~5/8; max 60: heavier runs flat)
    (0, 3, 1, 32, 8, 8, 1, -110, 110),           # 27: mod_0_depth
    (0, 3, 1, 33, 8, 8, 1, -110, 110),           # 28: mod_1_depth
    (0, 3, 1, 34, 8, 8, 1, -110, 110),           # 29: mod_2_depth
    (0, 3, 1, 35, 8, 8, 1, -110, 110),           # 30: mod_3_depth
    (0, 3, 1, 36, 8, 8, 1, -110, 110),           # 31: mod_4_depth
    (0, 3, 1, 40, 8, 8, 1, -110, 110),           # 32: mod_5_depth
    (0, 3, 1, 41, 8, 8, 1, -110, 110),           # 33: mod_6_depth
    (0, 3, 1, 42, 8, 8, 1, -110, 110),           # 34: mod_7_depth
    (0, 3, 1, 43, 8, 8, 1, -110, 110),           # 35: mod_8_depth
    (0, 3, 1, 44, 8, 8, 1, -110, 110),           # 36: mod_9_depth
    (0, 3, 1, 45, 8, 8, 1, -110, 110),           # 37: mod_10_depth
    (0, 3, 1, 66, 8, 8, 1, -110, 110),           # 38: mod_11_depth
    (0, 3, 0, 25, 0, 16, 4, 40, 600),            # 39: lfo1_rate
    (0, 3, 0, 26, 0, 16, 2, 20, 300),            # 40: lfo2_rate
    (0, 3, 0, 24, 0, 4, 1, 1, 4),                # 41: lorenz_speed
    (1, 5, 0, 69, 0, 8, 1, -48, 48),             # 42: glitch_amount
    (0, 5, 0, 70, 0, 8, 1, 0, 255),              # 43: glitch_col_xor
    (0, 5, 0, 70, 8, 8, 1, 0, 255),              # 44: glitch_row_xor
    (0, 5, 0, 71, 8, 8, 1, 0, 255),              # 45: glitch_data_xor
    (0, 5, 0, 72, 8, 8, 1, 0, 127),              # 46: glitch_depth
    (1, 1, 0, 73, 0, 8, 1, -64, 96),             # 47: fb_turb (rests at 0 ~40 %)
    (0, 1, 0, 73, 8, 8, 1, 6, 110),              # 48: fb_turb_scale
    (0, 1, 0, 74, 0, 8, 1, 0, 40),               # 49: fb_turb_speed
    (0, 1, 1, 74, 8, 8, 1, 0, 70),               # 50: fb_filter (0 .. 70: blur only -- sharpening every frame reads as noise soup)
    (0, 3, 1, 75, 8, 8, 1, -110, 110),           # 51: mod_turb_depth
    (0, 3, 1, 76, 8, 8, 1, -50, 50),             # 52: mod_filter_depth (+-50: the base is -40..70)
    (1, 5, 0, 83, 0, 8, 1, -48, 48),             # 53: oglitch_amount (rests at 0 about half the time)
    (1, 2, 0, 65, 0, 8, 1, -32, 160),            # 54: attr_light (rests at 0 ~17 %: off more often, the picture goes flat)
    (0, 2, 0, 65, 8, 8, 1, 128, 255),            # 55: attr_density (128+: sparser clouds run flat)
    (0, 2, 1, 79, 0, 8, 1, -128, 127),           # 56: attr_a
    (0, 2, 1, 79, 8, 8, 1, -128, 127),           # 57: attr_b
    (0, 2, 1, 80, 0, 8, 1, -128, 127),           # 58: attr_c
    (0, 2, 1, 80, 8, 8, 1, -128, 127),           # 59: attr_d
    (0, 4, 0, 7, 0, 10, 1, 10, 40),              # 60: gov_lo
    (0, 2, 0, 85, 0, 3, 1, 1, 3),                # 61: attr_motion (1..3: faster smears the shape)
    (0, 3, 1, 67, 8, 8, 1, -110, 110),           # 62: mod_oglitch_depth
    (0, 2, 0, 89, 0, 2, 1, 0, 3),                # 63: attr_family (de Jong, Clifford, IFS, IFS + sine)
    (1, 1, 0, 89, 4, 2, 1, -2, 2),               # 64: mirror (display; off ~3/5 of the time)
    (1, 1, 0, 88, 8, 1, 1, -1, 1),               # 65: fb_erode (thermal erosion, on ~1/3 of the time)
    (0, 1, 0, 88, 0, 8, 1, 0, 40),               # 66: fb_talus
    (0, 3, 0, 89, 8, 8, 1, 30, 210),             # 67: mirror_axis (cells 60 .. 420)
    (1, 1, 0, 90, 0, 6, 1, -30, 36),             # 68: mirror_strip (bookmatch repeats, 16 px steps; off ~30/67)
    (1, 3, 0, 90, 6, 3, 1, -3, 4),               # 69: mirror_tilt (off ~3/8; above 4 the shear limit flattens it)
    (0, 3, 0, 90, 9, 1, 1, 0, 1),                # 70: mirror_tilt_dir
    (1, 3, 0, 90, 10, 3, 1, -6, 7),              # 71: mirror_wave (off ~6/14)
    (0, 3, 0, 90, 13, 3, 1, 0, 7),               # 72: mirror_wave_freq
    (0, 3, 0, 77, 0, 4, 1, 0, 15),               # 73: osc_speed (coupled oscillators, brain side)
    (0, 3, 0, 77, 4, 4, 1, 0, 10),               # 74: osc_spread (0..10: above it they rarely lock)
    (0, 3, 0, 77, 8, 4, 1, 0, 15),               # 75: osc_coupling
    (0, 3, 0, 77, 12, 1, 1, 0, 1),               # 76: osc_kick
    (1, 3, 0, 78, 0, 4, 1, -6, 12),              # 77: mirror_phase_amp (1/8 strips; off ~6/19)
    (0, 3, 0, 78, 4, 3, 1, 1, 6),                # 78: mirror_phase_period (64 .. 2048 lines)
    (0, 3, 0, 78, 7, 2, 1, 0, 3),                # 79: mirror_phase_shape (sine .. square)
    (1, 3, 0, 78, 9, 4, 1, -8, 15),              # 80: mirror_phase_scroll (still ~9/24)
    (0, 3, 0, 78, 13, 3, 1, 0, 7),               # 81: mirror_phase (base, 1/4 strips)
    (0, 3, 1, 91, 0, 5, 1, -16, 15),             # 82: mirror_shift (16 px, signed)
    (0, 0, 0, 91, 5, 2, 1, 0, 3),                # 83: mirror_tint_kind
    (1, 0, 0, 91, 7, 3, 1, -5, 7),               # 84: mirror_tint (off ~5/13)
    (1, 2, 0, 89, 2, 1, 1, -2, 1),               # 85: attr_portrait (music phase portrait; on ~1/4)
    (1, 2, 0, 23, 0, 2, 1, -11, 3),              # 86: truchet (style; off ~12/15: more often is too frequent)
    (0, 3, 0, 23, 2, 2, 1, 0, 2),                # 87: truchet_tile
    (0, 3, 0, 23, 4, 2, 1, 0, 3),                # 88: truchet_width
    (0, 3, 0, 23, 6, 2, 1, 0, 3),                # 89: truchet_bit
    (0, 3, 0, 23, 8, 1, 1, 0, 1),                # 90: truchet_alt
    (0, 3, 0, 23, 9, 2, 1, 0, 3),                # 91: truchet_fade
    (0, 3, 0, 23, 11, 2, 1, 0, 2),               # 92: truchet_src
    (1, 2, 0, 89, 3, 1, 1, -2, 1),               # 93: attr_portrait_manual (off = from the music ~3/4)
    (0, 2, 0, 89, 6, 2, 1, 1, 2),                # 94: attr_portrait_lp (~500 / ~250 Hz; never raw or 120 Hz)
    (1, 4, 0, 92, 0, 1, 1, -2, 1),               # 95: ruleb (on ~1/4)
    (0, 4, 0, 92, 1, 1, 1, 0, 1),                # 96: ruleb_pic
    (0, 4, 0, 92, 2, 1, 1, 0, 1),                # 97: ruleb_family
    (0, 4, 0, 92, 3, 6, 1, 1, 5),                # 98: ruleb_thresh
    (0, 4, 0, 92, 9, 6, 1, 2, 8),                # 99: ruleb_birth_hi
    (0, 4, 0, 93, 0, 6, 1, 1, 4),                # 100: ruleb_surv_lo
    (0, 4, 0, 93, 6, 6, 1, 3, 8),                # 101: ruleb_surv_hi
    (0, 4, 0, 94, 0, 8, 4, 40, 200),             # 102: ruleb_pic_thresh
    (1, 1, 0, 95, 0, 1, 1, -2, 1),               # 103: loc_blend (on ~1/4)
    (0, 1, 0, 95, 1, 3, 1, 2, 4),                # 104: loc_mode (add-wrap, xor, difference)
    (0, 1, 0, 95, 4, 2, 1, 0, 2),                # 105: loc_src
    (0, 1, 0, 95, 6, 8, 4, 64, 224),             # 106: loc_thresh
    (1, 1, 0, 27, 8, 4, 1, -15, 15),             # 107: turb_meander (on ~1/2; ~3/4 made more flat, fewer rich pictures)
    (0, 1, 0, 27, 12, 4, 1, 1, 12),              # 108: turb_meander_scale
    (1, 1, 0, 28, 8, 1, 1, -1, 1),               # 109: turb_storm (on ~1/3)
    (0, 1, 0, 28, 9, 2, 1, 0, 0),                # 110: turb_storm_src: the field only (picture / automaton maps vary cell to cell: shears and bends scramble into noise soup)
    (0, 1, 0, 28, 11, 1, 1, 0, 1),               # 111: turb_storm_inv
    (0, 1, 0, 28, 12, 4, 1, 2, 12),              # 112: turb_storm_thresh
    (1, 1, 0, 77, 13, 2, 1, -5, 3),              # 113: turb_gust (brain; on ~1/3; ~3/5 made more flat, fewer rich pictures)
    (1, 1, 0, 29, 8, 1, 1, -1, 1),               # 114: dof (on ~1/3)
    (0, 1, 0, 29, 9, 2, 1, 0, 3),                # 115: dof_src
    (0, 1, 0, 29, 11, 2, 1, 0, 3),               # 116: dof_depth
    (0, 1, 0, 30, 8, 8, 2, 0, 255),              # 117: dof_focus (glides: focus pulls)
    (1, 1, 0, 31, 8, 2, 1, -5, 3),               # 118: dr_mode (on ~1/3: mirror, floor, geometry ~1/9 each)
    (0, 1, 0, 31, 10, 1, 1, 0, 1),               # 119: dr_side
    (0, 1, 1, 31, 11, 5, 1, -12, 12),            # 120: dr_speed (-12 .. 12 / 8 rows a frame)
    (0, 1, 0, 24, 4, 8, 4, 64, 192),             # 121: dr_axis (1/4 .. 3/4 of the height)
    (1, 1, 0, 11, 8, 1, 1, -1, 1),               # 122: m7 (on ~1/3; the tilt glides in / out)
    (0, 1, 1, 12, 8, 8, 1, -64, 96),             # 123: m7_tilt (-64 .. 96: floors more often)
    (0, 1, 0, 13, 8, 8, 2, 40, 220),             # 124: m7_horizon
    (0, 1, 0, 11, 9, 2, 1, 0, 2),                # 125: m7_cap (x3: by hand only)
    (0, 1, 0, 11, 11, 1, 1, 0, 1),               # 126: m7_fog
    (0, 1, 0, 24, 12, 2, 1, 0, 3),               # 127: dr_depth
    (0, 1, 0, 11, 12, 1, 1, 0, 0),               # 128: R_FB [12], unused (held at 0; kept so the indices after it stay put)
    (1, 1, 0, 64, 3, 1, 1, -1, 1),               # 129: dr_corridor (~1/3 of floors)
    (1, 1, 0, 64, 4, 2, 1, -2, 3),               # 130: dr_ripple (on ~1/2)
    (0, 1, 0, 64, 6, 2, 1, 0, 3),                # 131: dr_ripple_len
    (1, 1, 0, 64, 8, 1, 1, -1, 1),               # 132: dr_dark (~1/3)
    (0, 1, 0, 64, 9, 1, 1, 0, 1),                # 133: dr_kind
    (1, 1, 0, 64, 10, 2, 1, -1, 3),              # 134: dr_music (brain; on ~3/5)
    (0, 1, 1, 64, 12, 4, 1, -7, 7),              # 135: dr_travel (drum: -2..2 parked, else travelling)
    (1, 2, 0, 85, 4, 1, 1, 0, 1),                # 136: attr_mandala (family bit 2, on 1/2: dot mandalas ~1/4, flames ~1/4)
]

# curated rules for jumps: (shape, radius, states, threshold)
RULES = [
    (0, 1, 14, 1), (0, 1, 8, 1), (0, 1, 5, 1), (0, 1, 16, 1),
    (1, 1, 3, 3), (1, 1, 4, 2), (1, 1, 5, 2), (1, 1, 6, 2),
    (1, 1, 8, 3), (1, 1, 10, 2), (1, 1, 4, 3), (0, 2, 3, 5),
    (1, 2, 3, 10), (0, 2, 5, 3), (1, 2, 8, 5), (1, 3, 8, 5),
    (0, 3, 5, 4), (0, 3, 2, 10), (3, 2, 6, 6), (3, 3, 4, 9),
    (2, 3, 5, 3), (2, 2, 6, 2), (1, 1, 5, 2),
]

# modulation sources a jump may pick (none, Lorenz x / y / z, LFO1 / 2, activity, brightness, roughness,
# contrast, tempo ramp / wave, novelty, energy, feedback structure governor; numbers: regfields.SOURCES)
MSRC = [0, 1, 2, 3, 4, 5, 6, 8, 14, 15, 16, 17, 18, 19, 20]
