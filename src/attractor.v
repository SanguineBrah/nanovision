// Strange attractor drawn as light into the feedback picture (the deposit engine's first user).
//
// Iterates the de Jong map   x' = sin(a y) - cos(b x),   y' = sin(c x) - cos(d y)
// (x, y in [-2, 2], Q2.14), up to `density` x 256 points per frame, and plots each point as a
// deposit: a write of `intensity` into the top byte of the feedback frame word at its cell (DQM
// masks the colour bytes), in whichever SDRAM buffer the compositor will read next -- rows it has
// already written back this frame (read next frame), or rows it has not reached yet in the frame
// being read (read later this frame). Points near the compositor's current row are skipped. The
// compositor adds a word's top byte as light to the feedback pixel; its own write-back writes
// whole words, so old deposits disappear once read. Through the feedback the points glow, trail
// and are carried by the transform, turbulence and flow.
//
// Parameters a..d are signed bytes: phase (turns) = p x v / 64 for v in Q2.14, i.e. a = 1 is
// about 0.4 rad per unit. The brain's drift moves them: the attractor morphs between curves,
// veils, dust and collapsed points.
//
// Map families (`family`), all on the one shared multiplier and the sine table:
//   0 de Jong   x' = sin(a y) - cos(b x),          y' = sin(c x) - cos(d y)
//   1 Clifford  x' = sin(a y) + c cos(a x),        y' = sin(b x) + d cos(b y), held at half scale (x
//               up to +-3): X' = sin(2a X) / 2 + c/128 cos(2a X), phase a X / 32 turns -- a, b up to +-pi,
//               c, d up to +-2 as in the classic map
//   2 IFS       chaos game of two complex maps, chosen at random each step:
//               z' = A z + 3/4  or  z' = B z - 3/4,  A = 0.75 (a + i b) / 128,  B = 0.75 (c + i d) / 128
//               (dragons, Levy curves, spirals, dendrites, dust; contracting unless |A| or |B| ~ 1)
//   3 IFS + sine fold: as 2, then x, y -> sin(pi/2 x), sin(pi/2 y) (the "sinusoidal" flame variation),
//               drawn at twice the scale
//   4 mandala   (spirograph-like dot mandalas from layered sines) not a map: dots on the
//               epicycle curve  z(t) = g (e^{it} + r1 e^{i(k1 t + p1)} + r2 e^{i(k2 t + p2)}), t stepping by
//               the golden ratio of a turn per dot from 0 each frame (any dot count spreads evenly and stays
//               put), k1 = 1 + n m1, k2 = 1 + n m2 (n-fold rotational symmetry, n = 3 + a[4:2] = 3..10,
//               m1 = a[7:5], m2 = c[7:5] signed), r1 = b / 128, r2 = d / 128; p1, p2 turn slowly at
//               different rates (the figure rotates and breathes). Square (x scaled by GH / GW: the cells per unit differ),
//               and filling the screen: g ~ 1.85 / (1 + |r1| + |r2|), so the figure's reach is ~92 % of the
//               half height whatever the radii. Dots a frame: drift's density walk (512 x (1 + density[6:3]),
//               dotted .. solid), but never fewer than the curve needs to be made out: its length
//               (~g (1 + |k1 r1| + |k2 r2|)) over ~0.7 cell a dot, up to 16384.
//
// Music phase portrait (`portrait`, overrides the family): each point is (s[t], s[t - d]) of the
// audio (24 kHz mono, audio_tap.v), t random within the last 512 samples (21 ms; pwin: 128, 5 ms -- a
// steady tone draws one crisp loop, changing sound jumps frame to frame), the delay
// d = 2|a| + 1 samples (0.04 .. 10.6 ms), the gain |b| / 16 (b = 16: full scale spans the screen; louder points are skipped).
// Tones draw rings and loops, chords braids, noise clouds; silence draws nothing (points within
// ~1/64 of the centre are skipped, or the centre would hold one bright dot).
//   pfilt: the samples go through two one-pole low-passes first (0 off, 1 / 2 / 3: coefficient
//         2^-3 / 2^-4 / 2^-5, about 500 / 250 / 120 Hz), so the portrait follows the bass and voice
//         fundamentals instead of cymbals and reverb: periodic music draws curves and rings, noise
//         stays a cloud (tested on real recordings; 3 also strings noise into curves)
//   pauto: the delay and gain follow the music instead of a / b: d = a quarter of the dominant
//         period (the mean gap between zero crossings of the ring's samples, h, glides 1/32 per
//         crossing; d = h / 2: a pure tone draws a circle, noise -- short gaps -- a cloud), and a
//         gain x1 .. x8 (power of two, set each frame) brings the running peak (instant attack,
//         release ~0.3 s) to the outer half of the screen
`default_nettype none
module attractor #(
    parameter H_ACTIVE = 1920,
    parameter V_ACTIVE = 1080,
    parameter CELL_LOG2 = 2           // cells of 2^CELL_LOG2 pixels square (2: 4 x 4, HDMI; 1: 2 x 2, LCD)
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        tick,            // once per frame (in blanking)
    input  wire [7:0]  intensity,       // light per point (0 = off)
    input  wire [7:0]  density,         // points per frame / 256
    input  wire [7:0]  pa, pb, pc, pd,  // map parameters (signed)
    input  wire [2:0]  family,          // map family (above; 4 mandala)
    input  wire        portrait,        // music phase portrait (above)
    input  wire [1:0]  pfilt,           //   its low-pass (above)
    input  wire        pauto,           //   delay and gain from the music (above; R_FORM bit 3 = 0)
    input  wire        pwin,            //   short window: t within the last 128 samples (5 ms), not 512
    input  wire        s_v,             // audio sample strobe (24 kHz)
    input  wire [15:0] s_q,             // the sample (signed)
    // from the compositor (feedback.v)
    input  wire        use_fb,
    input  wire        buf_sel,         // which SDRAM buffer is written this frame
    input  wire [8:0]  rd_row,          // row being prepared (its sources are being read)
    input  wire [8:0]  wb_done,         // rows written back this frame (0 .. wb_done-1)
    // SDRAM client (writes only)
    output reg         m_req = 1'b0,
    output wire        m_we,
    output reg  [20:0] m_addr = 21'd0,
    output wire [31:0] m_wdata,
    output wire [3:0]  m_wm,
    input  wire        m_ready,
    output reg  [15:0] points = 16'd0   // deposits written last frame
);
    localparam [9:0] GW = H_ACTIVE >> CELL_LOG2, GH = (V_ACTIVE + (1 << CELL_LOG2) - 1) >> CELL_LOG2;
    // cells per unit: the state's whole range (Q2.14, [-2, 2)) spans the screen, so the limit of the
    // number format is the screen's edge, not a visible line inside it
    localparam integer SX = GW / 4;
    localparam integer SY = GH / 4;
    // the mandala is round: x scaled by GH / GW -- 9/16 on HDMI's grid, 3/5 on the LCD's (800 x 480 at either cell
    // size: 1/2 + 1/16 + 1/32 = 0.594; 9/16 there would be 6 % too narrow)
    localparam SQ916 = (GW * 9 == GH * 16);
    assign m_we    = 1'b1;
    reg  [7:0]  inten_r = 8'd0;
    assign m_wdata = {inten_r, 24'd0};
    assign m_wm    = 4'b0111;                            // only the top byte

    // quarter-wave sine, Q1.14 amplitude (0..16383), 64 steps per quarter turn
    function [13:0] qsin; input [5:0] i;
        reg [13:0] q;
        begin
            case (i)
            6'd0: q = 14'd201;
            6'd1: q = 14'd603;
            6'd2: q = 14'd1005;
            6'd3: q = 14'd1406;
            6'd4: q = 14'd1806;
            6'd5: q = 14'd2205;
            6'd6: q = 14'd2603;
            6'd7: q = 14'd2999;
            6'd8: q = 14'd3393;
            6'd9: q = 14'd3785;
            6'd10: q = 14'd4175;
            6'd11: q = 14'd4563;
            6'd12: q = 14'd4948;
            6'd13: q = 14'd5330;
            6'd14: q = 14'd5708;
            6'd15: q = 14'd6083;
            6'd16: q = 14'd6455;
            6'd17: q = 14'd6822;
            6'd18: q = 14'd7186;
            6'd19: q = 14'd7545;
            6'd20: q = 14'd7900;
            6'd21: q = 14'd8249;
            6'd22: q = 14'd8594;
            6'd23: q = 14'd8934;
            6'd24: q = 14'd9268;
            6'd25: q = 14'd9597;
            6'd26: q = 14'd9920;
            6'd27: q = 14'd10237;
            6'd28: q = 14'd10548;
            6'd29: q = 14'd10852;
            6'd30: q = 14'd11150;
            6'd31: q = 14'd11441;
            6'd32: q = 14'd11726;
            6'd33: q = 14'd12003;
            6'd34: q = 14'd12273;
            6'd35: q = 14'd12536;
            6'd36: q = 14'd12791;
            6'd37: q = 14'd13038;
            6'd38: q = 14'd13278;
            6'd39: q = 14'd13509;
            6'd40: q = 14'd13733;
            6'd41: q = 14'd13948;
            6'd42: q = 14'd14154;
            6'd43: q = 14'd14353;
            6'd44: q = 14'd14542;
            6'd45: q = 14'd14723;
            6'd46: q = 14'd14895;
            6'd47: q = 14'd15058;
            6'd48: q = 14'd15212;
            6'd49: q = 14'd15356;
            6'd50: q = 14'd15492;
            6'd51: q = 14'd15618;
            6'd52: q = 14'd15735;
            6'd53: q = 14'd15842;
            6'd54: q = 14'd15940;
            6'd55: q = 14'd16028;
            6'd56: q = 14'd16106;
            6'd57: q = 14'd16175;
            6'd58: q = 14'd16234;
            6'd59: q = 14'd16283;
            6'd60: q = 14'd16323;
            6'd61: q = 14'd16352;
            6'd62: q = 14'd16372;
            6'd63: q = 14'd16382;
            endcase
            qsin = q;
        end
    endfunction
    // sin of a phase in turns (16 bits): signed Q2.14 result
    function [15:0] tsin; input [15:0] ph;
        reg [5:0] i; reg [13:0] m;
        begin
            i = ph[14] ? ~ph[13:8] : ph[13:8];
            m = qsin(i);
            tsin = ph[15] ? (~{2'b00, m} + 16'd1) : {2'b00, m};
        end
    endfunction

    reg  [15:0] x = 16'h0CCD, y = 16'h0666;             // state (Q2.14, two's complement)
    // jitter: the coarse sine table makes the map a finite lattice map, which falls into short cycles
    // (a few hundred points); +-256 (about a cell) of pseudo-random noise per step keeps the orbit
    // covering the whole attractor
    reg  [15:0] lfsr = 16'hACE1;
    wire [15:0] jit = {{7{lfsr[8]}}, lfsr[8:0]};        // -256 .. 255
    reg  [5:0]  st = 6'd0;
    reg  [2:0]  fam = 3'd0;                             // (latched per point)
    reg         ksel = 1'b0;                            // IFS: which map
    reg  [7:0]  kr = 8'd0, ki = 8'd0;                   // IFS: its coefficients
    reg  [15:0] q1 = 16'd0, q2 = 16'd0, q3 = 16'd0, q4 = 16'd0;   // (products are
    // registered before they are added: a multiply and an add in one clock fail timing)
    function [7:0] k75; input [7:0] v;                  // 0.75 v (signed)
        k75 = {v[7], v[7:1]} + {v[7], v[7], v[7:2]};
    endfunction
    reg  [7:0]  mp;                                     // multiplier operands
    reg  [15:0] mv;
    reg         tick_q = 1'b0;                      // tick, registered here: from top.v it crossed the chip into
    always @(posedge clk) tick_q <= tick;           // the multiplier inputs' load enables (timing)
    reg         tick_g /* synthesis syn_keep=1 */ = 1'b0;   // a copy for state 0's start gate alone (LCD timing:
    always @(posedge clk) tick_g <= tick;           //  tick_q's 128 loads stretched the gate's path into the multipliers)
    reg         use_fb_q = 1'b0;                    // the same for use_fb (feedback.v; a frame-long flag): else
    always @(posedge clk) use_fb_q <= use_fb;       // one of the 2x2 build's worst paths
    wire signed [23:0] prod = $signed(mp) * $signed(mv);
    wire [15:0] p7 = prod[22:7];                        // product / 128 (Q2.14)
    reg  [15:0] ph_r = 16'd0;                           // the table input: a phase from the last product (states
                                                        // 2..5), or the IFS point's x (22) then y (21)
    // one sine table for everything (a copy costs ~100 LUT);
    // cq adds the quarter turn (cos) in states 3 and 5
    reg         cq = 1'b0;
    always @(posedge clk) cq <= (st == 6'd2) || (st == 6'd4) || (st == 6'd13) || (st == 6'd15) || (st == 6'd30);
    wire [15:0] tq = tsin({ph_r[15:14] + {1'b0, cq}, ph_r[13:0]});
    reg  [15:0] s1 = 16'd0, c1 = 16'd0, s2 = 16'd0, c2 = 16'd0;
    reg  [15:0] lim = 16'd0, cnt = 16'd0;
    // pacing: points are drawn evenly over the frame, in step with the compositor (by row r,
    // (r + 1) / GH of them). Unpaced, the budget would be spent in the first third of the frame, so only
    // the rows the compositor passed meanwhile would lose the points skipped near it: a step in brightness.
    localparam integer AK = (256 * 256 + GH - 1) / GH;  // points per row per unit of density, x 256
    reg  [17:0] dstep = 18'd0;                   // (density x 256) / GH per row, x 256
    reg  [17:0] pace = 18'd0;
    reg  [8:0]  rd_rq = 9'd0;                        // rd_row, registered here (from feedback.v it crossed the chip
    always @(posedge clk) rd_rq <= rd_row;          // into the state machine: timing)
    wire [27:0] pprod = dstep * ({1'b0, rd_rq} + 10'd1);
    reg         pace_ok = 1'b0;                         // cnt < pace, a clock late (off the multiplier's output)
    always @(posedge clk) begin pace <= pprod[25:8]; pace_ok <= {2'b00, cnt} < pace; end
    // cnt < lim, registered (timing: lim -> the point's start -> the multiplier's operand mux); a
    // deposit being counted this clock is taken into account, so it is exact from one clock on
    reg         lim_ok = 1'b0;
    always @(posedge clk) lim_ok <= (st == 6'd8 && m_req && m_ready) ? (cnt + 16'd1 < lim) : (cnt < lim);
    reg  [8:0]  pcol = 9'd0, prow = 9'd0;
    // portrait: the last 1024 samples (one BSRAM), read twice per point
    reg  [15:0] ring [0:1023];
    reg  [9:0]  wp = 10'd0, ra = 10'd0;
    reg  [15:0] rq = 16'd0;
    // low-pass: two one-pole stages, Q16.4 state (21 bits: the step s - f spans twice the range)
    reg  signed [20:0] lp1 = 21'sd0, lp2 = 21'sd0;
    wire signed [20:0] lpx = {s_q[15], s_q, 4'd0};
    wire signed [20:0] le1 = lpx - lp1, le2 = lp1 - lp2;
    wire signed [20:0] ls1 = (pfilt == 2'd1) ? (le1 >>> 3) : (pfilt == 2'd2) ? (le1 >>> 4) : (le1 >>> 5);
    wire signed [20:0] ls2 = (pfilt == 2'd1) ? (le2 >>> 3) : (pfilt == 2'd2) ? (le2 >>> 4) : (le2 >>> 5);
    wire [15:0] w_q = (pfilt == 2'd0) ? s_q : lp2[19:4];   // what goes into the ring
    // auto delay: h = mean gap between sign changes (Q9.5, glides 1/32 per crossing)
    reg         w_sg = 1'b0;
    reg  [8:0]  zgap = 9'd0;
    reg  [13:0] zh = 14'd640;                            // 20 samples
    wire [13:0] zg5 = {zgap, 5'd0};
    wire signed [14:0] zdl = $signed({1'b0, zg5}) - $signed({1'b0, zh});
    wire signed [14:0] zst = zdl >>> 5;
    wire [7:0]  zd = (zh[13:6] == 8'd0) ? 8'd1 : zh[13:6];   // h / 2, at least 1
    // auto gain: running peak of |w| (attack instant, release 2^-13 a sample; 8 fraction bits)
    reg  [22:0] apk = 23'd0;
    wire [14:0] w_abs = w_q[15] ? (~w_q[14:0] + 16'd1) : w_q[14:0];
    reg  [6:0]  agm = 7'd8;                              // multiplier: 8 x 2^k (x1 .. x8)
    always @(posedge clk) begin
        if (s_v) begin
            ring[wp] <= w_q; wp <= wp + 1'b1;
            lp1 <= lp1 + ls1; lp2 <= lp2 + ls2;
            w_sg <= w_q[15];
            if (w_q[15] != w_sg) begin
                zh <= zh + zst[13:0];
                zgap <= 9'd1;
            end else if (zgap != 9'd511) zgap <= zgap + 9'd1;
            apk <= (w_abs > apk[22:8]) ? {w_abs, 8'd0} : apk - {13'd0, apk[22:13]};
        end
        if (tick_q) agm <= apk[22] ? 7'd8 : apk[21] ? 7'd16 : apk[20] ? 7'd32 : 7'd64;
        rq <= ring[ra];
    end
    wire [7:0]  pa_abs = pa[7] ? -pa : pa, pb_abs = pb[7] ? -pb : pb;
    wire [9:0]  dly = pauto ? {2'b00, zd} : {1'b0, pa_abs, 1'b1};   // auto, or 2|a| + 1 (|a| <= 128)
    // gain: s x |b| / 16 = s x (|b| / 2) / 8, the product registered first (timing); a point beyond the
    // Q2.14 range (off screen) is skipped, not clipped (clipping lined the screen's edges); tiny: within
    // 256 of the centre (1/64 of the half screen)
    reg  [23:0] pr = 24'd0;
    wire [15:0] gv = pr[18:3];
    wire        ovf = (pr[23:18] != 6'd0) && (pr[23:18] != 6'h3F);
    wire        tiny = (pr[23:11] == 13'd0) || (pr[23:11] == 13'h1FFF);
    reg         tiny_x = 1'b0, ovf_x = 1'b0;
    // plot: cell = centre + v x S / 16384 (unsigned maths on |v|, then the sign)
    wire [15:0] ax = x[15] ? -x : x, ay = y[15] ? -y : y;
    reg  [25:0] px = 26'd0, py = 26'd0;                 // (registered: timing)
    reg         sx = 1'b0, sy = 1'b0;
    // (family 3 is sine-folded into [-1, 1]: drawn at twice the scale, so it fills the screen like the others)
    wire [8:0]  dx = (fam == 3'd3) ? px[21:13] : px[22:14], dy = (fam == 3'd3) ? py[21:13] : py[22:14];
    wire [9:0]  col = sx ? GW / 2 - dx : GW / 2 + dx;
    wire [9:0]  rowc = sy ? GH / 2 - dy : GH / 2 + dy;
    // mandala (family 4): the curve's parameter, the two phases, the frequencies k = 1 + n m (at the frame)
    reg  [15:0] mt = 16'd0, mph1 = 16'd0, mph2 = 16'd0;
    reg  [7:0]  mk1 = 8'd1, mk2 = 8'd1;
    wire [3:0]  mn = 4'd3 + {1'b0, pa[4:2]};             // n-fold: 3 .. 10
    wire [2:0]  ma1 = pa[7] ? (~pa[7:5] + 3'd1) : pa[7:5], ma2 = pc[7] ? (~pc[7:5] + 3'd1) : pc[7:5];   // |m|
    wire [6:0]  mnm1 = mn * ma1, mnm2 = mn * ma2;        // n |m| (<= 40)
    // the gain g (x 64 / 1.85 ...: f = 944 / (idx + 0.5), idx = (128 + |b| + |d|) / 16) and its 9/16 for x
    wire [7:0]  mb_abs = pb[7] ? -pb : pb, md_abs = pd[7] ? -pd : pd;
    wire [8:0]  msum = 9'd128 + {1'b0, mb_abs} + {1'b0, md_abs};      // 128 (1) .. 384 (3)
    reg  [6:0]  mf = 7'd111, mfx = 7'd62;
    reg  [6:0]  mf_t;
    always @* begin
        case (msum[8:4])
            5'd8:  mf_t = 7'd111; 5'd9:  mf_t = 7'd99;  5'd10: mf_t = 7'd90; 5'd11: mf_t = 7'd82;
            5'd12: mf_t = 7'd76;  5'd13: mf_t = 7'd70;  5'd14: mf_t = 7'd65; 5'd15: mf_t = 7'd61;
            5'd16: mf_t = 7'd57;  5'd17: mf_t = 7'd54;  5'd18: mf_t = 7'd51; 5'd19: mf_t = 7'd48;
            5'd20: mf_t = 7'd46;  5'd21: mf_t = 7'd44;  5'd22: mf_t = 7'd42; 5'd23: mf_t = 7'd40;
            default: mf_t = 7'd39;
        endcase
    end
    // dots the curve needs: f (128 + |k1| |b| + |k2| |d|) / 4096 (x 256 dots), from the last frame's k
    // (pipelined over several clocks: once a frame is plenty, and in one clock it failed timing)
    reg  [5:0]  mk1a = 6'd1, mk2a = 6'd1;
    reg  [7:0]  mba = 8'd0, mda = 8'd0;
    reg  [13:0] mp1 = 14'd0, mp2 = 14'd0;
    reg  [14:0] mpl = 15'd128;
    reg  [21:0] mreq = 22'd0;
    wire [7:0]  mwalk = {3'd0, density[6:3], 1'b0} + 8'd2;            // drift's walk: 2 .. 32
    wire [7:0]  mneed = (mreq[21:12] > 10'd64) ? 8'd64 : mreq[19:12];
    wire [7:0]  dens = family[2] ? ((mneed > mwalk) ? mneed : mwalk) : density;
    always @(posedge clk) begin
        mk1a <= mk1[7] ? 6'd0 - mk1[5:0] : mk1[5:0]; mk2a <= mk2[7] ? 6'd0 - mk2[5:0] : mk2[5:0];
        mba  <= mb_abs; mda <= md_abs;
        mp1  <= mk1a * mba; mp2 <= mk2a * mda;
        mpl  <= 15'd128 + {1'b0, mp1} + {1'b0, mp2};
        mreq <= mf * mpl;
    end
    // the mandala's sum of the three terms (each Q1.14 at most), 18 bits
    wire [17:0] mxs = {{2{c1[15]}}, c1} + {{2{q4[15]}}, q4} + {{2{q2[15]}}, q2};
    wire [17:0] mys = {{2{s1[15]}}, s1} + {{2{q3[15]}}, q3} + {{2{q1[15]}}, q1};
    // the table gives sin / cos at the centre of a 1/256-turn step, so a fast term (k up to 41) would hold
    // still across each step and the curve become short chords off its axis. Each term (X, Y) is therefore
    // turned on by what is left of its phase, d = phase - step centre (-128 .. 127 of 65536 turn):
    // X - d' Y, Y + d' X, d' = d 2 pi / 65536 = (d pi / 4) / 8192 (the shared multiplier, 6 clocks a dot)
    function [7:0] mdsc; input [7:0] ph;                 // d pi / 4 (0.781), d = ph - 128 (signed)
        reg [7:0] d;
        begin
            d = {~ph[7], ph[6:0]};
            mdsc = {d[7], d[7:1]} + {{2{d[7]}}, d[7:2]} + {{5{d[7]}}, d[7:5]};
        end
    endfunction
    reg  [7:0]  mdl1 = 8'd0, mdl2 = 8'd0;               // th1's, th2's low byte (t's is mt's)
    reg  [11:0] mex = 12'd0, mey = 12'd0;               // the turns' sums: sum d' Y, sum d' X
    reg  [11:0] mcr = 12'd0;                            // d' x a term (|d pi / 4| <= 100: 9 bits), registered: summed
    always @(posedge clk) mcr <= {{3{prod[23]}}, prod[21:13]};   //  a state later (HDMI timing)
    wire [17:0] mxc = mxs - {{6{mex[11]}}, mex};
    wire [17:0] myc = mys + {{6{mey[11]}}, mey};
    // the multiplier's operands: which source each state loads, decoded once (shared by every bit)
    // instead of in each bit's mux (~490 LUT, 20 a bit). Decoded a clock ahead, from the next state
    // (st_n, the same transitions as the state machine below; checked in simulation), into registers: the state
    // register and the point-start gate would otherwise reach the multiplier's inputs through the decode and the
    // mux (HDMI's worst paths). State 0 loads every clock (nothing reads the product before the next state), from `family` as it is.
    wire        start = intensity != 8'd0 && use_fb_q && lim_ok && pace_ok && !tick_g;
    reg  [5:0]  st_n;
    always @* begin
        st_n = st;
        case (st)
            6'd0:  if (start) st_n = portrait ? 6'd23 : family[2] ? 6'd13 : family[1] ? 6'd16 : 6'd1;
            6'd1:  st_n = 6'd2;   6'd2:  st_n = 6'd3;   6'd3:  st_n = 6'd4;   6'd4:  st_n = 6'd5;
            6'd5:  st_n = fam[0] ? 6'd10 : 6'd6;
            6'd6:  st_n = 6'd7;   6'd10: st_n = 6'd11;  6'd11: st_n = 6'd12;  6'd12: st_n = 6'd7;
            6'd16: st_n = 6'd17;  6'd17: st_n = 6'd18;  6'd18: st_n = 6'd19;  6'd19: st_n = 6'd20;
            6'd20: st_n = 6'd22;  6'd22: st_n = 6'd21;  6'd21: st_n = 6'd7;
            6'd13: st_n = 6'd14;  6'd14: st_n = 6'd15;  6'd15: st_n = 6'd29;  6'd29: st_n = 6'd30;
            6'd30: st_n = 6'd31;  6'd31: st_n = 6'd32;  6'd32: st_n = 6'd33;  6'd33: st_n = 6'd37;
            6'd37: st_n = 6'd38;  6'd38: st_n = 6'd39;  6'd39: st_n = 6'd40;  6'd40: st_n = 6'd41;
            6'd41: st_n = 6'd42;  6'd42: st_n = 6'd34;  6'd34: st_n = 6'd35;  6'd35: st_n = 6'd36;
            6'd36: st_n = 6'd7;
            6'd23: st_n = 6'd24;  6'd24: st_n = 6'd25;  6'd25: st_n = 6'd26;  6'd26: st_n = 6'd27;
            6'd27: st_n = 6'd28;
            6'd28: st_n = ((tiny_x && tiny) || ovf_x || ovf) ? 6'd0 : 6'd7;
            6'd7:  st_n = 6'd9;   6'd9:  st_n = 6'd8;
            default: if (!m_req) begin
                         if (!(prow < wb_done) && !(prow > rd_rq + 9'd8 && prow != 9'd511)) st_n = 6'd0;
                     end else if (m_ready) st_n = 6'd0;
        endcase
        if (rst) st_n = 6'd0;
    end
    // the sources each state loads (F: hold; E: state 0's, from family)
    function [7:0] opsel; input [5:0] sn; input f0;
        case (sn)
            6'd0:  opsel = {4'hE, 4'hE};                                     // mt, mk1 / y, a
            6'd1:  opsel = {4'd0, f0 ? 4'd0 : 4'd1};                        // x; a / b
            6'd2:  opsel = {4'd0, f0 ? 4'd1 : 4'd2};                        // x; b / c
            6'd3:  opsel = {4'd1, f0 ? 4'd1 : 4'd3};                        // y; b / d
            6'd5:  opsel = {4'd3, 4'd2};                                     // c1; c
            6'd10: opsel = {4'd4, 4'd3};                                     // c2; d
            6'd13: opsel = {4'hF, 4'd5};                                     // k2
            6'd16: opsel = {4'd0, 4'd6};                                     // x; kr
            6'd17: opsel = {4'd1, 4'd7};                                     // y; ki
            6'd18: opsel = {4'd0, 4'd7};                                     // x; ki
            6'd19: opsel = {4'd1, 4'd6};                                     // y; kr
            6'd29: opsel = {4'd6, 4'd1};                                     // s2; b
            6'd30: opsel = {4'd4, 4'hF};                                     // c2
            6'd31: opsel = {4'd6, 4'd3};                                     // s2; d
            6'd32: opsel = {4'd4, 4'hF};                                     // c2
            6'd33: opsel = {4'd5, 4'd8};                                     // s1; d' t
            6'd37: opsel = {4'd3, 4'hF};                                     // c1
            6'd38: opsel = {4'd9, 4'd9};                                     // q3; d' th1
            6'd39: opsel = {4'd10, 4'hF};                                    // q4
            6'd40: opsel = {4'd7, 4'd10};                                    // q1; d' th2
            6'd41: opsel = {4'd8, 4'hF};                                     // q2
            6'd34: opsel = {4'd11, 4'd11};                                   // the sums x g
            6'd35: opsel = {4'd12, 4'd12};
            6'd24: opsel = {4'd13, 4'hF};                                    // s[t]
            6'd25: opsel = {4'hF, 4'd13};                                    // the gain
            6'd26: opsel = {4'd13, 4'hF};                                    // s[t - d]
            default: opsel = 8'hFF;
        endcase
    endfunction
    // (fam as it will be in the next state: latched at the start)
    wire        fam0_n = (st == 6'd0 && start) ? (!portrait && family[0]) : fam[0];
    reg  [3:0]  mvs = 4'hF, mps = 4'hF;
    // (states 28, 7, 9 and the deposit read no product: they load state 0's operands, so the deposit's handshake and
    //  the point's on-screen test stay out of the decode)
    reg  [5:0]  st_d;                                   // st_n for the decode: written out again without the
    always @* begin                                     //  deposit's handshake (synthesis kept it in the path)
        st_d = 6'd0;
        case (st)
            6'd0:  if (start) st_d = portrait ? 6'd23 : family[2] ? 6'd13 : family[1] ? 6'd16 : 6'd1;
            6'd1:  st_d = 6'd2;   6'd2:  st_d = 6'd3;   6'd3:  st_d = 6'd4;   6'd4:  st_d = 6'd5;
            6'd5:  st_d = fam[0] ? 6'd10 : 6'd6;
            6'd6:  st_d = 6'd7;   6'd10: st_d = 6'd11;  6'd11: st_d = 6'd12;  6'd12: st_d = 6'd7;
            6'd16: st_d = 6'd17;  6'd17: st_d = 6'd18;  6'd18: st_d = 6'd19;  6'd19: st_d = 6'd20;
            6'd20: st_d = 6'd22;  6'd22: st_d = 6'd21;  6'd21: st_d = 6'd7;
            6'd13: st_d = 6'd14;  6'd14: st_d = 6'd15;  6'd15: st_d = 6'd29;  6'd29: st_d = 6'd30;
            6'd30: st_d = 6'd31;  6'd31: st_d = 6'd32;  6'd32: st_d = 6'd33;  6'd33: st_d = 6'd37;
            6'd37: st_d = 6'd38;  6'd38: st_d = 6'd39;  6'd39: st_d = 6'd40;  6'd40: st_d = 6'd41;
            6'd41: st_d = 6'd42;  6'd42: st_d = 6'd34;  6'd34: st_d = 6'd35;  6'd35: st_d = 6'd36;
            6'd36: st_d = 6'd7;
            6'd23: st_d = 6'd24;  6'd24: st_d = 6'd25;  6'd25: st_d = 6'd26;  6'd26: st_d = 6'd27;
            6'd27: st_d = 6'd28;
            default: st_d = 6'd0;
        endcase
        if (rst) st_d = 6'd0;
    end
    always @(posedge clk) {mvs, mps} <= opsel(st_d, fam0_n);
    // synthesis translate_off
    reg  [5:0]  st_n_q = 6'd0;
    always @(posedge clk) begin
        st_n_q <= st_n;
        if (!rst && st != st_n_q && $time > 100) $display("ATTRACTOR NEXT-STATE MISMATCH at %0t: st %0d, predicted %0d", $time, st, st_n_q);
    end
    // synthesis translate_on
    wire [7:0]  mds = mdsc(mps[1] ? mdl2 : mps[0] ? mdl1 : mt[7:0]);   // (8: t, 9: th1, 10: th2)
    always @(posedge clk) begin
        case (mvs)
            4'd0: mv <= x;  4'd1: mv <= y;  4'd2: mv <= mt; 4'd3: mv <= c1; 4'd4: mv <= c2; 4'd5: mv <= s1; 4'd6: mv <= s2;
            4'd7: mv <= q1; 4'd8: mv <= q2; 4'd9: mv <= q3; 4'd10: mv <= q4; 4'd11: mv <= mxc[16:1]; 4'd12: mv <= myc[16:1];
            4'd13: mv <= rq; 4'd14: mv <= family[2] ? mt : y;
            default: ;
        endcase
        case (mps)
            4'd0: mp <= pa; 4'd1: mp <= pb; 4'd2: mp <= pc; 4'd3: mp <= pd; 4'd4: mp <= mk1; 4'd5: mp <= mk2;
            4'd6: mp <= kr; 4'd7: mp <= ki; 4'd8, 4'd9, 4'd10: mp <= mds; 4'd11: mp <= {1'b0, mfx}; 4'd12: mp <= {1'b0, mf};
            4'd13: mp <= pauto ? {1'b0, agm} : {1'b0, pb_abs[7:1]}; 4'd14: mp <= family[2] ? mk1 : pa;
            default: ;
        endcase
    end
    always @(posedge clk) begin
        if (tick_q) begin
            lim <= {dens, 8'd0}; points <= cnt; cnt <= 16'd0; dstep <= dens * AK;
            mt <= 16'd0; mph1 <= mph1 + 16'd53; mph2 <= mph2 - 16'd31;
            mf <= mf_t;
            mfx <= {1'b0, mf_t[6:1]} + {4'd0, mf_t[6:4]} + (SQ916 ? 7'd0 : {5'd0, mf_t[6:5]});   // (5:3 LCD: + 1/32)
            mk1 <= pa[7] ? 8'd1 - {1'b0, mnm1} : 8'd1 + {1'b0, mnm1};
            mk2 <= pc[7] ? 8'd1 - {1'b0, mnm2} : 8'd1 + {1'b0, mnm2};
            inten_r <= intensity;
        end
        case (st)
            6'd0: begin                                 // a y (de Jong, Clifford); IFS: re x
                if (start) begin
                    fam <= portrait ? 3'd0 : family;
                    if (portrait) begin
                        ra <= wp - 10'd1 - (pwin ? {3'b000, lfsr[6:0]} : {1'b0, lfsr[8:0]});
                        lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
                        st <= 6'd23;
                    end else if (family[2]) begin               // mandala: sin / cos t; k1 t
                        ph_r <= mt;
                        st <= 6'd13;
                    end else if (family[1]) begin
                        ksel <= lfsr[0];
                        kr <= k75(lfsr[0] ? pc : pa); ki <= k75(lfsr[0] ? pd : pb);
                        st <= 6'd16;
                    end else begin
                        st <= 6'd1;
                    end
                end
            end
            6'd1: begin ph_r <= fam[0] ? prod[20:5] : prod[21:6]; st <= 6'd2; end
            6'd2: begin s1 <= tq; ph_r <= fam[0] ? prod[20:5] : prod[21:6]; st <= 6'd3; end
            6'd3: begin c1 <= tq; ph_r <= fam[0] ? prod[20:5] : prod[21:6]; st <= 6'd4; end
            6'd4: begin s2 <= tq; ph_r <= fam[0] ? prod[20:5] : prod[21:6]; st <= 6'd5; end
            6'd5: begin
                c2 <= tq;
                st <= fam[0] ? 6'd10 : 6'd6;
            end
            6'd6: begin                                  // the new point (de Jong)
                x <= s1 - c1 + jit; y <= s2 - c2 - jit;
                lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
                st <= 6'd7;
            end
            6'd10: begin q1 <= p7; st <= 6'd11; end      // d cos(b y)
            6'd11: begin q2 <= p7; st <= 6'd12; end
            6'd12: begin                                 // the new point (Clifford)
                x <= {s1[15], s1[15:1]} + q1 + jit; y <= {s2[15], s2[15:1]} + q2 - jit;
                lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
                st <= 6'd7;
            end
            6'd16: begin st <= 6'd17; end                  // IFS: re x
            6'd17: begin q1 <= p7; st <= 6'd18; end        // im y
            6'd18: begin q2 <= p7; st <= 6'd19; end        // im x
            6'd19: begin q3 <= p7; st <= 6'd20; end        // re y
            6'd20: begin q4 <= p7; ph_r <= q1 - q2 + (ksel ? 16'hD000 : 16'h3000); st <= 6'd22; end   // x: -/+ 3/4
            6'd22: begin
                x <= fam[0] ? tq : ph_r;                 // the new point's x (family 3: sine-folded)
                ph_r <= q3 + q4;                         // then its y
                lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
                st <= 6'd21;
            end
            6'd21: begin                                 // the new point (IFS; family 3: sine fold)
                y <= fam[0] ? tq : ph_r;
                st <= 6'd7;
            end
            // mandala: z = (e^{it} + r1 e^{i th1} + r2 e^{i th2}) / 2, th = k t + p (cq: cos in 14, 29, 31)
            6'd13: begin s1 <= tq; q1 <= prod[15:0] + mph1; st <= 6'd14; end          // sin t; th1
            6'd14: begin c1 <= tq; q2 <= prod[15:0] + mph2; ph_r <= q1; mdl1 <= q1[7:0]; st <= 6'd15; end   // cos t; th2
            6'd15: begin s2 <= tq; mdl2 <= q2[7:0]; st <= 6'd29; end                             // sin th1
            6'd29: begin c2 <= tq; ph_r <= q2; st <= 6'd30; end              // cos th1
            6'd30: begin q3 <= p7; s2 <= tq; st <= 6'd31; end                          // r1 sin th1; sin th2
            6'd31: begin q4 <= p7; c2 <= tq; st <= 6'd32; end                // r1 cos th1; cos th2
            6'd32: begin q1 <= p7; st <= 6'd33; end                                    // r2 sin th2
            6'd33: begin q2 <= p7; st <= 6'd37; end              // r2 cos th2
            6'd37: begin st <= 6'd38; end                                  // the turns: t
            6'd38: begin mex <= mcr; st <= 6'd39; end
            6'd39: begin mey <= mcr; st <= 6'd40; end                            // th1
            6'd40: begin mex <= mex + mcr; st <= 6'd41; end
            6'd41: begin mey <= mey + mcr; st <= 6'd42; end                            // th2
            6'd42: begin mex <= mex + mcr; st <= 6'd34; end
            6'd34: begin mey <= mey + mcr; st <= 6'd35; end                   // x: the sum x g
            6'd35: begin x <= {p7[13:0], 2'b00}; st <= 6'd36; end
            6'd36: begin                                 // the new dot (mandala); the next t
                y <= {p7[13:0], 2'b00};
                mt <= mt + 16'd40503;
                st <= 6'd7;
            end
            6'd23: begin ra <= ra - dly; st <= 6'd24; end                     // portrait (s[t] being read)
            6'd24: begin st <= 6'd25; end                           // s[t], straight into mv (s[t - d] being read)
            6'd25: begin st <= 6'd26; end
            6'd26: begin pr <= prod; st <= 6'd27; end               // x's product; s[t - d]
            6'd27: begin x <= gv; tiny_x <= tiny; ovf_x <= ovf; pr <= prod; st <= 6'd28; end
            6'd28: begin                                                      // the new point
                y <= gv;
                st <= ((tiny_x && tiny) || ovf_x || ovf) ? 6'd0 : 6'd7;       // (silence, off screen: nothing)
            end
            6'd7: begin                                  // its distance from the centre
                px <= ax * SX; py <= ay * SY; sx <= x[15]; sy <= y[15];
                st <= 6'd9;
            end
            6'd9: begin                                  // its cell
                pcol <= col[8:0]; prow <= (rowc < GH && col < GW) ? rowc[8:0] : 9'd511;   // (off screen: skipped)
                st <= 6'd8;
            end
            default: begin                               // deposit (or skip), then the next point
                if (!m_req) begin
                    if (prow < wb_done) begin
                        m_addr <= (buf_sel ? 21'h40000 : 21'd0) | {3'd0, prow, pcol};   // read next frame
                        m_req <= 1'b1;
                    end else if (prow > rd_rq + 9'd8 && prow != 9'd511) begin
                        m_addr <= (buf_sel ? 21'd0 : 21'h40000) | {3'd0, prow, pcol};   // read later this frame
                        m_req <= 1'b1;
                    end else st <= 6'd0;                 // too close to the compositor: skip
                end else if (m_ready) begin
                    m_req <= 1'b0; cnt <= cnt + 1'b1; st <= 6'd0;
                end
            end
        endcase
        if (rst) begin st <= 6'd0; m_req <= 1'b0; end
    end
endmodule
`default_nettype wire
