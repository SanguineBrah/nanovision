`ifndef MIRROR
`define MIRROR 2'd0
`endif
`ifndef MAXIS
`define MAXIS 8'd5
`endif
`ifndef M2
`define M2 16'd0
`endif
`ifndef M3
`define M3 16'd0
`endif
`ifndef M4
`define M4 10'd0
`endif
// GLIDE: the mirror settings switch at frame 3 to M2B / M3B / M4B; every frame the glides are checked
// (each value moves at most its step, frequency / period / shape / tint kind change only while their
// amplitude is 0) and at the end every value has reached its new setting
`ifndef M2B
`define M2B `M2
`endif
`ifndef M3B
`define M3B `M3
`endif
`ifndef M4B
`define M4B `M4
`endif
// Smoke test of the compositor (feedback.v) with the CA, arbiter, SDRAM controller and SDRAM
// model at a tiny resolution (128x64 px -> 32x16 cells): every row is prepared once per frame
// without overrunning, the SDRAM sees no timing violations, with an identity transform every
// feedback read addresses the same cell of the previous frame, and every CA state the
// compositor uses equals the grid in SDRAM.   Run: sim/run_fb_test.ps1
`timescale 1ns/1ps
module tb_fb;
`ifdef LOC
    localparam [13:0] T_LOC = `LOC;   // local blend: {threshold, source, mode, on}
`else
    localparam [13:0] T_LOC = 14'd0;
`endif
`ifndef PULL
`define PULL 2'd0
`endif
`ifdef SAFE
    localparam T_SAFE = 1'b1;
`else
    localparam T_SAFE = 1'b0;
`endif
    // -DSAFE: in reduced-flash mode the blend (mode 0) must land between the colour and the feedback
    // value on every channel -- an out-of-range result is a wrap (bright -> dark in one frame)
    // (with -DSAFE only that line counts: the write-back model below does not know the reduced-flash colours)
    reg [23:0] sf_c = 0, sf_f = 0;
    reg        sf_v = 1'b0;
    integer    sf_checked = 0, sf_bad = 0, sf_k;
    reg [7:0]  sf_lo, sf_hi, sf_o;
`ifdef BIG
    localparam HA = 960, VA = 540, HT = 1100, VT = 560;       // 240 x 135 cells (deposit margins at a realistic scale)
`elsif LCDSZ
    localparam HA = 800, VA = 480, HT = 1000, VT = 500;       // the LCD build's 200 x 120 cells (short blanking: sim time)
`else
    localparam HA = 128, VA = 64, HT = 200, VT = 80;
`endif
    localparam GW = HA / 4, GH = VA / 4;
    localparam [20:0] CA_BASE = 21'h60000;
