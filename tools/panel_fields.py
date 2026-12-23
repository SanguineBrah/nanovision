# Field numbers of the brain's external-control interface (src/panel.v's 'F' command; unused in this release):
# a controller sets one setting by number and the brain does the read-modify-write. APPEND ONLY: a controller's
# firmware is built against these numbers, so never reorder, reuse or delete an entry (retire one by renaming it
# "_retired_<name>"; the brain ignores it). Numbers 0..255; new settings are added at the end.
PANEL_FIELDS = [
    "run",                         # 0
    "states",                      # 1
    "threshold",                   # 2
    "shape",                       # 3
    "radius",                      # 4
    "fb_gov_enable",               # 5
    "fb_gov_rate",                 # 6
    "fb_gov_max",                  # 7
    "fb_gov_contrast",             # 8
    "fb_gov_margin",               # 9
    "glitch_amount",               # 10
    "glitch_band",                 # 11
    "glitch_timing_sel",           # 12
    "glitch_address",              # 13
    "glitch_data",                 # 14
    "glitch_timing",               # 15
    "glitch_slip",                 # 16
    "glitch_col_xor",              # 17
    "glitch_row_xor",              # 18
    "glitch_addr_crush",           # 19
    "glitch_data_crush",           # 20
    "glitch_rotate",               # 21
    "glitch_data_xor",             # 22
    "oglitch_amount",              # 23
    "oglitch_band",                # 24
    "oglitch_slip",                # 25
    "oglitch_hold",                # 26
    "oglitch_colour",              # 27
    "oglitch_pixel",               # 28
    "oglitch_trigger",             # 29
    "oglitch_crush",               # 30
    "oglitch_pix",                 # 31
    "oglitch_rotate",              # 32
    "oglitch_xor",                 # 33
    "safe_mode",                   # 34
    "safe_auto",                   # 35
    "drift_enable",                # 36
    "drift_auto",                  # 37
    "drift_music",                 # 38
    "drift_colour",                # 39
    "drift_feedback",              # 40
    "drift_texture",               # 41
    "drift_motion",                # 42
    "drift_rule",                  # 43
    "drift_glitch",                # 44
    "drift_speed",                 # 45
    "drift_jumps",                 # 46
    "frame_div",                   # 47
    "noise",                       # 48
    "pal_step",                    # 49
    "pal_offset",                  # 50
    "pal_speed",                   # 51
    "pal_freq_r",                  # 52
    "pal_freq_g",                  # 53
    "pal_freq_b",                  # 54
    "pal_phase_r",                 # 55
    "pal_phase_g",                 # 56
    "pal_phase_b",                 # 57
    "sdram_rd_sel",                # 58
    "sdram_auto",                  # 59
    "fb_enable",                   # 60
    "fb_mode",                     # 61
    "fb_dither",                   # 62
    "smooth",                      # 63
    "fb_mix",                      # 64
    "fb_decay",                    # 65
    "fb_zoom",                     # 66
    "fb_rot",                      # 67
    "fb_tx",                       # 68
    "fb_ty",                       # 69
    "fb_shift",                    # 70
    "fb_cx",                       # 71
    "fb_cy",                       # 72
    "fb_turb",                     # 73
    "fb_turb_scale",               # 74
    "fb_turb_speed",               # 75
    "attr_light",                  # 76
    "attr_density",                # 77
    "attr_a",                      # 78
    "attr_b",                      # 79
    "attr_c",                      # 80
    "attr_d",                      # 81
    "attr_motion",                 # 82
    "ca_family",                   # 83
    "gen_birth_hi",                # 84
    "gen_surv_lo",                 # 85
    "gen_surv_hi",                 # 86
    "_retired_phys_light",             # 87 (physarum removed)
    "_retired_phys_agents",            # 88 (physarum removed)
    "_retired_phys_sensor_angle",      # 89 (physarum removed)
    "_retired_phys_turn",              # 90 (physarum removed)
    "_retired_phys_sensor_dist",       # 91 (physarum removed)
    "_retired_phys_speed",             # 92 (physarum removed)
    "fb_filter",                   # 93
    "fb_erode",                    # 94
    "fb_talus",                    # 95
    "nf_w64",                      # 96
    "nf_w32",                      # 97
    "nf_w16",                      # 98
    "nf_w8",                       # 99
    "nf_white",                    # 100
    "nf_drift",                    # 101
    "nf_seed",                     # 102
    "nf_inject",                   # 103
    "nf_nbhd",                     # 104
    "nf_show",                     # 105
    "nf_local_src",                # 106
    "pic_weight",                  # 107
    "pic_channel",                 # 108
    "pic_invert",                  # 109
    "nf_grad64",                   # 110
    "nf_grad32",                   # 111
    "nf_grad16",                   # 112
    "nf_grad8",                    # 113
    "nf_gate",                     # 114
    "nf_thresh",                   # 115
    "nf_mix",                      # 116
    "nf_decay",                    # 117
    "audio_agc",                   # 118
    "audio_gain",                  # 119
    "beat_sens",                   # 120
    "audio_gate",                  # 121
    "gov_enable",                  # 122
    "gov_lo",                      # 123
    "gov_hi",                      # 124
    "gov_rate",                    # 125
    "lorenz_speed",                # 126
    "lfo1_rate",                   # 127
    "lfo2_rate",                   # 128
    "mod_pal_offset_src",          # 129
    "mod_pal_offset_depth",        # 130
    "mod_pal_step_src",            # 131
    "mod_pal_step_depth",          # 132
    "mod_pal_phase_r_src",         # 133
    "mod_pal_phase_r_depth",       # 134
    "mod_pal_phase_g_src",         # 135
    "mod_pal_phase_g_depth",       # 136
    "mod_pal_phase_b_src",         # 137
    "mod_pal_phase_b_depth",       # 138
    "mod_noise_src",               # 139
    "mod_noise_depth",             # 140
    "mod_threshold_src",           # 141
    "mod_threshold_depth",         # 142
    "mod_states_src",              # 143
    "mod_states_depth",            # 144
    "mod_fb_zoom_src",             # 145
    "mod_fb_zoom_depth",           # 146
    "mod_fb_rot_src",              # 147
    "mod_fb_rot_depth",            # 148
    "mod_fb_tx_src",               # 149
    "mod_fb_tx_depth",             # 150
    "mod_fb_ty_src",               # 151
    "mod_fb_ty_depth",             # 152
    "mod_fb_cx_src",               # 153
    "mod_fb_cx_depth",             # 154
    "mod_fb_cy_src",               # 155
    "mod_fb_cy_depth",             # 156
    "mod_pic_weight_src",          # 157
    "mod_pic_weight_depth",        # 158
    "mod_oglitch_src",             # 159
    "mod_oglitch_depth",           # 160
    "mod_glitch_src",              # 161
    "mod_glitch_depth",            # 162
    "mod_turb_src",                # 163
    "mod_turb_depth",              # 164
    "mod_filter_src",              # 165
    "mod_filter_depth",            # 166
    "safe_chroma",                 # 167
    "attr_family",                 # 168
    "mirror",                      # 169
    "mirror_axis",                 # 170
    "fb_curve_pivot",               # 171 (retired: the feedback brightness curve)
    "fb_curve_gain",                # 172 (retired: the feedback brightness curve)
    "fb_curve_levels",              # 173 (retired: the feedback brightness curve)
    "mirror_strip",                 # 174
    "mirror_tilt",                  # 175
    "mirror_tilt_dir",              # 176
    "mirror_wave",                  # 177
    "mirror_wave_freq",             # 178
    "osc_speed",                    # 179
    "osc_spread",                   # 180
    "osc_coupling",                 # 181
    "osc_kick",                     # 182
    "mirror_phase_amp",              # 183
    "mirror_phase_period",           # 184
    "mirror_phase_shape",            # 185
    "mirror_phase_scroll",           # 186
    "mirror_phase",                  # 187
    "mirror_shift",                  # 188
    "mirror_tint_kind",              # 189
    "mirror_tint",                   # 190
    "attr_portrait",                 # 191
    "truchet",                       # 192
    "truchet_tile",                  # 193
    "truchet_width",                 # 194
    "truchet_bit",                   # 195
    "truchet_alt",                   # 196
    "truchet_fade",                  # 197
    "truchet_src",                   # 198
    "fb_dspread",                    # 199 (retired: per-channel decay)
    "fb_dpattern",                   # 200 (retired: per-channel decay)
    "fb_edge",                       # 201 (retired: write-back filter edge mode)
    "attr_portrait_manual",          # 202
    "attr_portrait_lp",              # 203
    "_retired_fb_polar",             # 204 (polar feedback removed)
    "ruleb",                         # 205
    "ruleb_pic",                     # 206
    "ruleb_family",                  # 207
    "ruleb_thresh",                  # 208
    "ruleb_birth_hi",                # 209
    "ruleb_surv_lo",                 # 210
    "ruleb_surv_hi",                 # 211
    "ruleb_pic_thresh",              # 212
    "loc_blend",                     # 213
    "loc_mode",                      # 214
    "loc_src",                       # 215
    "loc_thresh",                    # 216
    "turb_meander",                 # 217
    "turb_meander_scale",           # 218
    "turb_storm",                   # 219
    "turb_storm_src",               # 220
    "turb_storm_inv",               # 221
    "turb_storm_thresh",            # 222
    "turb_gust",                    # 223
    "_retired_disp",                # 224
    "_retired_disp_red_dir",        # 225
    "_retired_disp_blue_dir",       # 226
    "_retired_disp_rate",           # 227
    "_retired_disp_src",            # 228
    "_retired_disp_inv",            # 229
    "_retired_disp_thresh",         # 230
    "dof",                          # 231
    "dof_src",                      # 232
    "dof_depth",                    # 233
    "dof_focus",                    # 234
    "_retired_caustic",             # 235
    "_retired_caustic_k",           # 236
    "_retired_caustic_scale",       # 237
    "_retired_caustic_spread",      # 238
    "m7",                           # 239
    "m7_tilt",                      # 240
    "m7_horizon",                   # 241
    "m7_cap",                       # 242
    "m7_fog",                       # 243
    "_retired_grad",               # 244
    "_retired_grad_src",           # 245
    "_retired_grad_inv",           # 246
    "_retired_grad_offset",        # 247
    "_retired_grad_spread",        # 248
    "_retired_grad_hard",          # 249
    "m7_out",                      # 250
    "dr_mode",                     # 251 (display reader; caustics / gradient map slots retired)
    "dr_side",                     # 252
    "dr_axis",                     # 253
    "dr_speed",                    # 254
    "dr_depth",                    # 255
]

assert len(PANEL_FIELDS) <= 256 and len(set(PANEL_FIELDS)) == len(PANEL_FIELDS)

# Macro / action addresses ('W' to 0x60..0x6F): queued only, the brain acts on them.
MACROS = {
    0x60: "next_look",      # value ignored: a fresh start (the curator's escape: two drift jumps)
    0x61: "freeze",         # 1: drift and the automaton stop (the picture still feeds back), 0: go
    0x62: "like",           # value ignored; steers nothing (only the PC brain logs it)
    0x63: "skip",           # value ignored: not this (the learned map debits the current settings), then next look
}

# Mailbox words the brain keeps up to date while a controller is connected ('R' 0x70 + k)
MAILBOX = {
    0x70: "audio",          # [7:0] audio level (status 0x92), [15:8] beat (status 0x94)
    0x71: "tempo",          # status 0x99: [11:0] beat period, [15:12] lock
    0x72: "state",          # [0] drift on, [1] frozen, [2] reduced-flash mode on, [15:8] curator archive size
}