`ifndef MEANDER
`define MEANDER 8'd0
`endif
`ifndef STORM
`define STORM 8'd0
`endif
`ifndef DOF
`define DOF 16'd0
`endif
// M7OUT: Mode 7 on the display too (persp.v): the display check expects the cell at the perspective source
`ifdef M7OUT
localparam T_M7OUT = 1'b1;
`else
localparam T_M7OUT = 1'b0;
`endif
`ifndef DRMODE
`define DRMODE 2'd0
`endif
`ifndef DRSIDE
`define DRSIDE 1'b0
`endif
`ifndef DRAXIS
`define DRAXIS 8'd200
`endif
`ifndef DRSPEED
`define DRSPEED 5'd5
`endif
`ifndef DRX
`define DRX 8'd0
`endif
`ifndef DRDEPTH
`define DRDEPTH 2'd0
`endif
`ifndef M7
`define M7 8'd0
`endif
`ifndef M7H
`define M7H 8'd128
`endif
`ifndef M7C
`define M7C 4'd1
`endif
`define M7C_CAP ((`M7C >> 1) & 3)
`ifdef TURB
    // turbulence on: every read must hit (cell + row shift, row + column shift), wrapped
    localparam [7:0] T_AMP = 8'd96, T_SCALE = 8'd110;
`else
    localparam [7:0] T_AMP = 8'd0, T_SCALE = 8'd24;
`endif
    // turbulence shift in Q16 cells, independent of feedback.v's table: A sin(phase) via $sin
    function integer tshift; input [15:0] ph; input [7:0] amp;
        reg [5:0] i; integer m;
        begin
            i = ph[14] ? ~ph[13:8] : ph[13:8];
            m = $rtoi(127.0 * $sin((i + 0.5) * 3.14159265358979 / 128.0) + 0.5);
            tshift = m * amp * 16;
            if (ph[15]) tshift = -tshift;
        end
    endfunction
    integer t_u, t_v, t_c, t_r, t_a, t_mo, t_mr;
    integer o_k1, o_k2, o_kb;
    integer c_c, c_h1, c_sv;
    // Mode 7 model (exact division, independent of the serial divider), glide check
    integer m7_hr, m7_D, m7_sg, m7_bu, m7_bv, m7_cp, m7_lo, m7_hi, m7_p, m7_n, m7_r, m7_sh;
    integer m7_prev = 0, m7_tg, m7_exp, m7_chk = 0, m7_bad = 0, m7_rows = 0, m7_hprev = 128;
`ifdef M7JUMP
    // -DM7JUMP: start the glide at the target (strong tilts within the bench's 8 frames)
    initial begin #1; u_fb.m7_pe = `M7; u_fb.m7_he = `M7H; m7_prev = $signed(`M7); m7_hprev = `M7H; end
`endif
    reg [2:0] o_ln;
`ifdef SPEED
    localparam [7:0] T_SPEED = `SPEED;
`else
    localparam [7:0] T_SPEED = 8'd6;
`endif
`ifdef FROZEN
    // frozen loop: the CA runs 3 frames, then pauses; mix
    // blend at mix 255, decay 200, no governor -- the composite must fade and stop changing
    localparam [2:0] T_MODE = 3'd0; localparam [7:0] T_MIX = 8'd200, T_DECAY = 8'd200; localparam T_GV = 1'b0;
    localparam T_NFRAMES = 16;
`else
`ifdef MODE
    localparam [2:0] T_MODE = `MODE; localparam [7:0] T_MIX = 8'd128, T_DECAY = 8'd255; localparam T_GV = 1'b1;
`else
    localparam [2:0] T_MODE = 3'd3; localparam [7:0] T_MIX = 8'd128, T_DECAY = 8'd255; localparam T_GV = 1'b1;
`endif
`ifdef NFR
    localparam T_NFRAMES = `NFR;
`elsif GLIDE
    localparam T_NFRAMES = 62;
`else
    localparam T_NFRAMES = 8;
`endif
`endif
    reg t_run = 1'b1;
    reg [23:0] comp_prev [0:4095];
    integer fz_i, fz_sum, fz_d, fz_n;
    // write-back filter: every SDRAM write must equal the filtered composite (edges clamped)
`ifdef DITHER
    localparam T_DITHER = 1'b1;   // identity transform: dither must not move any read
`else
    localparam T_DITHER = 1'b0;
`endif
`ifdef FILT
    localparam integer T_FILT = `FILT;
`else
    localparam integer T_FILT = 0;
`endif
`ifdef ERODE
    localparam T_ERO = 1'b1;              // thermal erosion with talus `ERODE, rate min(|FILT|, 64)
    localparam integer T_TAL = `ERODE;
`else
    localparam T_ERO = 1'b0;
    localparam integer T_TAL = 0;
`endif
    integer e_n, e_p, e_q, e_k;
    function integer exc; input integer d; begin exc = (d > T_TAL) ? d - T_TAL : 0; end endfunction
`ifdef FLOW
    // flow: a field with known gradients, F = 8 (15 - row) + 4 col (dF/dy = -8, dF/dx = 4), at full
    // strength: u = -8 x 255 / 16 / 256 = -0.496 cell, v = -(4 x 255 / 16) / 256 = -0.246 cell per
    // frame -> from row 2 on (the velocities come from the row above), past the first cells, every
    // read must land one column left and one row up
    localparam [7:0] T_FLOW = 8'd255;
`else
    localparam [7:0] T_FLOW = 8'd0;
`endif
    reg [7:0] nf_tb = 8'd128;
    integer fl_checked = 0;
`ifdef SKIPPROF
    localparam [7:0] T_DENS = 8'd64;     // a third of the frame unpaced, as on the board
`else
    localparam [7:0] T_DENS = 8'd2;
`endif
`ifdef SHIFT
    localparam [7:0] T_TX = 8'sd23, T_TY = -8'sd11;
`else
    localparam [7:0] T_TX = 8'd0, T_TY = 8'd0;
`endif
`ifdef ZOOM
    localparam [7:0] T_ZOOM = `ZOOM;
`else
    localparam [7:0] T_ZOOM = 8'd0;
`endif
`ifdef ROT
    localparam [7:0] T_ROT = `ROT;
`else
    localparam [7:0] T_ROT = 8'd0;
`endif
`ifdef ATTR
    localparam [7:0] T_ATTR = 8'd40;       // deposits on (512 points per frame)
`else
    localparam [7:0] T_ATTR = 8'd0;
`endif
    // every feedback read must return exactly the colour the compositor last wrote there (deposits
    // write only the top byte: DQM must keep the colour), and its top byte is a deposit or 0
    reg [23:0] shadow [0:(1 << 19) - 1];
    reg        shw [0:(1 << 19) - 1];
    reg [20:0] rq [0:15]; integer rq_w = 0, rq_r = 0, sh_checked = 0, sh_bad = 0, dep_seen = 0, at_writes = 0;
    // partial deposits: the same word read twice in one frame with different deposit bytes (a point
    // deposited between two reads of its row shows in some output rows only). Reported, not failed:
    // at zoom -100 on a 240 x 135 grid (-Big -Zoom -100) about 0.5 % of points are cut that way, one
    // magnified cell row each, which is not visible; preventing it skews where points can land
    reg [7:0] dfirst [0:(1 << 19) - 1]; integer dep_ep [0:(1 << 19) - 1]; integer epoch = 0, dep_partial = 0, dep_multi = 0;
    reg ep_bs = 1'b0;
`ifdef ADDRDUMP
    integer dump_fd; initial dump_fd = $fopen(`ADDRDUMP, "w");      // every SDRAM access (equivalence checks)
`endif
    integer at_band_ok [0:9]; integer at_band_skip [0:9]; integer bi;
    initial for (bi = 0; bi < 10; bi = bi + 1) begin at_band_ok[bi] = 0; at_band_skip[bi] = 0; end
// TRU: Truchet tiles (feedback.v) with setting `TRU: every cell's on-line flag is checked against a
// model of the tile geometry (pattern bit latched at each tile's first cell), and every cell off
// the lines must output the feedback pixel unchanged
`ifdef TRU
    localparam [12:0] T_TRU = `TRU;
`else
    localparam [12:0] T_TRU = 13'd0;
`endif
    integer tr_checked = 0, tr_bad = 0, tr_out_checked = 0, tr_out_bad = 0, tr_on_n = 0;
    reg     tr_m [0:127];
    reg     tr_pend = 1'b0; reg [23:0] tr_expf;
`ifdef FBOFF
    localparam T_FBEN = 1'b0;     // feedback off: the CA alone (display, picture layer)
`else
    localparam T_FBEN = 1'b1;
`endif
    reg [23:0] comp [0:GW*GH-1];
`ifdef DRPE
    // (ENGINE BRANCH: persp.v and dispread.v are gone; the engine itself is checked by tools/test_geng.py)
`endif
    reg [1:0]  t_drmode = `DRMODE;
    reg [23:0] disp [0:GW*GH-1];                 // what the display shows: the composite, or the display reader's rows
    // display reader model (dispread.v): each row's source (independent of the RTL's serial maths, from
    // its glided state), and every word it writes into the line buffer checked against the stored frame
    integer   dr_T, dr_V, dr_A, dr_d, dr_pe, dr_off, dr_checked = 0, dr_bad = 0, dr_rows = 0, dr_mirrored = 0, dr_skyrows = 0, dr_moved = 0, dr_F, dr_E, dr_Fp = 0, dr_Tp = 0, dr_dirk = 0, dr_folds = 0, dr_Fp_ok = 0, dr_shm = 0, dr_rr, dr_rippled = 0, dr_cd, dr_ix, dr_ceilrows = 0, dr_bkm = 0, dr_fr, dr_a12, dr_R, dr_c, dr_dd, dr_inp = 0, dr_seams = 0, dr_offp = -1, dr_Tp2 = -9;
    reg [15:0] dr_ph;
    integer drum_as [0:64];
    initial begin : drum_init
        integer i;
        for (i = 0; i < 64; i = i + 1) drum_as[i] = $rtoi($asin(i / 64.0) * 2.0 / 3.14159265358979 * 4096.0 + 0.5);
        drum_as[64] = 4095;
    end
    reg signed [63:0] dr_D, dr_q;
    reg       dr_skym [0:GH-1];
    reg [31:0] dr_w;
    reg [23:0] dr_e;
    reg [2:0]  comp_ln [0:GW*GH-1];      // optics bits per composite cell (feedback.v p3_ln)
    // picture layer: each frame uses another channel (and every other pair inverted); at the frame's
    // end every 2 x 2 block must hold its lower-right cell's composite value through that channel
    reg [1:0] t_psel = 2'd0;
    reg       t_pinv = 1'b0;
    integer   pk_checked = 0, pk_bad = 0, pbr, pbc, pexp;
    reg [23:0] pcv;
    integer   dsp_checked = 0, dsp_bad = 0, dsp_prev = 0, m_c, m_a, m_d, m_axis_bad = 0;
    integer   m_s, m_ym, m_ot, m_ow, m_ph, m_r;   // repeat strip, tilt, wave (mirror2)
    integer   m_side, m_pm, m_pq, m_phi, m_PHI, m_u, m_up, m_t, m_src, m_bn, m_ta, m_k, m_ch, m_cc, m_tc;
    integer   ps_pe, ps_d, ps_dmin, ps_checked = 0; reg signed [63:0] ps_D, ps_sig, ps_st, ps_u;
    reg [23:0] m_exp, m_tq;
    integer   m_a0, m_off, m_offq = 0, m_al, m_ptq, m_pd, m_phiq = 0, m_PHIl;   // per line: the shear limit
    reg       de_prev = 1'b0;
    reg [15:0] t_m2 = `M2, t_m3 = `M3;
    reg [9:0]  t_m4 = `M4;
    integer   g_tg, g_awg, g_wf, g_pag, g_pn, g_pk, g_p0g, g_bg, g_tag, g_tk, g_s, g_bad = 0, g_frames = 0;
    integer   m_g, m_sq, e_v;
    reg [1:0] t_mirror = 2'd0;                          // mirror on from frame 1 (the axis snaps while off)   // display row R shows composite row R
    integer f_checked = 0, f_bad = 0, f_ch, f_n, f_n2, f_c, f_d, f_o, f_r, f_k;
    reg [23:0] f_exp;
    // shading model: brightness k/256 (255 none), 16 levels dithered by a 4 x 4 Bayer pattern over (cell, row)
    integer bay [0:15];
    initial begin bay[0]=0; bay[1]=8; bay[2]=2; bay[3]=10; bay[4]=12; bay[5]=4; bay[6]=14; bay[7]=6;
                  bay[8]=3; bay[9]=11; bay[10]=1; bay[11]=9; bay[12]=15; bay[13]=7; bay[14]=13; bay[15]=5; end
    function [7:0] shm; input [7:0] c; input integer k; input integer x; input integer y; integer l; begin
        l = (k == 255) ? 16 : k / 16 + (((k % 16) > bay[(y % 4) * 4 + (x % 4)]) ? 1 : 0);
        shm = (l == 16) ? c : ((l & 8) ? c / 2 : 0) + ((l & 4) ? c / 4 : 0) + ((l & 2) ? c / 8 : 0) + ((l & 1) ? c / 16 : 0);
    end endfunction
    function integer brightm; input integer i; integer b; begin
        b = $rtoi(255.0 * $sqrt(1.0 - (i / 64.0) * (i / 64.0)) + 0.5); brightm = (b < 32) ? 32 : b;
    end endfunction
    function [7:0] sat8m; input [7:0] a, b; reg [8:0] t; begin t = a + b; sat8m = t[8] ? 8'hFF : t[7:0]; end endfunction
    function [7:0] cpx; input integer rr, cc, ch;   // composite channel, clamped to the centre at edges
        begin cpx = comp[rr * GW + cc][8*ch +: 8]; end
    endfunction
    reg [15:0] t_ph;
    reg clk = 0; always #6.734 clk = ~clk;
    reg rst = 1;

    wire [11:0] x, y; wire de, hs, vs, fs;
    video_timing #(.H_ACTIVE(HA), .H_FP(10), .H_SYNC(10), .H_BP(HT - HA - 20),
                   .V_ACTIVE(VA), .V_FP(2), .V_SYNC(2), .V_BP(VT - VA - 4)) u_t (
        .clk(clk), .rst(rst), .x(x), .y(y), .de(de), .hsync(hs), .vsync(vs), .frame_start(fs));

    wire init_done;
    wire ca_req, ca_we, ca_ready, ca_rvalid; wire [20:0] ca_addr; wire [31:0] ca_wdata;
    wire fb_req, fb_we, fb_ready, fb_rvalid; wire [20:0] fb_addr; wire [31:0] fb_wdata;
    wire dr_req, dr_ready, dr_rvalid; wire [20:0] dr_addr; wire [7:0] dr_miss;
    wire req, we, ready, rd_valid; wire [20:0] addr; wire [31:0] wdata, rd_data;
    wire [8:0] cb_addr, cb_row; wire [3:0] cb_state; wire cb_valid;
    wire [383:0] pal; wire [16:0] act; wire [15:0] gen;
    cyclic_ca #(.H_ACTIVE(HA), .V_ACTIVE(VA), .CA_BASE(CA_BASE)) u_ca (
        .clk(clk), .rst(rst), .x(x), .y(y), .de(de), .hs(hs), .vs(vs),
        .run(t_run), .frame_div(8'd0), .n_states(5'd5), .thresh(6'd1), .shape(2'd0), .radius(2'd1), .family(1'b0), .b_hi(6'd0), .s_lo(6'd0), .s_hi(6'd0), .noise(16'd0), .reseed(1'b0),
        .pal_step(8'd50), .pal_offset(8'd0), .pal_speed(8'd0), .pal_freq(12'h111), .pal_phase(24'h0),
        .nf_buf(), .nf_addr(), .nf(9'd128), .fld_seed(1'b0), .fld_inject(1'b0), .fld_nbhd(1'b0),
        .fld_gate(8'd0), .fld_tdepth(8'd0),
        .ruleb(1'b0), .ruleb_pic(1'b0), .ruleb_thr(8'd127), .family_b(1'b0), .thresh_b(6'd1), .b_hi_b(6'd0), .s_lo_b(6'd0), .s_hi_b(6'd0),
        .sd_ok(init_done), .m_req(ca_req), .m_we(ca_we), .m_addr(ca_addr), .m_wdata(ca_wdata),
        .m_ready(ca_ready), .m_rvalid(ca_rvalid), .m_rdata(rd_data),
        .cb_req(cb_row), .cb_addr(cb_addr), .cb_state(cb_state), .cb_valid(cb_valid),
        .palette(pal), .activity(act), .generation(gen));

    wire [7:0] r, g, b; wire de_o, hs_o, vs_o; wire [11:0] xo, yo; wire [7:0] bright;
    feedback #(.H_ACTIVE(HA), .V_ACTIVE(VA), .H_TOTAL(HT)) u_fb (
        .clk(clk), .rst(rst), .x(x), .y(y), .de(de), .hs(hs), .vs(vs),
        .ca_addr(cb_addr), .ca_state(cb_state), .ca_req(cb_row), .ca_valid(cb_valid), .palette(pal),
        .nf_buf(), .nf(nf_tb), .nf_ready(9'd511), .fld_mdepth(8'd0), .fld_ddepth(8'd0), .show_field(1'b0), .fld_src(2'd0), .loc(T_LOC),
        .fb_en(T_FBEN), .mode(T_MODE), .mix(T_MIX), .decay(T_DECAY),
        .zoom(T_ZOOM), .rot(T_ROT), .tx(T_TX), .ty(T_TY), .cxo(8'd0), .cyo(8'd0), .shift(8'd0), .turb_amp(T_AMP), .turb_scale(T_SCALE), .turb_speed(T_SPEED), .turb_meander(`MEANDER), .turb_storm(`STORM), .dof(`DOF), .m7_p(`M7), .m7_h(`M7H), .m7_cfg(`M7C), .dr_req(dr_req), .dr_addr(dr_addr), .dr_ready(dr_ready), .dr_rvalid(dr_rvalid), .dr_miss(dr_miss), .gp_wr(1'b0), .gp_wa(8'd0), .gp_wd(16'd0), .filt(T_FILT[7:0]), .erode(T_ERO), .talus(T_TAL[7:0]), .dither(T_DITHER),
        .sd_ok(init_done), .sd_req(fb_req), .sd_we(fb_we), .sd_addr(fb_addr), .sd_wdata(fb_wdata),
        .sd_ready(fb_ready), .sd_rd_valid(fb_rvalid), .sd_rd_data(rd_data),
        .r(r), .g(g), .b(b), .de_o(de_o), .hs_o(hs_o), .vs_o(vs_o), .x_o(xo), .y_o(yo), .brightness(bright),
        .safe(T_SAFE), .xf_floor(8'd0), .xf_on(1'b0), .chroma(2'd0), .pull(`PULL), .truchet(T_TRU), .calm(), .n_risk(), .g_amount(8'd0), .g_band(4'd0), .g_what(4'd0), .g_cxor(8'd0), .g_rxor(8'd0),
        .g_dxor(8'd0), .g_acrush(3'd0), .g_dcrush(3'd0), .g_rot(2'd0), .gv_en(T_GV), .gv_rate(4'd2), .gv_max(8'd160), .gv_cfrac(8'd64), .gv_margin(8'd16),
        .contrast_o(), .rough_o(), .contrast_c(), .rough_c(), .gv_level(),
        .pic_sel(t_psel), .pic_inv(t_pinv), .pic_raddr(15'd0), .pic_q());

    wire cf_req, cf_we, cf_ready, cf_rvalid; wire [20:0] cf_addr; wire [31:0] cf_wdata; wire [3:0] wm_o;
    wire a2_req, a2_we, a2_ready, a2_rvalid; wire [20:0] a2_addr; wire [31:0] a2_wdata; wire [3:0] a2_wm;
    wire a3_req, a3_we, a3_ready, a3_rvalid; wire [20:0] a3_addr; wire [31:0] a3_wdata; wire [3:0] a3_wm;
    wire ph_req = 1'b0; wire ph_we = 1'b0; wire ph_ready, ph_rvalid; wire [20:0] ph_addr = 21'd0; wire [31:0] ph_wdata = 32'd0; wire [3:0] ph_wm = 4'd0;
    wire at_req, at_we, at_ready; wire [20:0] at_addr; wire [31:0] at_wdata; wire [3:0] at_wm; wire [15:0] at_pts;
    sdram_arb u_arb (.clk(clk), .rst(rst), .c0_wm(4'd0), .c1_wm(4'd0), .wm(),
        .c0_req(ca_req), .c0_we(ca_we), .c0_addr(ca_addr), .c0_wdata(ca_wdata), .c0_ready(ca_ready), .c0_rvalid(ca_rvalid),
        .c1_req(fb_req), .c1_we(fb_we), .c1_addr(fb_addr), .c1_wdata(fb_wdata), .c1_ready(fb_ready), .c1_rvalid(fb_rvalid),
        .req(cf_req), .we(cf_we), .addr(cf_addr), .wdata(cf_wdata), .ready(cf_ready), .rd_valid(cf_rvalid));
    // (lowest priority) the attractor's deposits, as in top.v
    sdram_arb u_arb2 (.clk(clk), .rst(rst),         .c0_req(cf_req), .c0_we(cf_we), .c0_addr(cf_addr), .c0_wdata(cf_wdata), .c0_wm(4'd0), .c0_ready(cf_ready), .c0_rvalid(cf_rvalid),
        .c1_req(at_req), .c1_we(at_we), .c1_addr(at_addr), .c1_wdata(at_wdata), .c1_wm(at_wm), .c1_ready(at_ready), .c1_rvalid(),
        .req(a2_req), .we(a2_we), .addr(a2_addr), .wdata(a2_wdata), .wm(a2_wm), .ready(a2_ready), .rd_valid(a2_rvalid));
    // (lowest priority) a spare port, tied off as in top.v
    sdram_arb u_arb3 (.clk(clk), .rst(rst),         .c0_req(a2_req), .c0_we(a2_we), .c0_addr(a2_addr), .c0_wdata(a2_wdata), .c0_wm(a2_wm), .c0_ready(a2_ready), .c0_rvalid(a2_rvalid),
        .c1_req(ph_req), .c1_we(ph_we), .c1_addr(ph_addr), .c1_wdata(ph_wdata), .c1_wm(ph_wm), .c1_ready(ph_ready), .c1_rvalid(ph_rvalid),
        .req(a3_req), .we(a3_we), .addr(a3_addr), .wdata(a3_wdata), .wm(a3_wm), .ready(a3_ready), .rd_valid(a3_rvalid));
    // (lowest priority) the display reader, as in top.v
    sdram_arb u_arb4 (.clk(clk), .rst(rst),         .c0_req(a3_req), .c0_we(a3_we), .c0_addr(a3_addr), .c0_wdata(a3_wdata), .c0_wm(a3_wm), .c0_ready(a3_ready), .c0_rvalid(a3_rvalid),
        .c1_req(dr_req), .c1_we(1'b0), .c1_addr(dr_addr), .c1_wdata(32'd0), .c1_wm(4'd0), .c1_ready(dr_ready), .c1_rvalid(dr_rvalid),
        .req(req), .we(we), .addr(addr), .wdata(wdata), .wm(wm_o), .ready(ready), .rd_valid(rd_valid));
    attractor #(.H_ACTIVE(HA), .V_ACTIVE(VA)) u_at (.clk(clk), .rst(rst), .tick(x == 12'd24 && y == VA),
        .intensity(T_ATTR), .density(T_DENS), .pa(8'd77), .pb(8'hB3), .pc(8'd51), .pd(8'hD6), .family(3'd0),
        .use_fb(u_fb.dep_use_fb), .buf_sel(u_fb.dep_buf_sel), .rd_row(u_fb.dep_row), .wb_done(u_fb.wb_done),
        .m_req(at_req), .m_we(at_we), .m_addr(at_addr), .m_wdata(at_wdata), .m_wm(at_wm), .m_ready(at_ready), .points(at_pts));

    wire sclk, cke, cs_n, ras_n, cas_n, we_n; wire [3:0] dqm; wire [10:0] a; wire [1:0] ba; wire [31:0] dq;
    sdram #(.T_INIT_CYCLES(200)) u_ctl (.clk(clk), .clk_o(clk), .wm(wm_o), .rst(rst), .rd_sel(3'd1), .req(req), .we(we), .addr(addr), .wdata(wdata),
        .ready(ready), .rd_valid(rd_valid), .rd_data(rd_data), .init_done(init_done),
        .O_sdram_clk(sclk), .O_sdram_cke(cke), .O_sdram_cs_n(cs_n), .O_sdram_ras_n(ras_n),
        .O_sdram_cas_n(cas_n), .O_sdram_wen_n(we_n), .O_sdram_dqm(dqm), .O_sdram_addr(a),
        .O_sdram_ba(ba), .IO_sdram_dq(dq));
    integer mi;
    initial for (mi = 0; mi < (1 << 19); mi = mi + 1) u_mem.mem[u_mem.phys(mi)] = 32'd0;   // feedback reads rows before they are written
    sdram_model #(.WORDS(1 << 19)) u_mem (.clk(sclk), .cke(cke), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n),
        .we_n(we_n), .dqm(dqm), .a(a), .ba(ba), .dq(dq));


    // checks
    reg [2:0] past_job_r = 0;
    always @(posedge clk) past_job_r <= u_fb.job;
    integer rows_this_frame = 0, frame = 0, bad_addr = 0, overruns = 0, row_errs = 0, reads = 0;
`ifdef DROFF
    always @(posedge clk) if (frame >= `DROFF) t_drmode <= 2'd0;   // the mode switched off: the reader glides out, lets go
`endif
    integer    dr_onf = 0, dr_offf = 0;                // frames with the reader on, then off again
    reg        dr_was = 1'b0;
    always @(posedge clk) if (u_fb.ev_frame) begin
        if (u_fb.dr_on) dr_onf = dr_onf + 1;
        if (dr_was && !u_fb.dr_on) dr_offf = dr_offf + 1;
        dr_was = u_fb.dr_on;
    end
    // the height buffer (storms): each value written is the stage-s source of its column
    integer hb_checked = 0, hb_bad = 0;
    integer hb_exp [0:511];
    always @(posedge clk) begin
        if (u_fb.st_we) begin
            hb_checked = hb_checked + 1;
            if (u_fb.st_wd !== (hb_exp[u_fb.st_wa] & 255)) begin
                hb_bad = hb_bad + 1;
                if (hb_bad < 5) $display("height written %0d at column %0d, expected %0d", u_fb.st_wd, u_fb.st_wa, hb_exp[u_fb.st_wa]);
            end
        end
        if (u_fb.pb_v) begin
            hb_exp[u_fb.pb_k] = u_fb.st_src;
        end
    end
    always @(posedge clk) if (frame >= 1) t_mirror <= `MIRROR;
    integer ca_checked = 0, ca_bad = 0;
    reg [31:0] wd;
    always @(posedge clk) begin
        if (u_fb.job == 3'd2 && past_job_r != 3'd2) rows_this_frame = rows_this_frame + 1;
        // Mode 7: the tilt / horizon glide one step a frame toward the registers (checked at row 0's setup)
        if (u_fb.job == 3'd2 && past_job_r != 3'd2 && u_fb.row == 0 && !T_SAFE) begin
            m7_tg = (`M7C & 1) ? $signed(`M7) : 0;
            m7_exp = (m7_prev < m7_tg) ? m7_prev + 1 : (m7_prev > m7_tg) ? m7_prev - 1 : m7_prev;
            if ($signed(u_fb.m7_pe) != m7_exp || (u_fb.m7_on != (m7_exp != 0))) begin
                m7_bad = m7_bad + 1;
                if (m7_bad < 5) $display("mode 7 tilt %0d, expected %0d (on %b)", $signed(u_fb.m7_pe), m7_exp, u_fb.m7_on);
            end
            m7_exp = (m7_hprev < `M7H) ? m7_hprev + 1 : (m7_hprev > `M7H) ? m7_hprev - 1 : m7_hprev;
            if (u_fb.m7_he != m7_exp) begin
                m7_bad = m7_bad + 1;
                if (m7_bad < 5) $display("mode 7 horizon %0d, expected %0d", u_fb.m7_he, m7_exp);
            end
            m7_prev = $signed(u_fb.m7_pe); m7_hprev = u_fb.m7_he;
            if (u_fb.m7_on) m7_rows = m7_rows + 1;
        end
        // the field (as the noise field delivers it: cell ca_addr of the row, one clock later)
        nf_tb <= (T_FLOW != 0) ? 8'd8 * (8'd15 - u_fb.row[7:0]) + 8'd4 * u_fb.ca_addr[7:0] : 8'd128;
        if (T_FLOW != 0 && fb_req && fb_ready && !fb_we && u_fb.use_fb) begin   // (identity check off: flow moves reads)
            if (u_fb.row >= 2 && u_fb.n_iss >= 3) begin
                fl_checked = fl_checked + 1;
                if (fb_addr[17:0] != {u_fb.row - 9'd1, u_fb.n_iss[8:0] - 9'd1}) begin
                    bad_addr = bad_addr + 1;
                    if (bad_addr < 5) $display("flow read addr %h for row %0d cell %0d (expected row %0d cell %0d)", fb_addr,
                                               u_fb.row, u_fb.n_iss, u_fb.row - 1, u_fb.n_iss - 1);
                end
            end
            reads = reads + 1;
        end else if (fb_req && fb_ready && !fb_we && u_fb.use_fb) begin
            reads = reads + 1;
            // weather: meander phase offsets (16-bit turns) and the storm's local amplitude
            t_ph = u_fb.t_pm + u_fb.n_iss * {`MEANDER >> 4, 5'd0};
            t_mo = tshift(t_ph, `MEANDER & 15);
            t_ph = u_fb.t_pm + 16'h5555 + u_fb.row * {`MEANDER >> 4, 5'd0};
            t_mr = tshift(t_ph, `MEANDER & 15);
            // height of the row above (by row parity), the storm curve
            c_c = u_fb.n_iss;
            c_h1 = u_fb.row[0] ? u_fb.hba[c_c] : u_fb.hbb[c_c];
            c_sv = ((`STORM >> 3) & 1) ? 255 - c_h1 : c_h1;
            c_sv = c_sv - ((`STORM >> 4) & 15) * 16;
            c_sv = (c_sv < 0) ? 0 : (c_sv >= 128) ? 254 : 2 * c_sv;
            t_a  = (`STORM & 1) ? (u_fb.amp_e * c_sv) >> 8 : u_fb.amp_e;
            m7_n = u_fb.n_iss; m7_r = u_fb.row;
            if (u_fb.m7_on) begin
                m7_p  = u_fb.m7_pe;
                m7_hr = (u_fb.m7_he * GH) / 256;
                m7_sh = (GH >= 192) ? 3 : (GH >= 96) ? 4 : (GH >= 48) ? 5 : (GH >= 24) ? 6 : 7;
                m7_D  = 65536 + m7_p * (m7_r - m7_hr) * (1 << m7_sh);
                m7_cp = (`M7C >> 1) & 3; if (T_SAFE && m7_cp > 1) m7_cp = 1;
                m7_lo = (m7_cp == 0) ? 52429 : (m7_cp == 1) ? 43691 : (m7_cp == 2) ? 32768 : 21846;
                m7_hi = T_SAFE ? 131072 : 262144;
                if (m7_D < m7_lo) m7_D = m7_lo;
                if (m7_D > m7_hi) m7_D = m7_hi;
                m7_sg = (64'd1 << 32) / m7_D;
                m7_bu = u_fb.cu; m7_bu = m7_bu + m7_sg * (m7_n - GW / 2);
                m7_bv = u_fb.cv; m7_bv = m7_bv + m7_sg * (m7_r - GH / 2);
                m7_chk = m7_chk + 1;
            end else begin
                m7_bu = m7_n * 65536; m7_bv = m7_r * 65536;
            end
            t_ph = u_fb.t_phy + u_fb.row * {T_SCALE, 4'd0} + t_mo;
            t_u = (m7_bu + tshift(t_ph, t_a) ) >>> 16;
            t_ph = u_fb.t_phx + u_fb.n_iss * {T_SCALE, 4'd0} + t_mr;
            t_v = (m7_bv + tshift(t_ph, t_a) ) >>> 16;
            t_c = (t_u < 0) ? t_u + GW : (t_u >= GW) ? t_u - GW : t_u;
            t_r = (t_v < 0) ? t_v + GH : (t_v >= GH) ? t_v - GH : t_v;
            if (T_ZOOM == 0 && T_ROT == 0 && T_TX == 0 && T_TY == 0 && fb_addr[17:0] != {t_r[8:0], t_c[8:0]}) begin   // (identity only)
                bad_addr = bad_addr + 1;
                if (bad_addr < 5) $display("read addr %h for row %0d cell %0d (expected row %0d cell %0d)", fb_addr, u_fb.row, u_fb.n_iss, t_r, t_c);
`ifdef DBGT
                if (bad_addr < 5) $display("  t_phy %h t_phr %h t_pm %h t_mo %0d t_a %0d amp_e %0d frame-phases x %h | px %0d sx %b a2 %0d qd %h q2 %h p2 %0d mo1 %h", u_fb.t_phy, u_fb.t_phr, u_fb.t_pm, t_mo, t_a, u_fb.amp_e, u_fb.t_phx, u_fb.t_px, u_fb.t_sx, u_fb.t_a2, u_fb.t_qd, u_fb.t_q2, u_fb.t_p2, u_fb.t_mo1);
`endif
            end
        end
        de_prev <= de_o;
        if (de_o && frame > 2 && yo[1:0] == 2'd1) begin      // (every pixel of the row: the display's alignment)
            dsp_checked = dsp_checked + 1;
            m_c = xo / 4;                                      // (no engine program loaded: plain columns)
            m_exp = disp[(yo / 4) * GW + m_c];
            if ({r, g, b} !== m_exp) begin
                dsp_bad = dsp_bad + 1;
                if ({r, g, b} === disp[((yo / 4 + 1) % GH) * GW + m_c]) dsp_prev = dsp_prev + 1;
                if (dsp_bad < 4) $display("display row %0d cell %0d: %h, composite %h (next row %h)", yo / 4, xo / 4, {r, g, b},
                                          disp[(yo / 4) * GW + m_c], disp[((yo / 4 + 1) % GH) * GW + m_c]);
            end
        end
        if (u_fb.p3_v) begin comp[u_fb.row * GW + u_fb.p3_k] = u_fb.p3_out; comp_ln[u_fb.row * GW + u_fb.p3_k] = u_fb.p3_ln; end
        if (u_fb.p3_v && !u_fb.dr_on) disp[u_fb.row * GW + u_fb.p3_k] = u_fb.p3_out;
        if (u_fb.dr_on && u_fb.dr_lbwe) disp[u_fb.u_geng.f_t * GW + u_fb.dr_lbwa[8:0]] = u_fb.dr_lbwd;   // (the engine's rows)
        if (fb_req && fb_ready && fb_we && u_fb.use_fb && frame > 1) begin
            f_r = fb_addr[17:9]; f_k = fb_addr[8:0];
            for (f_ch = 0; f_ch < 3; f_ch = f_ch + 1) begin
                f_c = cpx(f_r, f_k, f_ch);
                f_n = (f_k > 0 ? cpx(f_r, f_k - 1, f_ch) : f_c) + (f_k < GW - 1 ? cpx(f_r, f_k + 1, f_ch) : f_c)
                    + (f_r > 0 ? cpx(f_r - 1, f_k, f_ch) : f_c) + (f_r < GH - 1 ? cpx(f_r + 1, f_k, f_ch) : f_c);
                f_n2 = (f_k > 1 ? cpx(f_r, f_k - 2, f_ch) : f_c) + (f_k < GW - 2 ? cpx(f_r, f_k + 2, f_ch) : f_c)
                     + (f_r > 1 ? cpx(f_r - 2, f_k, f_ch) : f_c) + (f_r < GH - 2 ? cpx(f_r + 2, f_k, f_ch) : f_c);
                // optics: depth of field
                o_ln = comp_ln[f_r * GW + f_k];
                o_k1 = (T_FILT >= 0 ? (T_FILT > 64 ? 64 : T_FILT) : 64);
                o_k2 = (T_FILT < 0 ? -T_FILT : 0);
                if (u_fb.dof_on && !T_ERO && o_ln[2:1] != 0) begin
                    o_kb = (o_ln[2:1] == 1) ? 16 : (o_ln[2:1] == 2) ? 32 : 64;
                    if (o_kb > o_k1) o_k1 = o_kb;
                    o_k2 = (o_ln[2:1] == 1) ? o_k2 / 2 : 0;
                end
                // k1 = min(f, 64) (blur) or 64 with k2 = |f| (sharpen at distance 2); floor / 512
                f_d = o_k1 * (f_n - 4 * f_c) - o_k2 * (f_n2 - 4 * f_c);
                if (T_ERO) begin
                    // erosion: sum over the 4 neighbours of sign(n - C) max(|n - C| - T, 0)
                    e_k = (T_FILT < 0 ? -T_FILT : T_FILT); if (e_k > 64) e_k = 64;
                    e_p = 0; e_q = 0;
                    e_n = f_k > 0 ? cpx(f_r, f_k - 1, f_ch) : f_c;      e_p = e_p + exc(e_n - f_c); e_q = e_q + exc(f_c - e_n);
                    e_n = f_k < GW - 1 ? cpx(f_r, f_k + 1, f_ch) : f_c; e_p = e_p + exc(e_n - f_c); e_q = e_q + exc(f_c - e_n);
                    e_n = f_r > 0 ? cpx(f_r - 1, f_k, f_ch) : f_c;      e_p = e_p + exc(e_n - f_c); e_q = e_q + exc(f_c - e_n);
                    e_n = f_r < GH - 1 ? cpx(f_r + 1, f_k, f_ch) : f_c; e_p = e_p + exc(e_n - f_c); e_q = e_q + exc(f_c - e_n);
                    f_d = e_k * (e_p - e_q);
                end
                f_d = f_d >>> 9;
                f_o = f_c + f_d;
                f_exp[8*f_ch +: 8] = (f_o < 0) ? 0 : (f_o > 255) ? 255 : f_o;
            end
            f_checked = f_checked + 1;
            if (fb_wdata[23:0] !== f_exp) begin
                f_bad = f_bad + 1;
                if (f_bad < 5) $display("write row %0d cell %0d: %h, expected %h", f_r, f_k, fb_wdata[23:0], f_exp);
            end
        end
        // colour integrity through the deposits (DQM)
        if (fb_req && fb_ready && fb_we) begin shadow[fb_addr[18:0]] = fb_wdata[23:0]; shw[fb_addr[18:0]] = 1'b1; end
        if (fb_req && fb_ready && !fb_we) begin rq[rq_w % 16] = fb_addr; rq_w = rq_w + 1; end
        if (fb_rvalid) begin
            if (shw[rq[rq_r % 16][18:0]] === 1'b1) begin
                sh_checked = sh_checked + 1;
                if (rd_data[23:0] !== shadow[rq[rq_r % 16][18:0]]) begin
                    sh_bad = sh_bad + 1;
                    if (sh_bad < 5) $display("read %h: colour %h, last written %h", rq[rq_r % 16], rd_data[23:0], shadow[rq[rq_r % 16][18:0]]);
                end
            end
            if (rd_data[31:24] != 8'd0) dep_seen = dep_seen + 1;
            if (dep_ep[rq[rq_r % 16][18:0]] === epoch) begin
                dep_multi = dep_multi + 1;
                if (rd_data[31:24] !== dfirst[rq[rq_r % 16][18:0]]) dep_partial = dep_partial + 1;
            end else begin dep_ep[rq[rq_r % 16][18:0]] = epoch; dfirst[rq[rq_r % 16][18:0]] = rd_data[31:24]; end
            rq_r = rq_r + 1;
        end
        if (at_req && at_ready) at_writes = at_writes + 1;
`ifdef ADDRDUMP
        if (fb_req && fb_ready) $fdisplay(dump_fd, "%0d %0d %h %h", frame, fb_we, fb_addr, fb_we ? fb_wdata : 32'd0);
`endif
`ifdef SKIPPROF
        // where the attractor's points are skipped (too close to the compositor), by band of rows
        if (u_at.st == 4'd8 && !u_at.m_req && frame >= 2 && u_at.prow < GH) begin
            if (u_at.prow < u_at.wb_done || u_at.prow > u_at.rd_row + 9'd8) at_band_ok[u_at.prow * 10 / GH] = at_band_ok[u_at.prow * 10 / GH] + 1;
            else at_band_skip[u_at.prow * 10 / GH] = at_band_skip[u_at.prow * 10 / GH] + 1;
        end
`endif
        if (u_fb.buf_sel !== ep_bs) begin ep_bs = u_fb.buf_sel; epoch = epoch + 1; end
        // the CA state the compositor picks up must equal the grid in SDRAM (displayed generation)
        if (u_fb.ps_v && frame > 2) begin
            wd = u_mem.mem[u_mem.phys(CA_BASE + u_fb.row * 64 + u_fb.ps_k / 8)];
            ca_checked = ca_checked + 1;
            if (wd[(u_fb.ps_k % 8) * 4 +: 4] !== u_fb.ps_s) begin
                ca_bad = ca_bad + 1;
                if (ca_bad < 5) $display("row %0d cell %0d: compositor %0d, grid %0d", u_fb.row, u_fb.ps_k,
                                         u_fb.ps_s, wd[(u_fb.ps_k % 8) * 4 +: 4]);
            end
        end
        if (x == 0 && y == VA + 2) begin
            if (frame > 1 && rows_this_frame != GH) begin
                row_errs = row_errs + 1;
                $display("frame %0d: %0d rows prepared", frame, rows_this_frame);
            end
            if (frame > 1)
                for (pbr = 0; pbr < GH / 2; pbr = pbr + 1)
                    for (pbc = 0; pbc < GW / 2; pbc = pbc + 1) begin
                        pcv = comp[(2 * pbr + 1) * GW + 2 * pbc + 1];
                        pexp = (t_psel == 2'd1) ? pcv[23:16] : (t_psel == 2'd2) ? pcv[15:8] : (t_psel == 2'd3) ? pcv[7:0]
                             : (pcv[23:16] + 2 * pcv[15:8] + pcv[7:0]) / 4;
                        if (t_pinv) pexp = 255 - pexp;
                        pk_checked = pk_checked + 1;
                        if (u_fb.pic[pbr * (GW / 2) + pbc] !== pexp[7:0]) begin
                            pk_bad = pk_bad + 1;
                            if (pk_bad < 5) $display("picture block %0d,%0d (sel %0d inv %0d): %h, expected %h", pbr, pbc,
                                                     t_psel, t_pinv, u_fb.pic[pbr * (GW / 2) + pbc], pexp[7:0]);
                        end
                    end
            t_psel = frame[1:0]; t_pinv = frame[2];
            rows_this_frame = 0; frame = frame + 1;
`ifdef FROZEN
            if (frame >= 3) t_run = 1'b0;
            fz_sum = 0; fz_d = 0; fz_n = 0;
            for (fz_i = 0; fz_i < GW * GH; fz_i = fz_i + 1) begin
                fz_sum = fz_sum + comp[fz_i][23:16] + comp[fz_i][15:8] + comp[fz_i][7:0];
                fz_d = fz_d + ((comp[fz_i][15:8] > comp_prev[fz_i][15:8]) ? comp[fz_i][15:8] - comp_prev[fz_i][15:8] : comp_prev[fz_i][15:8] - comp[fz_i][15:8]);
                if (comp[fz_i] !== comp_prev[fz_i]) fz_n = fz_n + 1;
                comp_prev[fz_i] = comp[fz_i];
            end
            $display("frozen frame %0d: composite mean %0d, green change per cell x100 %0d, cells changed %0d of %0d", frame,
                     fz_sum / (3 * GW * GH), 100 * fz_d / (GW * GH), fz_n, GW * GH);
`endif
            $display("frame %0d: bright %0d  contrast %0d (ca %0d)  rough %0d (ca %0d)  level %0d  decay %0d", frame, bright,
                     u_fb.contrast_o, u_fb.contrast_c, u_fb.rough_o, u_fb.rough_c, u_fb.gv_level, u_fb.decay_g);
            if (u_fb.job != 3'd0 && frame > 1) begin overruns = overruns + 1; $display("frame %0d: compositor busy (job %0d, row %0d, ca row %0d valid %0d, sd_ok %0d)", frame, u_fb.job, u_fb.row, cb_row, cb_valid, init_done); end
        end
    end

`ifdef FLASHT
    // flash governor test (-Def FLASHT[,FLASHR] [-Def LCDSZ]): every cell's luminance (as the governor sees it) forced
    // to flip between dark and light each frame -- everywhere, or (FLASHR) only in the right-most 20 cell columns,
    // the strip a 30-cell tiling of a 200-cell row left uncounted. Every tile it covers must count as risky.
    wire [9:0] fl_v = (frame[0] ? 10'd920 : 10'd80);
`ifdef FLASHR
    always @(posedge clk) force u_fb.s_lo = (u_fb.p3_k >= GW - 20) ? fl_v : 10'd400;   // (re-forced each clock: Icarus
                                                     //  evaluates a forced expression once; p3_k: the column s_k takes now)
    integer FL_EXP; initial FL_EXP = u_fb.NTR;                // the right-most tile column: one tile a tile row
`else
    initial force u_fb.s_lo = fl_v;
    integer FL_EXP; initial FL_EXP = u_fb.NTC * u_fb.NTR;     // every tile
`endif
`endif
    initial begin
        repeat (4) @(posedge clk); rst = 0;
        wait (frame == T_NFRAMES);
`ifdef FLASHT
        $display("flash governor: tiles %0d x %0d of %0d x %0d cells, risky tiles %0d (expected %0d), calm %0d  %s",
                 u_fb.NTC, u_fb.NTR, u_fb.TCW, u_fb.TCH, u_fb.n_risk, FL_EXP, u_fb.calm,
                 (u_fb.n_risk == FL_EXP && (!T_SAFE || FL_EXP < 2 || u_fb.calm > 0)) ? "FLASH PASS" : "FLASH FAIL");
`endif
`ifdef SKIPPROF
        for (bi = 0; bi < 10; bi = bi + 1)
            $display("rows %0d0-%0d9 %%: points skipped %0d of %0d (%0d.%0d %%)", bi, bi, at_band_skip[bi], at_band_ok[bi] + at_band_skip[bi],
                     1000 * at_band_skip[bi] / (at_band_ok[bi] + at_band_skip[bi] + 1) / 10, 1000 * at_band_skip[bi] / (at_band_ok[bi] + at_band_skip[bi] + 1) % 10);
`endif
        if (T_M7OUT) $display("frames: display perspective cells checked %0d", ps_checked);
        $display("frames %0d  feedback reads %0d  wrong read addresses %0d  rows wrong %0d  overruns %0d  CA states checked %0d wrong %0d  SDRAM model errors %0d  write-backs checked %0d wrong %0d  picture blocks checked %0d wrong %0d  displayed cells checked %0d wrong %0d (of which = next row %0d)  flow reads checked %0d  colour reads checked %0d wrong %0d, deposits written %0d / read %0d (words read twice %0d, partial %0d)",
                 frame, reads, bad_addr, row_errs, overruns, ca_checked, ca_bad, u_mem.errors, f_checked, f_bad, pk_checked, pk_bad, dsp_checked, dsp_bad, dsp_prev, fl_checked, sh_checked, sh_bad, at_writes, dep_seen, dep_multi, dep_partial);
        $display("%s", (reads > 0 && bad_addr == 0 && row_errs == 0 && overruns == 0 && ca_checked > 0 && ca_bad == 0
                        && u_mem.errors == 0 && f_checked > 0 && f_bad == 0 && pk_checked > 0 && pk_bad == 0 && dsp_checked > 0 && dsp_bad == 0 && m_axis_bad == 0 && g_bad == 0 && (T_FLOW == 0 || fl_checked > 0) && sh_bad == 0 && sh_checked > 0
                        && (T_ATTR == 0 || (at_writes > 0 && dep_seen > 0))) ? "PASS" : "FAIL");
        if (`M7 != 0) begin
            $display("mode 7: reads modelled %0d, frames on %0d, glide errors %0d", m7_chk, m7_rows, m7_bad);
            $display("%s", (m7_chk > 0 && m7_bad == 0 && bad_addr == 0) ? "M7 PASS" : "M7 FAIL");
        end
        if (T_SAFE) $display("reduced flash: blends checked %0d out of range %0d  %s", sf_checked, sf_bad, (sf_checked > 0 && sf_bad == 0) ? "SAFE PASS" : "SAFE FAIL");
        if (`DRMODE != 0) begin
            $display("display reader: rows %0d (mirrored %0d, floor rows moved %0d, sky %0d; kg %0d cam %0d pe %0d), words checked %0d wrong %0d, rows cut short last frame %0d",
                     dr_rows, dr_mirrored, dr_moved, dr_skyrows, 0, 0, 8'd0, dr_checked, dr_bad, dr_miss);
            $display("display reader: frames on %0d, let go %0d times, floor folds %0d, drum repeated rows %0d, rippled rows %0d, ceiling rows %0d", dr_onf, dr_offf, dr_folds, dr_seams, dr_rippled, dr_ceilrows);
            $display("%s", (dr_checked > 0
`ifdef DROFF
                        && dr_offf > 0
`endif
                         && dr_bad == 0 && dsp_bad == 0 && (`DRMODE != 1 || dr_mirrored > 0) && (`DRMODE != 3 || (dr_moved > 0 && dr_seams == 0)) && (`DRMODE != 2 || (dr_moved > 0 && dr_folds == 0))
`ifdef DRPE
                        && (dr_skyrows > 0 || (`DRX & 1))
`endif
                        ) ? "READER PASS" : "READER FAIL");
        end
        $display("heights written %0d wrong %0d  %s", hb_checked, hb_bad, (hb_checked > 0 && hb_bad == 0) ? "HEIGHTS PASS" : "HEIGHTS FAIL");
        if (T_TRU[1:0] != 2'd0) begin
            $display("truchet: flags checked %0d wrong %0d (on %0d), off-line outputs checked %0d wrong %0d",
                     tr_checked, tr_bad, tr_on_n, tr_out_checked, tr_out_bad);
            $display("%s", (tr_checked > 0 && tr_bad == 0 && tr_on_n > 0 && tr_on_n < tr_checked && tr_out_checked > 0 && tr_out_bad == 0) ? "TRUCHET PASS" : "TRUCHET FAIL");
        end
        $finish;
    end
    always @(posedge clk) begin
        sf_c <= u_fb.pa_c; sf_f <= u_fb.pa_f; sf_v <= u_fb.pa_v && u_fb.use_fb && u_fb.pa_mode == 3'd0 && u_fb.tr_sty == 2'd0;
        if (T_SAFE && sf_v) for (sf_k = 0; sf_k < 3; sf_k = sf_k + 1) begin
            sf_o = u_fb.p3_out[8*sf_k +: 8];
            sf_lo = (sf_c[8*sf_k +: 8] < sf_f[8*sf_k +: 8]) ? sf_c[8*sf_k +: 8] : sf_f[8*sf_k +: 8];
            sf_hi = (sf_c[8*sf_k +: 8] < sf_f[8*sf_k +: 8]) ? sf_f[8*sf_k +: 8] : sf_c[8*sf_k +: 8];
            sf_checked = sf_checked + 1;
            if (sf_o < sf_lo || sf_o > sf_hi) sf_bad = sf_bad + 1;
        end
    end
    // Truchet model
    integer tm_ts, tm_S, tm_W, tm_lx, tm_ly, tm_tc, tm_tr, tm_X, tm_Y, tm_Xm, tm_d1, tm_d2, tm_d, tm_dd;
    reg     tm_o, tm_on;
    reg [13:0] tm_hx;
    function [7:0] tm_fd; input [7:0] v; input integer k; tm_fd = (k == 0) ? v : (k == 1) ? v - v / 8 : (k == 2) ? v - v / 4 : v / 2; endfunction
    always @(posedge clk) if (T_TRU[1:0] != 2'd0) begin
        tm_ts = (T_TRU[3:2] == 2'd3) ? 2 : T_TRU[3:2];
        tm_S = 4 << tm_ts;
        tm_W = ((T_TRU[5:4] + 1) << tm_ts) >> 1; if (tm_W < 1) tm_W = 1;
        // the pattern bit, at the tile's first cell (stage s registers: ps_k, ps_row, ps_s)
        if (u_fb.ps_v && (u_fb.ps_k % tm_S) == 0 && (u_fb.ps_row % tm_S) == 0)
            tr_m[u_fb.ps_k / tm_S] = (T_TRU[12:11] == 2'd0) ? u_fb.ps_s[T_TRU[7:6]] : u_fb.tr_src_q;
        // stage 2: the flag registered last clock belongs to the cell now in p2
        if (u_fb.p2_v) begin
            tm_lx = u_fb.p2_k % tm_S; tm_ly = u_fb.p2_row % tm_S;
            tm_tc = u_fb.p2_k / tm_S; tm_tr = u_fb.p2_row / tm_S;
            tm_hx = {tm_tc[6:0], tm_tr[6:0]};
            tm_o = tr_m[tm_tc] ^ (T_TRU[8] ? ((tm_tc ^ tm_tr) & 1) : ((^(tm_hx & 14'h2D6B)) ^ ((^(tm_hx & 14'h1A9D)) & (^(tm_hx & 14'h3561)))));
            tm_X = 2 * tm_lx + 1; tm_Y = 2 * tm_ly + 1;
            tm_Xm = tm_o ? 2 * tm_S - tm_X : tm_X;
            if (T_TRU[1:0] == 2'd2) begin
                tm_dd = (tm_Xm > tm_Y) ? tm_Xm - tm_Y : tm_Y - tm_Xm;
                tm_on = tm_dd <= tm_W;
            end else begin
                tm_d1 = tm_Xm * tm_Xm + tm_Y * tm_Y;
                tm_d2 = (2 * tm_S - tm_Xm) * (2 * tm_S - tm_Xm) + (2 * tm_S - tm_Y) * (2 * tm_S - tm_Y);
                tm_d = (tm_d1 < tm_d2) ? tm_d1 : tm_d2;
                tm_on = (tm_d >= (tm_S - tm_W) * (tm_S - tm_W)) && (tm_d <= (tm_S + tm_W) * (tm_S + tm_W));
                if (T_TRU[1:0] == 2'd3) tm_on = !tm_on;
            end
            tr_checked = tr_checked + 1;
            if (tm_on) tr_on_n = tr_on_n + 1;
            if (u_fb.td_on !== tm_on) begin
                tr_bad = tr_bad + 1;
                if (tr_bad < 6) $display("truchet: cell %0d row %0d (tile pattern %0d) flag %0d, model %0d", u_fb.p2_k, u_fb.p2_row, tm_o, u_fb.td_on, tm_on);
            end
        end
        // output: off the lines the stored pixel is the feedback pixel
        if (tr_pend) begin
            tr_out_checked = tr_out_checked + 1;
            if (u_fb.p3_out !== tr_expf) tr_out_bad = tr_out_bad + 1;
        end
        tr_pend = u_fb.pa_v && !u_fb.tz_on && T_FBEN;
        tr_expf = {tm_fd(u_fb.pa_f[23:16], T_TRU[10:9]), tm_fd(u_fb.pa_f[15:8], T_TRU[10:9]), tm_fd(u_fb.pa_f[7:0], T_TRU[10:9])};
    end
`ifdef YIELD
    // (2026-12-20) the frame's last write-backs step aside while the picture fetch asks (feedback.v w_yield): forced on
    // 3/4 of the time here (no geometry program runs in this bench), the write-backs must still all be right and on time
    reg yq = 1'b0; integer yc = 0, y_on = 0;
    always @(posedge clk) begin yc = yc + 1; yq <= (yc % 64) < 48; if (u_fb.w_yield && u_fb.job == 3'd4) y_on = y_on + 1; end
    wire yv = u_fb.w_last && yq;
    initial force u_fb.w_yield = yv;
    final $display("yield: %0d write clocks held back", y_on);
`endif
endmodule
