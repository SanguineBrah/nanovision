// Compositor: draws the CA grid (GW x GH cells of 2^CELL_LOG2 pixels square: 4 x 4 on HDMI, 2 x 2 on
// the LCD) mixed with video feedback.
//
// While grid row r is on screen (2^CELL_LOG2 output lines), the next row r+1 is prepared:
//   1. for each cell c, the feedback source point is (u, v) = centre + M (c - cx, r - cy) + shift,
//      M = s [cos -sin; sin cos] (zoom s, rotation theta), wrapped around the torus, and the
//      previous composite frame's pixel there is read from SDRAM (in order, one per clock when
//      neighbouring cells fall in the same SDRAM row);
//   2. the CA cell's palette colour is combined with that pixel (decayed, colour-shifted) by the
//      blend mode, and the result is written to a display line buffer and a staging buffer;
//   3. the staging buffer is written to SDRAM as row r+1 of the current frame, which becomes
//      the feedback source for the next frame.
// Row 0 is prepared in vertical blanking, where the frame's transform is also set up and the
// two SDRAM frame buffers swap. With feedback off (or the SDRAM not ready) the CA is shown as is.
//
// Blend modes: 0 mix (lerp by `mix`), 1 max, 2 add (wrap-around), 3 xor, 4 difference,
//              5 key (feedback only where the CA cell is in state 0).
// Truchet tiles (`truchet`, after any blend mode): the grid is cut into square tiles of S = 4, 8 or
// 16 cells; each tile is one of two mirror-image patterns, picked by a bit of the automaton state at
// its top-left cell (latched on the tile's first row, so a tile keeps one pattern for the frame).
// The blend shows only on the pattern's lines; elsewhere the feedback alone (black without
// feedback). Neighbouring tiles' lines join: arcs make woven knots and rivers, diagonals a maze.
//   [1:0] style: 0 off, 1 quarter arcs, 2 diagonals (maze), 3 arcs inverted (lines cut out)
//   [3:2] tile: 4 << n cells (n = 3 as 2);  [5:4] line width (1 .. 4 eighths of the tile)
//   [7:6] which state bit picks the pattern (reduced flash: bits 2 / 3 only, slower flips)
//   [8]   0: the pattern bit is XORed with a fixed pseudo-random bit per tile (a maze even where the
//         automaton is uniform); 1: with a checkerboard instead (a regular weave)
//   [10:9] off the lines the feedback fades: x1, x7/8, x3/4, x1/2 per frame (lines stand out)
//   [12:11] what picks the pattern: 0 the automaton state bit [7:6]; 1 the feedback picture's
//         brightness at the tile corner, bit 4 + [7:6] (the lines' own glow decides the next tiles: a
//         loop through the feedback's zoom / rotation); 2 the noise field there, the same bit
// Latency: 5 clocks from (x, y, de, hs, vs) to the outputs.
module feedback #(
    parameter H_ACTIVE = 1920,
    parameter V_ACTIVE = 1080,
    parameter H_TOTAL  = 2200,      // (line length, for the geometry engine's timing)
    parameter V_TOTAL  = 1125,      // (frame length in lines, for the geometry engine's timing)
    parameter CELL_LOG2 = 2         // a cell is 2^CELL_LOG2 pixels square: 2 (4 x 4) on HDMI, 1 (2 x 2) on the LCD
) (
    input  wire        clk,
    input  wire        rst,
    input  wire [11:0] x,
    input  wire [11:0] y,
    input  wire        de, hs, vs,

    // CA row buffer (cyclic_ca.v cbuf: ca_state = cell ca_addr one clock later) and palette
    output reg  [8:0]  ca_addr,
    input  wire [3:0]  ca_state,
    output wire [8:0]  ca_req,       // row wanted from the CA ...
    input  wire        ca_valid,     // ... is loaded
    input  wire [16*24-1:0] palette,

    // noise field (noise_field.v): value of cell ca_addr in buffer nf_buf, 1 clock later
    output reg  [1:0]  nf_buf = 2'd0,
    input  wire [7:0]  nf,
    input  wire [8:0]  nf_ready,     // rows of the field ready this frame
    input  wire [7:0]  fld_mdepth,   // signed: local mix   = mix   + (field - 128) * depth / 128
    input  wire [7:0]  fld_ddepth,   // signed: local decay = decay + (field - 128) * depth / 128
    input  wire        show_field,   // show the field instead (greyscale)
    // what drives the local mix / decay above: 0 the noise field, 1 the feedback pixel's own
    // brightness (the picture steers its persistence: a nonlinear feedback gain), 2 the CA state
    // (each state its own persistence); show_field then shows that instead
    input  wire [1:0]  fld_src,
    // local blend: {threshold [13:6], mask source [5:4] (0 field, 1 picture, 2 CA), mode [3:1], on [0]}:
    // cells whose source value is >= the threshold blend with the other mode -- harsh modes (add-wrap,
    // xor) in patches instead of over the whole picture
    input  wire [13:0] loc,

    // parameters
    input  wire        fb_en,
    input  wire [2:0]  mode,
    input  wire [7:0]  mix,          // feedback weight (mode 0) / CA weight reduction (mode 2)
    input  wire [7:0]  decay,        // feedback brightness multiplier /256
    input  wire [7:0]  zoom,         // signed: scale = 1 + zoom/512
    input  wire [7:0]  rot,          // signed: theta = rot/1024 rad
    input  wire [7:0]  tx, ty,       // signed: shift in 1/16 cell per frame
    input  wire [7:0]  cxo, cyo,     // signed: zoom/rotation centre = (GW/2 + 2 cxo, GH/2 + cyo) cells
    input  wire [7:0]  shift,        // colour shift per pass: (+1, +2, +3) x shift on (r, g, b)
    // deposits (attractor.v): light written into the top byte of feedback frame words; added to
    // the feedback pixel when read. For the deposit engine: which buffer is written this frame,
    // the row being prepared, and how many rows have been written back this frame
    output wire        dep_buf_sel,
    output wire [8:0]  dep_row,
    output reg  [8:0]  wb_done = 9'd0,
    output wire        dep_use_fb,
    output reg  [15:0] overruns = 16'd0,   // frames whose last row was still being prepared (since power-up)
    output wire        slot_miss,          // a row's slot came while the last row's job still ran: that row skipped
    // turbulence: a two-shear sine flow on the feedback source. Each row's source moves sideways
    // by A sin(phase_y + k row), each column's up / down by A sin(phase_x + k col), and both
    // phases drift. Each shift depends only on the other coordinate, so the flow is
    // area-preserving; iterated through the feedback it mixes chaotically (standard-map style).
    input  wire [7:0]  turb_amp,     // A, 1/32 cell per unit (0 = off)
    input  wire [7:0]  turb_scale,   // k = 16 n / 65536 turns per cell: wavelength 4096 / n cells
    input  wire [7:0]  turb_speed,   // phase drift per frame: 16 n / 65536 turns (y 1.5x as fast); signed
                                     // (the brain's gusts reverse the wind)
    // weather: the shears meander and gather into storms, so the sine lattice breaks up.
    // meander [3:0] B, [7:4] k2: each row's sideways shear phase is bent along the row by
    // B sin(pm + k2 col) (B: n x 2048 / 65536 turns at most), each column's by B sin(pm' + k2 row)
    // (k2 = 32 n / 65536 turns per cell: wavelength 2048 / n cells); pm creeps at half the wind.
    // storm [0] on, [2:1] source (field, picture, CA, field xor picture), [3] invert, [7:4] threshold:
    // the strength is scaled per cell by 2 (v - 16 thr) (0 .. 1), v from the row above
    input  wire [7:0]  turb_meander,
    input  wire [7:0]  turb_storm,
    // optics, applied as each row is written back, so they compound frame after frame.
    // dof (depth of field) [0] on, [2:1] depth source (field, picture, automaton, field xor picture),
    // [4:3] depth of the focus zone (0 deep .. 3 shallow), [15:8] focus: cells whose depth is far
    // from the focus are blurred (up to the stable limit) and lose any sharpening
    input  wire [15:0] dof,
    // Mode 7 (perspective floor / ceiling): row r of the read is scaled about the transform's centre by
    // sigma(r) = 1 / D, D = 1 + p (r - horizon) 2^M7SH / 65536 -- the vanishing row is GH 2^(16 - M7SH) / p
    // above the horizon row (8 = ~GH / p rows at 1080p). m7_p signed tilt (0 = flat: bit-exact the plain
    // transform; > 0 floor, < 0 ceiling), m7_h horizon (pivot) row x GH / 256; both glide one step a frame.
    // m7_cfg [0] on (else the tilt glides to 0), [2:1] cap: sigma <= 1.25, 1.5, 2, 3 (rows past it are a
    // flat band; reduced flash: <= 1.5, and sigma >= 1/2 instead of 1/4), [3] fog: depth of field by
    // distance (sigma) instead of its source
    input  wire [7:0]  m7_p,
    input  wire [7:0]  m7_h,
    input  wire [3:0]  m7_cfg,
    // the geometry engine's SDRAM port (the display rows it fetches): below the CA and the compositor, above the
    // attractor's deposits (top.v's arbiter chain)
    output wire        dr_req,
    output wire [20:0] dr_addr,
    input  wire        dr_ready,
    input  wire        dr_rvalid,
    output wire [7:0]  dr_miss,
    output wire [3:0]  dr_cuty,          // the last cut's line / 128 (geng.v)
    // the geometry engine's program port (control-register writes: 63 / 81 / 82, geng.v)
    input  wire        gp_wr,
    input  wire [7:0]  gp_wa,
    input  wire [15:0] gp_wd,
    output wire [15:0] gp_stat,          // {1 (the engine is present), instructions in its last event}
    // write-back filter: the frame is written back for the next pass as C + f (N - 4C) / 512 per
    // channel (N: sum of the 4 neighbours, edges clamped), f signed. f > 0 diffuses (blur; at most
    // ~0.25, the stable limit, so it never oscillates in time); f < 0 sharpens: fine detail grows
    // until the channels saturate, which lets spots and stripes form. The display shows the
    // unfiltered composite; rows are written back one row late (the row below is needed).
    input  wire [7:0]  filt,
    // thermal erosion (erode = 1, instead of blur / sharpen): each channel is a height field, and
    // across every edge to the 4 neighbours the excess of the height difference over the talus T
    // slides downhill: out = C + k (sum over n of sign(n - C) max(|n - C| - T, 0)) / 512 with
    // k = min(|filt|, 64). What one cell loses its neighbour gains (up to rounding), so steep
    // one-cell grain collapses while plateaus, slopes at the talus angle and terraces remain.
    // T = 0 is plain blur.
    input  wire        erode,
    input  wire [7:0]  talus,
    // sub-cell motion: each frame a fraction of a cell (the same for the whole frame) is added to
    // the source point before it is rounded down, so motion slower than half a cell per frame
    // still happens on average instead of freezing (a still picture is unaffected). The
    // fractions follow a low-discrepancy sequence, not random numbers: steps of 1/sqrt(2) (x) and
    // sqrt(2) - 1 (y) of a cell per frame. Successive rounding errors cancel instead of adding up
    // like a random walk (modelled over 100 s, all speeds: ~0.6 / 0.9 cells off the true path on
    // average, vs 2-10 with random fractions), and slow motion steps at near-regular intervals.
    // (Each axis is rounded on its own, so what counts is each sequence's own spacing; R2's
    // 0.7549, close to 3/4, made slow motion come in bursts.)
    input  wire        dither,
    // reduced-flash mode: feedback always on as a temporal low-pass, mix / max blending only, mix at
    // least 128 (rising towards 255 with `calm`, from the flash governor), decay at least 160
    // (higher floors average a busy automaton into flat haze), colour shift at most 2
    input  wire        safe,
    input  wire [7:0]  xf_floor,     // generation crossfade (xfade.v): mix floor this frame
    input  wire        xf_on,        //   on: decay floor XF_DEC, no colour shift
    input  wire [1:0]  chroma,          // reduced flash: extra colour strength at the same brightness (0, 1/4, 1/2, 1x)
    input  wire [1:0]  pull,            // reduced flash: how far each colour moves to the mean luminance (3/4, 11/16, 5/8, 1/2)
    input  wire [12:0] truchet,         // Truchet tiles (above)
    // glitch ("circuit bending" the feedback memory): rows are glitched in bands -- a new band
    // starts with probability g_amount/256 per row and lasts up to 4 * g_band + 4 rows. In a band:
    // g_what[0] address bends (low address bits cleared: g_acrush; XOR on column / row: g_cxor,
    // g_rxor), [3] horizontal slip (random column offset per band), [1] data bends (low colour
    // bits cleared: g_dcrush; XOR: g_dxor; channel rotation: g_rot); [2] is unused.
    // Addresses wrap inside the frame.
    input  wire [7:0]  g_amount,
    input  wire [3:0]  g_band, g_what,
    input  wire [7:0]  g_cxor, g_rxor, g_dxor,
    input  wire [2:0]  g_acrush, g_dcrush,
    input  wire [1:0]  g_rot,

    // SDRAM (requests held until ready)
    input  wire        sd_ok,
    output reg         sd_req = 1'b0,
    output reg         sd_we = 1'b0,
    output wire [20:0] sd_addr,
    output wire [31:0] sd_wdata,
    input  wire        sd_ready,
    input  wire        sd_rd_valid,
    input  wire [31:0] sd_rd_data,

    output reg  [7:0]  r, g, b,
    output reg         de_o, hs_o, vs_o,
    output reg  [11:0] x_o, y_o,
    output reg  [7:0]  brightness = 8'd0,     // average luminance of the last frame

    // structure governor: per frame, the composite's contrast (mean |L - mean L|) and roughness
    // (mean |L(k) - L(k-1)| / mean |L(k) - L(k-4)|, 128 = 1.0: uncorrelated neighbours, i.e.
    // noise), measured on the composite (_o) and on the automaton alone (_c). When feedback
    // makes the image rougher than the automaton by more than gv_margin, or flatter than
    // gv_cfrac/256 of its contrast, the level rises by gv_rate per frame (up to gv_max) and
    // scales the decay down by level/256; otherwise it falls back by 1 per frame.
    input  wire        gv_en,
    input  wire [3:0]  gv_rate,
    input  wire [7:0]  gv_max,
    input  wire [7:0]  gv_cfrac,
    input  wire [7:0]  gv_margin,
    output reg  [7:0]  contrast_o = 8'd0, rough_o = 8'd0, contrast_c = 8'd0, rough_c = 8'd0,
    output wire [6:0]  struct_o,      // large-scale structure: not measured in this build (0)
    output reg  [7:0]  gv_level = 8'd0,
    // flash governor (reduced-flash mode): tiles of 30 x 30 cells (1080p; LCD 40 x 20); `calm` rises while >= 2 tiles
    // flash faster than ~1.9 per second; it switches every blend mode to mix, raises the mix and
    // decay floors (a temporal low-pass), and in top.v slows the CA and stops the glitch
    output reg  [7:0]  calm = 8'd0,
    output reg  [7:0]  n_risk = 8'd0,
    // the picture as seen by the noise field (its picture layer): one value per 2 x 2-cell block
    // (8 x 8 px, 240 x 135 at 1080p; 4 x 4 px on the LCD) of the composite -- brightness (r + 2g + b) / 4 or one channel
    // (pic_sel 0 brightness, 1 red, 2 green, 3 blue), inverted by pic_inv -- read at
    // pic_raddr = block row * GW/2 + block column, one clock later. Written as each odd grid
    // row is composed, after the field has read that part of the frame: it always sees the
    // complete previous frame.
    input  wire [1:0]  pic_sel,
    input  wire        pic_inv,
    input  wire [14:0] pic_raddr,
    output reg  [7:0]  pic_q
);
    // grid: cells of 2^CELL_LOG2 x 2^CELL_LOG2 pixels (4 x 4 at CELL_LOG2 2)
    localparam CELL = 1 << CELL_LOG2;
    localparam GWM = H_ACTIVE / CELL;
    localparam [9:0] GW = H_ACTIVE / CELL, GH = (V_ACTIVE + CELL - 1) / CELL;
    wire [11:0] y_c  = y >> CELL_LOG2;
    wire [8:0]  yrow = y_c[8:0];                                   // grid row of this line
    wire        ytop = (y[CELL_LOG2-1:0] == 0);                    // first line of a grid row
    // zoom / rotation centre, latched per frame
    // (12 bits: CX = GW/2 + 2 cxo in [-16, 494], CY = GH/2 + cyo in [7, 262] at 1080p)
    reg signed [11:0] CX = H_ACTIVE / 8, CY = V_ACTIVE / 8;

    // ------------------------------------------------------------------ buffers
    reg [23:0] lb [0:1023];      // display line buffers: {row parity, cell}
    // write-back: the composite rows in a ring of 5 (by row mod 5: a row and the two above and
    // below it are read together), and the filtered row that is written to SDRAM
    reg [26:0] ws0 [0:511], ws1 [0:511], ws2 [0:511], ws3 [0:511], ws4 [0:511];   // {optics, colour}
    reg [23:0] fs [0:511];
    reg [23:0] lb_q, ws_q;
    assign sd_wdata = {8'd0, ws_q};
    reg [26:0] wq0, wq1, wq2, wq3, wq4;

    // ------------------------------------------------------------------ events
    reg  [8:0] yrow_q = 9'd0;
    reg        ytop_q = 1'b0, slot_ok = 1'b0;
    always @(posedge clk) begin yrow_q <= yrow; ytop_q <= ytop; slot_ok <= {1'b0, yrow} < GH - 10'd1; end
    wire ev_slot  = de && (x == 12'd1) && ytop_q && slot_ok;                     // prepare the next row
    reg  ev_frame = 1'b0;                                                        // prepare row 0: x 0 of line V_ACTIVE + 2
    always @(posedge clk) ev_frame <= (x == H_TOTAL - 1) && (y == V_ACTIVE + 1); // (registered: it starts long paths)

    // ------------------------------------------------------------------ job state
    localparam J_IDLE = 3'd0, J_COEF = 3'd1, J_SETUP = 3'd2, J_READ = 3'd3, J_WRITE = 3'd4, J_WAITCA = 3'd5,
               J_FILT = 3'd6;
    reg [2:0]  job = J_IDLE;
    assign slot_miss = ev_slot && job != J_IDLE;                                 // (counted per frame in top.v: status 0x85)
    reg [3:0]  cstep;
    reg [8:0]  row;                 // row being prepared
    reg [2:0]  rsel = 3'd0;         // its slot in the write-back ring (row mod 5)
    reg [8:0]  wq = 9'd0;           // row being filtered / written back (two behind; then the last two)
    reg [1:0]  f_extra = 2'd0;      // rows still to write back after this one (end of the frame)
    reg        f_go = 1'b0, f_start = 1'b0;
    reg [9:0]  f_cnt = 10'd0;      // cells of row wq filtered into fs so far (the filter sets it)
    assign ca_req = row;
    reg        use_fb = 1'b0;       // this frame mixes feedback
    reg        buf_sel = 1'b0;      // SDRAM buffer written this frame (the other one is read)
    // the buffer read this frame holds a whole frame written back with feedback on; else this is a priming frame:
    // written back, but shown as with feedback off, and the engine's rows stay off (else re-enabling feedback would
    // show the stored frame of the last feedback period -- possibly minutes old, a full-frame flash -- and power-up
    // would show SDRAM garbage)
    reg        fb_ok = 1'b0;
    reg        sd_okf = 1'b0;       // the SDRAM was available all this frame
    wire       mix_fb = use_fb && fb_ok;
    assign dep_buf_sel = buf_sel, dep_row = row, dep_use_fb = use_fb;
    // Q12.16 (28 bits): every source point the reads use lies within [-175, 658] cells at
    // 1080p with every setting at its extreme (interval bound: |x| < 830), well
    // inside +-2048, and the datapath only adds and subtracts, so the low 28 bits -- all of them, at
    // these values -- are the same as with 32
    reg signed [27:0] a, bq, u00, v00, u, v;    // (u00, v00) = source of cell (0, 0)
    // frame-setup temporaries (registers shared: theta, then s cos x CX; scale, then s sin x CY;
    // theta^2 / 2, then s sin x CX); the per-frame shift goes straight into (u00, v00), the row
    // products straight into (u, v)
    // (20 bits: they only feed the 20-bit multiplier operands; the four centre products are
    // accumulated into (u00, v00) as they finish, -CX making both of u00's additions and both of v00's
    // subtractions the same adder)
    reg signed [19:0] t1, t2, t3;
    reg signed [19:0] nCX = 20'sd0;                 // -CX
    reg        [15:0] dq_u = 16'd0, dq_v = 16'd0;   // the dither sequence
    reg        [2:0]  sstep;
    // ---- Mode 7 (see m7_p): per-frame gliding tilt / horizon, per-row sigma (one serial division)
    localparam integer M7SH = (GH >= 192) ? 3 : (GH >= 96) ? 4 : (GH >= 48) ? 5 : (GH >= 24) ? 6 : 7;
    reg  signed [7:0]  m7_pe = 8'sd0;               // tilt in use (glides toward m7_p)
    reg         [7:0]  m7_he = 8'd128;              // horizon in use
    reg                m7_on = 1'b0, m7_fog = 1'b0;
    reg         [1:0]  m7_cap = 2'd0;
    reg                m7_sf = 1'b0;
    reg         [3:0]  m7s = 4'd0;                  // Mode 7 row setup step (9: done)
    reg         [8:0]  m7_hr = 9'd0;                // horizon row
    reg         [19:0] m7_d = 20'd65536;            // D (Q16), clamped
    reg         [19:0] m7_rem = 20'd0;
    reg         [17:0] m7_q = 18'd0;                // sigma = 2^32 / D (Q16)
    reg         [4:0]  m7_dc = 5'd0;
    reg         [7:0]  m7_dep = 8'd0;               // the row's distance (fog)
    reg  signed [27:0] cu = 28'sd0, cv = 28'sd0;    // centre + shift (+ dither): the rows scale about it
    reg  signed [27:0] ar = 28'sd0, bqr = 28'sd0;   // the row's step per cell: (a, bq), x sigma in Mode 7
    wire signed [7:0]  m7_tg = (m7_cfg[0] && !(safe && calm[7:6] != 2'd0)) ? $signed(m7_p) : 8'sd0;
    wire signed [7:0]  m7_pn = (m7_pe < m7_tg) ? m7_pe + 8'sd1 : (m7_pe > m7_tg) ? m7_pe - 8'sd1 : m7_pe;
    wire        [19:0] m7_dmin = (m7_cap == 2'd0) ? 20'd52429 : (m7_cap == 2'd1) ? 20'd43691 : (m7_cap == 2'd2) ? 20'd32768 : 20'd21846;
    wire        [19:0] m7_dmax = m7_sf ? 20'd131072 : 20'd262144;
    wire        [20:0] m7_r2 = {m7_rem, 1'b0};

    // one sequential multiplier for the per-frame / per-row transform maths (no DSP blocks)
    reg               m_start = 1'b0, m_wait = 1'b0;
    reg signed [19:0] m_a, m_b;
    wire signed [39:0] m_p;
    wire              m_done;
    seqmul #(.W(20)) u_mul (.clk(clk), .start(m_start), .a(m_a), .b(m_b), .p(m_p), .done(m_done), .busy());
    wire signed [27:0] m7_dr = 28'sd65536 + (m_p[27:0] <<< M7SH);   // Mode 7: D of the row (from p (r - horizon))
    // the row's start (u, v): every product lands through one subtractor for u and one add / subtract for v, their
    // operand picked by the step. Outside the Mode 7 steps m7s is 0 or 9, so the plain
    // steps get u00 / v00
    wire [27:0] u_op = (m7s == 4'd5) ? cu : (m7s == 4'd7) ? u : u00;
    wire [27:0] v_op = (m7s == 4'd6) ? cv : (m7s == 4'd8) ? v : v00;
    wire [27:0] u_nx = u_op - m_p[27:0];
    wire [27:0] v_nx = (m7s == 4'd8) ? v_op - m_p[27:0] : v_op + m_p[27:0];
    reg [9:0]  n_iss, n_ret, wc;
    // the write-back streams (needed at 2 x 2 cells): wc1 = wc + 1; w_acc a write accepted this clock (the staging
    // buffer's read then moves on at once, so a write can follow every clock); WGO the filtered cells that let writes at
    // one a clock start without catching the filter (3 clocks a cell): two thirds of the row and a margin
    reg [9:0]  wc1;
    reg        w_go;
    localparam [9:0] WGO = (2 * GW) / 3 + 4;
    wire       w_acc = job == J_WRITE && sd_req && sd_ready;
    // the frame's last write-backs (rows GH - 3 .. GH - 1, written one after another after the last read: ~1440
    // writes in about a line's time) would otherwise cut the picture fetch's bottom lines. They have until the frame
    // starts (ev_frame, in the blanking) and the display reads the other buffer, so while the fetch is asking they wait.
    reg        w_last = 1'b0;
    wire       w_yield = w_last && dr_req;
    wire [9:0] wc_n = w_acc ? wc1 : wc;

    wire [20:0] base_rd = buf_sel ? 21'd0 : 21'h40000;
    wire [20:0] base_wr = buf_sel ? 21'h40000 : 21'd0;

    // ---- turbulence (see turb_amp): per-frame phases, the row's sideways shift (folded into u at
    // the start of the row), and the column shifts as a short pipeline that runs ahead of the read
    // address: cell n (this address), n+1 (the next one, with bq added), n+2 (product and sign)
    reg  [7:0]  amp_e = 8'd0;                           // amplitude after the safety limits
    reg         dof_on = 1'b0;                           // optics, latched per frame
    reg  [15:0] t_phx = 16'd0, t_phy = 16'd0, t_phr = 16'd0, t_ph3 = 16'd0;
    reg  [15:0] t_pm = 16'd0;                           // meander phase (creeps at half the wind)
    wire [11:0] t_k = {turb_scale, 4'd0};
    wire [8:0]  t_k2 = {turb_meander[7:4], 5'd0};
    wire [3:0]  t_mb = turb_meander[3:0];
    // per-cell pipeline, stepped with the read address (un_r / vn_r hold cell n):
    //   stage 0, cell n+4: t_ph3 (column shear phase), t_pmc (meander phase of the column), t_col
    //   stage 1, cell n+3: t_q1 (t_ph3), t_mo1 (the meander's phase offset), t_st1 (storm strength)
    //   stage 2, cell n+2: t_q2 (column shear phase), t_qd (row shear phase), t_a2 (local amplitude)
    //   stage 3, cell n+1: |shift| and sign of both shears, added as the next address is formed
    // (t_pmc also holds the row's meander phase in J_SETUP -- one sine table for both)
    reg  [15:0] t_pmc = 16'd0, t_q1 = 16'd0, t_q2 = 16'd0, t_qd = 16'd0;
    reg  [11:0] t_mo1 = 12'd0;                          // |meander offset| / 16 of stage 1 ...
    reg         t_ms1 = 1'b0;                           // ... and its sign (subtracted at stage 2: timing)
    reg  [8:0]  t_col = 9'd0;
    reg  [7:0]  t_st1 = 8'd0, t_a2 = 8'd0;
    reg  [14:0] t_p2 = 15'd0, t_px = 15'd0;             // |shift| of cell n+1, unscaled ...
    reg         t_s2 = 1'b0, t_sx = 1'b0;               // ... and its sign
    reg  [2:0]  t_init = 3'd0;                          // pipeline fill steps at the start of a row
    reg  [11:0] t_mrow = 12'd0;                         // the row's |meander offset| / 16 of the column shears ...
    reg         t_mrs = 1'b0;                           // ... and its sign
    reg  signed [27:0] uan_r = 28'sd0, van_r = 28'sd0;  // u, v of the cell after un_r / vn_r's, without shears / bends
    wire [14:0] t_pc, t_pd, t_pmo;
    wire        t_sc, t_sd, t_smo;
    turb_sin u_tsc (.ph(t_q2),  .amp(t_a2), .p(t_pc),  .neg(t_sc));                 // column shear
    turb_sin u_tsd (.ph(t_qd),  .amp(t_a2), .p(t_pd),  .neg(t_sd));                 // row shear
    turb_sin u_tsm (.ph(t_pmc), .amp({4'd0, t_mb}), .p(t_pmo), .neg(t_smo));         // column meander; the row's in J_SETUP
    wire signed [20:0] t_m2  = $signed({2'b00, t_p2, 4'd0});
    wire signed [20:0] t_mx  = $signed({2'b00, t_px, 4'd0});
    reg         rd_first = 1'b0;
    // the job machine steps the pipeline this clock (as T_STEP's uses below)
    wire        t_stepping = (job == J_WAITCA && t_init != 3'd4) ||
                             (job == J_READ && use_fb && n_iss < GW && (rd_first || (sd_req && sd_ready)));
    // height per column (the storms' source value) of the last two rows, by row parity: the row above
    // (storm strength, horizontal slope) and the one above it (vertical slope); written at stage s,
    // read for stage 0
    reg  [7:0]  hba [0:511], hbb [0:511];
    reg  [7:0]  hqa = 8'd0, hqb = 8'd0;
    // synthesis translate_off
    integer st_i;
    initial for (st_i = 0; st_i < 512; st_i = st_i + 1) begin hba[st_i] = 8'd0; hbb[st_i] = 8'd0; end   // (block RAM powers up as 0)
    // synthesis translate_on
    reg         st_we = 1'b0, st_wp = 1'b0;
    reg  [8:0]  st_wa = 9'd0;
    reg  [7:0]  st_wd = 8'd0;
    wire [8:0]  h_ra = t_stepping ? t_col + 1'b1 : t_col;     // (= the column stage 0 holds next clock)
    always @(posedge clk) begin
        if (st_we && !st_wp) hba[st_wa] <= st_wd;
        if (st_we &&  st_wp) hbb[st_wa] <= st_wd;
        hqa <= hba[h_ra];
        hqb <= hbb[h_ra];
    end
    wire [7:0]  h1q = row[0] ? hqa : hqb;                  // stage 0's column, the row above
    // storm strength 2 (v - 16 thr), clamped to 0 .. 254 (v inverted by turb_storm[3])
    function [7:0] st_cv; input [7:0] h; reg [7:0] v; reg [8:0] d; begin
        v = turb_storm[3] ? ~h : h;
        d = {1'b0, v} - {1'b0, turb_storm[7:4], 4'd0};
        st_cv = d[8] ? 8'd0 : d[7] ? 8'd254 : {d[6:0], 1'b0};
    end endfunction
    wire [15:0] t_ast = amp_e * t_st1;
    // one pipeline step (T_STEP, in the job machine): stage 0 moves to the next cell, every later
    // stage takes the one before
`define T_STEP begin         t_ph3 <= t_ph3 + {4'd0, t_k}; t_pmc <= t_pmc + {7'd0, t_k2}; t_col <= t_col + 1'b1;         t_q1 <= t_ph3; t_mo1 <= t_pmo[11:0]; t_ms1 <= t_smo; t_st1 <= st_cv(h1q);         t_q2 <= t_q1; t_qd <= t_ms1 ? t_phr - {t_mo1, 4'd0} : t_phr + {t_mo1, 4'd0}; t_a2 <= turb_storm[0] ? t_ast[15:8] : amp_e;         t_p2 <= t_pc; t_s2 <= t_sc; t_px <= t_pd; t_sx <= t_sd; end

    // wrapped integer source coordinates, for this cell and the next (v with the column shifts)
    // (the next cell's source point is kept in registers -- un_r = u + a, vn_r = v + bq + the next
    // shift -- so the address path starts at a register: wrap)
    // (one address path: J_WAITCA loads un_r / vn_r with cell 0 and the first J_READ clock issues it and
    // steps them to cell 1: no separate current-cell path for that first clock)
    reg  signed [27:0] un_r = 28'sd0, vn_r = 28'sd0;
    wire signed [11:0] uni = un_r[27:16], vni = vn_r[27:16];
    // whole-period wrap of a Q12.16 source coordinate known to lie within one period of [0, n)
    localparam [11:0] GW12 = GW, GH12 = GH;
    // (p >= n is the sign of p - n, which is formed anyway: no comparator; p + n and p - n in parallel off p, so no
    //  chain waits for another. Unsigned arithmetic, the same bits as p < 0 ? p + n : p >= n ? p - n : p)
    function [27:0] wr1; input [27:0] p; input [11:0] n; reg [27:0] sa, ss; begin
        sa = p + {n, 16'd0}; ss = p - {n, 16'd0};
        wr1 = p[27] ? sa : !ss[27] ? ss : p;
    end endfunction
    // (uan_r / van_r are kept inside the period cell by cell and the row's start point is wrapped whole in J_SETUP, so
    // un_r / vn_r are at most a shear outside it: the single correction below is total. Mode 7's sigma stretches a
    // row past one period, which is why the cell walk wraps cell by cell: else reads would wrap mod 512 into
    // never-written columns / rows)
    // the cell walk's next (u, v) and next read point: J_WAITCA starts it from the row's (u, v), J_READ steps it from
    // uan_r / van_r -- one adder (and one wrap) each for both
    wire signed [27:0] ua_b = (job == J_WAITCA) ? u : uan_r, va_b = (job == J_WAITCA) ? v : van_r;
    wire signed [27:0] ua_nx = wr1(ua_b + ar, GW12), va_nx = wr1(va_b + bqr, GH12);
    // (+ the shears: a magnitude (t_mx, t_m2 < 2^19) added or subtracted by its sign, one add / subtract -- the sign is a
    //  register: no negation in front of the adder)
    wire signed [27:0] un_nx = t_sx ? ua_b - t_mx : ua_b + t_mx, vn_nx = t_s2 ? va_b - t_m2 : va_b + t_m2;
    wire [8:0] uw_next = (uni < 0) ? uni + GW : (uni >= GW) ? uni - GW : uni;
    wire [8:0] vw_next = (vni < 0) ? vni + GH : (vni >= GH) ? vni - GH : vni;
    wire [17:0] fw_a_next = {vw_next, uw_next};

    wire [17:0] fw_next = fw_a_next;

    // ------------------------------------------------------------------ glitch
    reg  [20:0] sd_addr_r = 21'd0;
    reg         g_act = 1'b0;
    reg  [3:0]  g_left = 4'd0;
    reg  [9:0]  g_slip = 10'd0;
    reg  [15:0] g_rng = 16'hC0DE;
    always @(posedge clk) g_rng <= {g_rng[14:0], g_rng[15] ^ g_rng[14] ^ g_rng[12] ^ g_rng[3]};
    // (registered every clock, so starting a band only copies them: short paths)
    reg  [9:0]  g_slip_c = 10'd0;
    reg         nf_row_ok = 1'b0;           // the field row for `row` is ready
    reg         ca_ok_r = 1'b0;             // the CA row for `row` is loaded
    always @(posedge clk) begin
        g_slip_c  <= ({1'b0, g_rng[15:8], g_rng[0]} >= GW) ? {1'b0, g_rng[15:8], g_rng[0]} - GW
                                                            : {1'b0, g_rng[15:8], g_rng[0]};
        nf_row_ok <= nf_ready > row;
        ca_ok_r   <= ca_valid;                    // (registered: the CA's tag compare is on row)
    end
    wire        g_rd   = g_act && !sd_we;
    wire [8:0]  g_cm   = ~((9'd1 << g_acrush) - 9'd1);
    // address bends of the read (crush / xor, then the slip), applied to the source cell before it is
    // registered in sd_addr_r -- not on the way into the SDRAM queue (a long path at 90 % full)
    function [17:0] gbend; input [17:0] f; reg [9:0] col1, row1, row2; reg [10:0] col2, col4; begin
        col1 = g_what[0] ? {1'b0, (f[8:0] & g_cm) ^ {1'b0, g_cxor}} : {1'b0, f[8:0]};
        col2 = col1 + (g_what[3] ? g_slip : 10'd0);
        col4 = (col2 >= 2 * GW) ? col2 - 2 * GW : (col2 >= GW) ? col2 - GW : col2;
        row1 = g_what[0] ? {1'b0, (f[17:9] & g_cm) ^ {1'b0, g_rxor}} : {1'b0, f[17:9]};
        row2 = (row1 >= GH) ? row1 - GH : row1;
        // (a bend landing outside the picture reads the cell unbent: on a small grid (e.g. 200 x 120 cells) the wraps
        //  above can leave a column up to ~600 / a row up to ~390 -- never written, black boxes; on grids at least
        //  342 wide / 256 high they always land inside, and the tests fold away)
        gbend = (g_act && (g_what[0] || g_what[3]) && (GW >= 342 || col4 < GW) && (GH >= 256 || row2 < GH))
                ? {row2[8:0], col4[8:0]} : f;
    end endfunction
    assign sd_addr = sd_addr_r;

    // returns (SDRAM data, or a free-running stand-in without feedback)
    wire        ret_v   = use_fb ? sd_rd_valid : (job == J_READ && n_ret < GW);
    wire [23:0] ret_px  = use_fb ? sd_rd_data[23:0] : 24'd0;

    // ------------------------------------------------------------------ compose pipeline
    reg        p1_v, pb_v, ps_v, p2_v, p3_v;
    reg [8:0]  p1_k, pb_k, ps_k, p2_k, p3_k;
    reg [23:0] p1_f, pb_f, ps_f, p2_f;
    // data bends on the returned pixel
    wire [7:0]  g_dm   = ~((8'd1 << g_dcrush) - 8'd1);
    // (on the registered pixel at stage 1b: off the SDRAM read-data path)
    wire [7:0]  dr = (p1_f[23:16] & g_dm) ^ g_dxor, dg = (p1_f[15:8] & g_dm) ^ g_dxor,
                db = (p1_f[7:0] & g_dm) ^ g_dxor;
    wire [23:0] dbend = (g_rot == 2'd1) ? {dg, db, dr} : (g_rot == 2'd2) ? {db, dr, dg} :
                        (g_rot == 2'd3) ? {db, dg, dr} : {dr, dg, db};
    reg [8:0]  pb_row, ps_row;
    reg [7:0]  p1_dep = 8'd0, pb_dep = 8'd0;   // deposited light of the source word
    function [7:0] sadd; input [7:0] p, q; reg [8:0] t; begin t = p + q; sadd = t[8] ? 8'hFF : t[7:0]; end endfunction
    reg [3:0]  ps_s;
    reg [7:0]  ps_n;
    reg [7:0]  pb_lum;                  // brightness of the feedback pixel, (r + 2g + b) / 4
    wire [9:0] lum_sum = {2'b00, p1_f[23:16]} + {1'b0, p1_f[15:8], 1'b0} + {2'b00, p1_f[7:0]};
    // the local field for this cell (nf, ca_state and pb_lum line up at stage s)
    wire [7:0] fld_v = (fld_src == 2'd1) ? pb_lum : (fld_src == 2'd2) ? {ca_state, ca_state} : nf;
    wire [7:0] loc_v = (loc[5:4] == 2'd1) ? pb_lum : (loc[5:4] == 2'd2) ? {ca_state, ca_state} : nf;
    // storm height source (see turb_storm)
    wire [7:0] st_src = (turb_storm[2:1] == 2'd1) ? pb_lum : (turb_storm[2:1] == 2'd2) ? {ca_state, ca_state} :
                        (turb_storm[2:1] == 2'd3) ? nf ^ pb_lum : nf;
    // optics, per cell (see dof): the blur level 0..3 (depth vs focus), carried with the composite
    // into the write-back ring ({blur, 0} above the 24 colour bits; the 0 is an unused bit)
    function [7:0] lens_src; input [1:0] sel; input [7:0] f, p; input [3:0] c;
        lens_src = (sel == 2'd1) ? p : (sel == 2'd2) ? {c, c} : (sel == 2'd3) ? f ^ p : f;
    endfunction
    // (from the field / picture / CA values registered at stage s: the field memory's output is slow)
    reg  [7:0] ps_nf = 8'd0, ps_pl = 8'd0;
    wire [7:0] df_v  = (m7_on && m7_fog) ? m7_dep : lens_src(dof[2:1], ps_nf, ps_pl, ps_s);   // (Mode 7 fog: by distance)
    wire [8:0] df_x  = {1'b0, df_v} - {1'b0, dof[15:8]};                     // |df_v - focus| (the compare: df_x's sign)
    wire [7:0] df_d  = df_x[8] ? dof[15:8] - df_v : df_x[7:0];
    wire [7:0] df_t  = df_d >> (3'd6 - {1'b0, dof[4:3]});
    wire [1:0] df_b  = (df_t > 8'd3) ? 2'd3 : df_t[1:0];
    reg        ps_lm = 1'b0, pq_lm = 1'b0, pd_lm = 1'b0;          // local blend mask, down the pipeline
    reg  [2:0] pq_ln = 3'd0, pd_ln = 3'd0, p2_ln = 3'd0, pz_ln = 3'd0, pa_ln = 3'd0, p3_ln = 3'd0;   // optics
    reg  [2:0] p2_mode = 3'd0, pz_mode = 3'd0, pa_mode = 3'd0;      // this cell's blend mode
    reg        pq_v;
    reg [8:0]  pq_k, pq_row;
    reg [23:0] pq_c, pq_f;
    reg [7:0]  pq_y;                               // pq_c's luminance (qy), formed a stage early (timing)
    reg [3:0]  pq_s;
    reg [7:0]  pq_mix, pq_decay, p2_mix, pa_mix;
    reg        pd_v;
    reg [8:0]  pd_k, pd_row;
    reg [3:0]  pd_s;
    reg [23:0] pd_c, pd_f;
    reg [7:0]  pd_r3;                              // ~ .44 of the red, a stage early (timing)
    // reduced-flash palette (with `safe`): each colour moves 3/4 (`pull`: 11/16, 5/8, 1/2; 3/4 while braking) of the way to the automaton's mean
    // luminance (the same offset on r, g, b keeps the hue: state changes shift hue, not brightness),
    // then saturated red is softened (green and blue raised to >= ~0.44 red). Shifts and adds only.
    reg  [7:0]  bright_c = 8'd0;                  // mean luminance of the automaton alone (stats below)
    function [7:0] lumf; input [23:0] c; begin
        lumf = {2'b00, c[23:18]} + {1'b0, c[15:9]} + {3'b000, c[15:11]} + {4'b0000, c[15:12]} + {4'b0000, c[7:4]};
    end endfunction                                                          // ~ .25 r + .69 g + .06 b
    wire [7:0]  qy = pq_y;
    wire signed [9:0]  qd = $signed({2'b00, bright_c}) - $signed({2'b00, qy});
    reg  signed [9:0]  pd_d34 = 10'sd0;
    // chroma boost (`chroma`): each channel's distance from the colour's own luminance, scaled by
    // 0, 1/4, 1/2 or 1 and added; the luminance weights sum to 1, so the brightness stays (up to clipping)
    wire signed [9:0]  ch_r = $signed({2'b00, pq_c[23:16]}) - $signed({2'b00, qy});
    wire signed [9:0]  ch_g = $signed({2'b00, pq_c[15:8]})  - $signed({2'b00, qy});
    wire signed [9:0]  ch_b = $signed({2'b00, pq_c[7:0]})   - $signed({2'b00, qy});
    reg  [1:0]         chroma_e = 2'd0, pull_e = 2'd0;
    reg  signed [9:0]  pd_xr = 10'sd0, pd_xg = 10'sd0, pd_xb = 10'sd0;
    wire signed [10:0] a_r = $signed({3'b000, pd_c[23:16]}) + pd_d34 + pd_xr;
    wire signed [10:0] a_g = $signed({3'b000, pd_c[15:8]})  + pd_d34 + pd_xg;
    wire signed [10:0] a_b = $signed({3'b000, pd_c[7:0]})   + pd_d34 + pd_xb;
    wire [7:0]  s_r = a_r[10] ? 8'd0 : (a_r[9] | a_r[8]) ? 8'd255 : a_r[7:0];
    wire [7:0]  s_g = a_g[10] ? 8'd0 : (a_g[9] | a_g[8]) ? 8'd255 : a_g[7:0];
    wire [7:0]  s_b = a_b[10] ? 8'd0 : (a_b[9] | a_b[8]) ? 8'd255 : a_b[7:0];
    reg [7:0]  pd_mix;
    // field -> local mix / decay products, formed from the field value one stage early (stage s)
    reg  signed [16:0] mx_mod = 17'sd0, dc_mod = 17'sd0;
    // (registered: these change at most once a frame)
    reg  [2:0]  mode_e = 3'd0, alt_e = 3'd0;
    reg         loc_e = 1'b0;
    reg  [7:0]  mix_floor = 8'd0, dec_floor = 8'd0, shift_e = 8'd0, mix_b = 8'd0;
    localparam [7:0] XF_DEC = 8'd255;   // (252 still swings the brightness 9-15 levels per step)
    wire [9:0] sh_r = {2'b00, pd_f[23:16]} + {2'b00, shift_e};                       // colour shift (stage 2)
    wire [9:0] sh_g = {2'b00, pd_f[15:8]} + {1'b0, shift_e, 1'b0};
    wire [9:0] sh_b = {2'b00, pd_f[7:0]} + {1'b0, shift_e, 1'b0} + {2'b00, shift_e};
    // transform brake: a fast zoom / rotation / shift reshuffles the previous frame, so a high mix
    // alone cannot hold the picture still; while calming they shrink (>> 2, 4, 6) toward identity
    reg  [2:0]  br_s = 3'd0;
    reg  signed [7:0] zoom_b = 8'sd0, rot_b = 8'sd0, tx_b = 8'sd0, ty_b = 8'sd0;
    reg  [7:0]  filt_e = 8'd0;
    reg         ero_e = 1'b0;
    reg  [7:0]  tal_e = 8'd0;
    always @(posedge clk) begin
        // (while the flash governor is calming, every mode becomes mix: the mix floor is the brake)
        mode_e    <= (safe && (mode > 3'd1 || calm[7:6] != 2'd0)) ? 3'd0 : mode;
        alt_e     <= (safe && (loc[3:1] > 3'd1 || calm[7:6] != 2'd0)) ? 3'd0 : loc[3:1];
        loc_e     <= loc[0];
        chroma_e  <= (calm[7:6] != 2'd0) ? 2'd0 : chroma;          // (no boost while braking)
        pull_e    <= (calm[7:6] != 2'd0) ? 2'd0 : pull;            // (the full 3/4 pull while braking)
        mix_floor <= (safe && {1'b1, calm[7:1]} > xf_floor) ? {1'b1, calm[7:1]} : xf_floor;   // 128, rising to 255 with calm
        dec_floor <= (xf_on && (!safe || calm <= XF_DEC)) ? XF_DEC :                    // (crossfade: no dimming mid-step)
                     !safe ? 8'd0 : (calm > 8'd160) ? calm : 8'd160;   // no dimming while braking hard
        // (no colour shift while braking: with decay near 1 the 8-bit channels would climb and wrap)
        shift_e   <= ((safe && calm[7:6] != 2'd0) || xf_on) ? 8'd0 : (safe && shift > 8'd2) ? 8'd2 : shift;
        mix_b     <= (mix < mix_floor) ? mix_floor : mix;
        br_s      <= {calm[7:6], 1'b0};
        zoom_b    <= $signed(zoom) >>> br_s;
        rot_b     <= $signed(rot)  >>> br_s;
        tx_b      <= $signed(tx)   >>> br_s;
        ty_b      <= $signed(ty)   >>> br_s;
        // filter: no sharpening while braking (blur is a low-pass: it stays); |f| and sign
        // (erosion only ever flattens, so it keeps working while braking)
        filt_e    <= (safe && calm[7:6] != 2'd0 && filt[7] && !erode) ? 8'd0 : filt;
        ero_e     <= erode;
        tal_e     <= talus;
        // turbulence: at most 2 cells per frame in reduced-flash mode, and braked like the transform
        amp_e     <= ((safe && turb_amp > 8'd64) ? 8'd64 : turb_amp) >> br_s;
        dof_on    <= dof[0] || (m7_on && m7_fog);                // (Mode 7 fog: depth of field by distance)
    end
    // (no local mix while crossfading: the field's mix modulation makes regions lag and catch up at the
    // step's end -- a brightness spike)
    wire signed [10:0] mx_loc = $signed({3'd0, mix_b}) + (xf_on ? 11'sd0 : (mx_mod >>> 7));
    reg  [7:0]  decay_g = 8'd0;                 // decay after the structure governor
    wire signed [10:0] dc_loc = $signed({3'd0, decay_g}) + (dc_mod >>> 7);
    reg        pa_v, pa_row0;
    reg [8:0]  pa_k;
    reg [23:0] pa_c, pa_f;
    // one product per channel: mode 2 (add) needs c * (255 - mix), mode 0 (mix) (f - c) * mix
    // Blend products, unsigned only (a signed function here synthesises differently from the
    // simulation and makes the mix blend non-contracting in hardware: a still picture fed back
    // never settles -- "noise soup"). mix: |f - c| * mix, and the lerp is
    //   f >= c: c + (p >> 8),   f < c: c - ((p + 255) >> 8)   (= c + floor((f - c) mix / 256));
    // add: c * ~mix (its bits 15:8 are added to f).
    // (the operands are formed a stage earlier, pz, so the multiply stands alone in its clock)
    // multiplicand: c (add) or |f - c| (mix), and the sign f < c -- both from the difference f - c (stage z, below)
    // (rnd, while a generation crossfade runs: to nearest instead of floor -- the floor's ~0.5 a frame
    // dims the mostly-fed-back picture through each step: a 3-6 level brightness ripple)
    // (one 8-bit adder: c - ((p + K) >> 8) = c + ~p[15:8] + !carry(p[7:0] + K), c + ((p + K) >> 8) =
    // c + p[15:8] + carry(p[7:0] + K); the carry is p[7] for K = 128, p[7:0] != 0 for K = 255, none for 0)
    function [7:0] lerp8; input [7:0] c8; input [15:0] p; input neg; input rnd;
        reg cy;
        begin
            cy = neg ? !(rnd ? p[7] : (p[7:0] != 8'd0)) : (rnd & p[7]);
            lerp8 = c8 + (p[15:8] ^ {8{neg}}) + {7'd0, cy};
        end
    endfunction
    reg        xf_rnd = 1'b0;
    always @(posedge clk) xf_rnd <= xf_on;
    reg [3:0]  pa_s;
    reg [15:0] pa_dr, pa_dg, pa_db;             // blend products (see blend_p)
    reg [2:0]  pa_neg;                          // mix: f < c, per channel {r, g, b}
    // stage z: the blend operands
    reg        pz_v = 1'b0, pz_row0 = 1'b0;
    reg [8:0]  pz_k = 9'd0;
    reg [23:0] pz_c = 24'd0, pz_f = 24'd0, pz_a = 24'd0;
    reg [3:0]  pz_s = 4'd0;
    reg [7:0]  pz_m = 8'd0, pz_mix = 8'd0;
    reg [2:0]  pz_neg = 3'd0;
    wire [23:0] pal_w [0:15];
    genvar pi;
    generate for (pi = 0; pi < 16; pi = pi + 1) begin : g_pw
        assign pal_w[pi] = palette[pi*24 +: 24];
    end endgenerate
    reg [23:0] p2_c;
    function [7:0] r3f; input [7:0] rr; r3f = {2'b00, rr[7:2]} + {3'b000, rr[7:3]} + {4'b0000, rr[7:4]}; endfunction
    // the blend's colour (reduced flash: green and blue floored at ~.44 red); the difference and its sign
    // are formed from this same colour -- from the unfloored one, lerp8 could wrap (112 + 254 -> 110), a
    // bright-to-dark flicker
    wire [23:0] pz_cn = p2_c;                      // (floored as it is registered: the compare in front of the blend's
                                                   //  multiplier misses timing)
    wire [7:0]  s_r3 = pd_r3;                      // ~ .44 of the (undithered) red, registered a stage early
    reg [3:0]  p2_s;
    reg        p3_row0;
    reg [23:0] p3_out, p3_c;
    reg [26:0] lum_acc = 27'd0;
    reg [8:0]  p1_row, p2_row;
    // ---- Truchet tiles: X, Y = doubled cell-centre coordinates in the tile (1 .. 2S - 1)
    function [9:0] sq5; input [4:0] v;               // v * v (a 9x9 multiplier: DSPs have room)
        sq5 = {5'd0, v} * {5'd0, v};
    endfunction
    wire [1:0]  tr_sty = truchet[1:0];
    wire [1:0]  tr_ts  = (truchet[3:2] == 2'd3) ? 2'd2 : truchet[3:2];
    wire [4:0]  tr_s   = 5'd4 << tr_ts;                   // tile, cells (4, 8, 16): radius in doubled units
    wire [5:0]  tr_s2  = {tr_s, 1'b0};                    // 2S
    wire [4:0]  tr_wm  = ({3'd0, truchet[5:4]} + 5'd1) << tr_ts;  // (w + 1) S / 4
    wire [4:0]  tr_w   = (tr_wm[4:1] == 4'd0) ? 5'd1 : {1'b0, tr_wm[4:1]};   // half line width (doubled units): (w + 1) S / 8
    wire [1:0]  tr_sel = safe ? {1'b1, truchet[6]} : truchet[7:6];
    wire [2:0]  tr_hb  = {1'b1, tr_sel} ;                 // bit 4 + sel of an 8-bit value
    wire        tr_src = (truchet[12:11] == 2'd1) ? pb_lum[tr_hb] : (truchet[12:11] == 2'd2) ? nf[tr_hb] : ca_state[tr_sel];
    reg  [9:0]  tr_lo2 = 10'd0, tr_hi2 = 10'd0;           // (S - W)^2, (S + W)^2 (registered: settings)
    always @(posedge clk) begin
        tr_lo2 <= sq5(tr_s - ((tr_w > tr_s) ? tr_s : tr_w));
        tr_hi2 <= sq5((tr_s + tr_w > 5'd31) ? 5'd31 : tr_s + tr_w);
    end
    reg         tor [0:127];                              // pattern bit per tile column (this tile row)
    reg  [3:0]  tr_lx = 4'd0, tr_ly = 4'd0;
    reg         tr_o = 1'b0, tr_src_q = 1'b0;               // (tr_src_q: for the testbench)
    reg  [6:0]  tr_tc = 7'd0;
    reg  [5:0]  tr_x = 6'd0, tr_y = 6'd0;
    reg  [10:0] tr_d2r = 11'd0;                           // (stage d: distance, registered -- timing)
    reg  [5:0]  tr_ddr = 6'd0;
    reg         td_on = 1'b0, t2_on = 1'b0, tz_on = 1'b0;   // (aligned with p2, pz, pa)
    function [7:0] tfd; input [7:0] v; input [1:0] k;    // v x (1, 7/8, 3/4, 1/2)
        tfd = (k == 2'd0) ? v : (k == 2'd1) ? v - (v >> 3) : (k == 2'd2) ? v - (v >> 2) : (v >> 1);
    endfunction
    wire [1:0]  tr_fk = (safe && truchet[10:9] == 2'd3) ? 2'd2 : truchet[10:9];   // (reduced flash: at most x3/4)
    wire [23:0] tr_fade = {tfd(pa_f[23:16], tr_fk), tfd(pa_f[15:8], tr_fk), tfd(pa_f[7:0], tr_fk)};
    wire [3:0]  tr_m   = tr_s[3:0] - 4'd1;               // (S = 16: mask 15)
    wire [3:0]  pb_lx  = pb_k[3:0] & tr_m, pb_ly = pb_row[3:0] & tr_m;
    wire [6:0]  pb_tc  = pb_k >> (2 + tr_ts);
    wire [6:0]  pb_tr  = pb_row >> (2 + tr_ts);
    // fixed pseudo-random bit per tile: parity of one bit mask XOR the product of two others' parities
    wire [13:0] tr_hx  = {pb_tc, pb_tr};
    wire        tr_hash = (^(tr_hx & 14'h2D6B)) ^ ((^(tr_hx & 14'h1A9D)) & (^(tr_hx & 14'h3561)));
    wire [5:0]  tx_d   = {1'b0, tr_lx, 1'b1}, ty_d = {1'b0, tr_ly, 1'b1};
    wire [5:0]  tx_m   = tr_o ? tr_s2 - tx_d : tx_d;     // the other pattern: mirrored left-right
    wire        tr_far = ({1'b0, tx_m} + {1'b0, ty_d}) > {1'b0, tr_s2};   // nearer the far corner
    wire [5:0]  tx_f   = tr_far ? tr_s2 - tx_m : tx_m, ty_f = tr_far ? tr_s2 - ty_d : ty_d;
    wire [10:0] tr_d2  = {1'b0, sq5(tr_x[4:0])} + {1'b0, sq5(tr_y[4:0])};
    wire [6:0]  tr_dx  = {1'b0, tr_x} - {1'b0, tr_y};                     // |tr_x - tr_y| (the compare: tr_dx's sign)
    wire [5:0]  tr_dd  = tr_dx[6] ? tr_y - tr_x : tr_dx[5:0];
    always @(posedge clk) begin
        // stage s: the tile's pattern bit (written at its first cell, read by the rest)
        tr_lx <= pb_lx; tr_ly <= pb_ly;
        if (pb_v && pb_lx == 4'd0 && pb_ly == 4'd0) tor[pb_tc] <= tr_src;
        tr_src_q <= tr_src;
        tr_o <= ((pb_lx == 4'd0 && pb_ly == 4'd0) ? tr_src : tor[pb_tc]) ^ (truchet[8] ? (pb_tc[0] ^ pb_tr[0]) : tr_hash);
        // stage q: folded coordinates
        tr_x <= (tr_sty == 2'd2) ? tx_m : tx_f; tr_y <= (tr_sty == 2'd2) ? ty_d : ty_f;
        // stage d: distances; stage 2: on the line?
        tr_d2r <= tr_d2; tr_ddr <= tr_dd;
        td_on <= (tr_sty == 2'd2) ? (tr_ddr <= {1'b0, tr_w}) : (tr_d2r >= {1'b0, tr_lo2} && tr_d2r <= {1'b0, tr_hi2}) ^ (tr_sty == 2'd3);
        t2_on <= td_on; tz_on <= t2_on;
    end

    function [7:0] mul8; input [7:0] a8, b8; reg [15:0] p; begin p = a8 * b8; mul8 = p[15:8]; end endfunction
    // |p - q| and max(p, q) without comparators: p < q is the sign of the 9-bit difference p - q, which is
    // formed anyway; |p - q| picks p - q or q - p (both formed at once, in parallel: the negation of one difference
    // would put a ripple of LUTs behind its carry chain); max picks by the same sign (equal: either)
    function [8:0] dif9; input [7:0] p, q; dif9 = {1'b0, p} - {1'b0, q}; endfunction
    // acc + |p - q| as one add / subtract of the sign-extended difference (no compare and two subtractions in front
    // of the adder: the same sum, ~34 cells instead of ~57)
    function [24:0] acc_ad; input [24:0] acc; input [7:0] p, q; reg [8:0] d; reg [24:0] e; begin
        d = {1'b0, p} - {1'b0, q}; e = {{16{d[8]}}, d};
        acc_ad = d[8] ? acc - e : acc + e;
    end endfunction
    // stage z's differences f - c (the blend's multiplicand |f - c| and its sign)
    wire [8:0]  fc_r = dif9(p2_f[23:16], pz_cn[23:16]), fc_g = dif9(p2_f[15:8], pz_cn[15:8]), fc_b = dif9(p2_f[7:0], pz_cn[7:0]);
    wire [7:0]  cz8_r = pz_cn[23:16] - p2_f[23:16], cz8_g = pz_cn[15:8] - p2_f[15:8], cz8_b = pz_cn[7:0] - p2_f[7:0];
    wire        b_add = p2_mode == 3'd2;
    // stage 3b's per-channel differences c - f (mode 4's |c - f| and mode 1's max share them)
    wire [8:0]  cf_r = dif9(pa_c[23:16], pa_f[23:16]), cf_g = dif9(pa_c[15:8], pa_f[15:8]), cf_b = dif9(pa_c[7:0], pa_f[7:0]);
    wire [7:0]  fc8_r = pa_f[23:16] - pa_c[23:16], fc8_g = pa_f[15:8] - pa_c[15:8], fc8_b = pa_f[7:0] - pa_c[7:0];

    always @(posedge clk) begin
        // stage 1: SDRAM / stand-in result for cell k arrives -> fetch the CA cell
        p1_v <= ret_v;
        if (ret_v) begin
            p1_k <= n_ret[8:0];
            p1_f <= ret_px;
            p1_dep <= use_fb ? sd_rd_data[31:24] : 8'd0;
            p1_row <= row;
            ca_addr <= n_ret[8:0];
        end
        // stage 1b: the CA memory is reading
        pb_v <= p1_v; pb_k <= p1_k; pb_f <= (g_act && g_what[1] && use_fb) ? dbend : p1_f; pb_row <= p1_row;
        pb_dep <= p1_dep;
        pb_lum <= lum_sum[9:2];   // (before any data bend: the picture's own brightness)
        // stage s: CA state is valid -> register it (the grid memory's output mux is slow)
        ps_v <= pb_v; ps_k <= pb_k; ps_row <= pb_row;
        ps_f <= {sadd(pb_f[23:16], pb_dep), sadd(pb_f[15:8], pb_dep), sadd(pb_f[7:0], pb_dep)};   // + deposited light
        ps_s <= ca_state;
        ps_n <= fld_v;
        ps_lm <= loc_e && loc_v >= loc[13:6];                       // (local blend mask)
        st_we <= pb_v; st_wa <= pb_k; st_wd <= st_src; st_wp <= pb_row[0];   // (heights for the rows below)
        ps_nf <= nf; ps_pl <= pb_lum;
        mx_mod <= ($signed({1'b0, fld_v}) - 17'sd128) * $signed(fld_mdepth);
        dc_mod <= ($signed({1'b0, fld_v}) - 17'sd128) * $signed(fld_ddepth);
        // stage q: palette, local mix / decay from the noise field
        pq_v <= ps_v; pq_lm <= ps_lm; pq_ln <= {df_b, 1'b0}; pq_k <= ps_k; pq_row <= ps_row; pq_s <= ps_s; pq_f <= ps_f;
        pq_c <= show_field ? {ps_n, ps_n, ps_n} : pal_w[ps_s];
        pq_y <= lumf(show_field ? {ps_n, ps_n, ps_n} : pal_w[ps_s]);
        pq_mix   <= (mx_loc < $signed({3'd0, mix_floor})) ? mix_floor : (mx_loc > 255) ? 8'd255 : mx_loc[7:0];
        pq_decay <= (dc_loc < $signed({3'd0, dec_floor})) ? dec_floor : (dc_loc > 255) ? 8'd255 : dc_loc[7:0];
        // stage d: decay products
        pd_v <= pq_v; pd_lm <= pq_lm; pd_ln <= pq_ln; pd_k <= pq_k; pd_row <= pq_row; pd_s <= pq_s; pd_c <= pq_c; pd_r3 <= r3f(pq_c[23:16]); pd_mix <= pq_mix;
        pd_d34 <= (pull_e == 2'd0) ? qd - (qd >>> 2) : (pull_e == 2'd1) ? (qd >>> 1) + (qd >>> 3) + (qd >>> 4) :
                  (pull_e == 2'd2) ? (qd >>> 1) + (qd >>> 3) : (qd >>> 1);
        pd_xr <= (chroma_e == 2'd0) ? 10'sd0 : (chroma_e == 2'd1) ? (ch_r >>> 2) : (chroma_e == 2'd2) ? (ch_r >>> 1) : ch_r;
        pd_xg <= (chroma_e == 2'd0) ? 10'sd0 : (chroma_e == 2'd1) ? (ch_g >>> 2) : (chroma_e == 2'd2) ? (ch_g >>> 1) : ch_g;
        pd_xb <= (chroma_e == 2'd0) ? 10'sd0 : (chroma_e == 2'd1) ? (ch_b >>> 2) : (chroma_e == 2'd2) ? (ch_b >>> 1) : ch_b;
        pd_f <= {mul8(pq_f[23:16], pq_decay), mul8(pq_f[15:8], pq_decay), mul8(pq_f[7:0], pq_decay)};
        // stage 2: colour shift of the feedback pixel
        p2_v <= pd_v; p2_ln <= pd_ln; p2_k <= pd_k; p2_row <= pd_row; p2_mode <= pd_lm ? alt_e : mode_e;
        p2_s <= pd_s; p2_c <= safe ? {s_r, (s_g < s_r3) ? s_r3 : s_g, (s_b < s_r3) ? s_r3 : s_b} : pd_c; p2_mix <= pd_mix;
        // (8-bit channels wrap: a bright channel turns dark in one frame -- in reduced-flash mode they
        // stop at 255 instead: such a wrap is exactly what photosensitivity analysers flag)
        p2_f <= {(safe && sh_r[9:8] != 2'd0) ? 8'd255 : sh_r[7:0], (safe && sh_g[9:8] != 2'd0) ? 8'd255 : sh_g[7:0],
                 (safe && sh_b[9:8] != 2'd0) ? 8'd255 : sh_b[7:0]};
        // stage z: blend operands (multiplicand, multiplier, sign)
        pz_v <= p2_v; pz_ln <= p2_ln; pz_k <= p2_k; pz_row0 <= p2_row[0];
        pz_c <= pz_cn;
        pz_f <= p2_f; pz_s <= p2_s; pz_mix <= p2_mix;
        pz_a <= {b_add ? pz_cn[23:16] : fc_r[8] ? cz8_r : fc_r[7:0], b_add ? pz_cn[15:8] : fc_g[8] ? cz8_g : fc_g[7:0],
                 b_add ? pz_cn[7:0] : fc_b[8] ? cz8_b : fc_b[7:0]};
        pz_m <= (p2_mode == 3'd2) ? ~p2_mix : p2_mix; pz_mode <= p2_mode;
        pz_neg <= {fc_r[8], fc_g[8], fc_b[8]};
        // stage 3a: blend products
        pa_v <= pz_v; pa_ln <= pz_ln; pa_k <= pz_k; pa_row0 <= pz_row0; pa_mode <= pz_mode;
        pa_c <= pz_c; pa_f <= pz_f; pa_s <= pz_s; pa_mix <= pz_mix; pa_neg <= pz_neg;
        pa_dr <= pz_a[23:16] * pz_m;
        pa_dg <= pz_a[15:8]  * pz_m;
        pa_db <= pz_a[7:0]   * pz_m;
        // stage 3b: blend select
        p3_v <= pa_v; p3_ln <= pa_ln; p3_k <= pa_k; p3_row0 <= pa_row0; p3_c <= pa_c;
        if (tr_sty != 2'd0 && !show_field && !tz_on) p3_out <= mix_fb ? tr_fade : 24'd0;   // off the Truchet lines
        else if (!mix_fb || show_field) p3_out <= pa_c;
        else case (pa_mode)
            3'd0: p3_out <= {lerp8(pa_c[23:16], pa_dr, pa_neg[2], xf_rnd), lerp8(pa_c[15:8], pa_dg, pa_neg[1], xf_rnd), lerp8(pa_c[7:0], pa_db, pa_neg[0], xf_rnd)};
            3'd2: p3_out <= {pa_dr[15:8] + pa_f[23:16], pa_dg[15:8] + pa_f[15:8], pa_db[15:8] + pa_f[7:0]};
            3'd1: p3_out <= {cf_r[8] ? pa_f[23:16] : pa_c[23:16], cf_g[8] ? pa_f[15:8] : pa_c[15:8], cf_b[8] ? pa_f[7:0] : pa_c[7:0]};
            3'd3: p3_out <= pa_c ^ pa_f;
            3'd4: p3_out <= {cf_r[8] ? fc8_r : cf_r[7:0], cf_g[8] ? fc8_g : cf_g[7:0], cf_b[8] ? fc8_b : cf_b[7:0]};
            default: p3_out <= (pa_s == 4'd0) ? pa_f : pa_c;
        endcase
        // stage 4: store
        if (p3_v) begin
            case (rsel)
                3'd0:    ws0[p3_k] <= {p3_ln, p3_out};
                3'd1:    ws1[p3_k] <= {p3_ln, p3_out};
                3'd2:    ws2[p3_k] <= {p3_ln, p3_out};
                3'd3:    ws3[p3_k] <= {p3_ln, p3_out};
                default: ws4[p3_k] <= {p3_ln, p3_out};
            endcase
        end
    end

    // ------------------------------------------------------------------ structure statistics
    // cells ~ 2^CL: means are sums >> CL
    localparam CL = $clog2(H_ACTIVE * V_ACTIVE / (CELL * CELL));
    // a frame's mean: sum / 2^CL (1080p: / 131072 ~ / 129600 cells); other grids scaled to the same reading,
    // x MS / 32 with 2 fraction bits kept (MS = 32 at 1080p: exactly sum >> CL; the LCD's 400 x 240:
    // 44, / 131072 x 1.375 ~ / 95325, for / 96000)
    localparam integer CELLS = GW * GH;
    localparam LCDG = (H_ACTIVE == 800);   // MS: 32 at 1080p; the LCD's ~43.7 as 32 + 8 + 4 = 44 (shifts, +0.7 %)
    function [7:0] sat_mean; input [26:0] acc; reg [26:0] q; reg [16:0] m; reg [16:0] qc; begin
        q = acc >> (CL - 2);
        qc = (q > 27'd2047) ? 17'd2047 : {6'd0, q[10:0]};
        m = LCDG ? (qc << 5) + (qc << 3) + (qc << 2) : (qc << 5);
        sat_mean = (m[16:7] > 10'd255) ? 8'd255 : m[14:7];
    end endfunction
    reg        s_v = 1'b0;
    reg [8:0]  s_k;
    reg [9:0]  s_lo, s_lc;                       // r + 2g + b
    reg [7:0]  lo1, lo2, lo3, lo4, lc1, lc2, lc3, lc4;
    reg [24:0] e1o = 0, e4o = 0, dvo = 0, e1c = 0, e4c = 0, dvc = 0;
    reg [26:0] lumc_acc = 27'd0;
    wire [7:0] lo = s_lo[9:2], lc = s_lc[9:2];
    // divider (restoring, 15 steps): rough = min(255, 128 * e1 / e4), for _o then _c
    reg [7:0]  m1o, m4o, m1c, m4c, dden;
    reg [14:0] dq;
    reg [8:0]  drem;
    reg [4:0]  dn = 5'd0;
    reg [1:0]  dph = 2'd0;                       // 0 idle, 1 composite, 2 automaton, 3 governor
    wire [8:0] dsh = {drem[7:0], dq[14]};
    wire [7:0] dres = (dden == 8'd0) ? 8'd255 : (dq[14:8] != 7'd0) ? 8'd255 : dq[7:0];
    wire       gv_bad = (rough_o > rough_c + {1'b0, gv_margin} ? 1'b1 : 1'b0) ||
                        ({8'd0, contrast_o} < ((contrast_c * gv_cfrac) >> 8));
    reg ev_fq = 1'b0;                            // frame event, one clock late (in blanking)
    assign struct_o = 7'd0;                      // (no block-structure measurement in this build)
    always @(posedge clk) begin
        ev_fq <= ev_frame;
        s_v  <= p3_v; s_k <= p3_k;
        s_lo <= p3_out[23:16] + {p3_out[15:8], 1'b0} + p3_out[7:0];
        s_lc <= p3_c[23:16] + {p3_c[15:8], 1'b0} + p3_c[7:0];
        if (ev_fq) begin
            m1o <= sat_mean({2'd0, e1o}); m4o <= sat_mean({2'd0, e4o}); contrast_o <= sat_mean({2'd0, dvo});
            m1c <= sat_mean({2'd0, e1c}); m4c <= sat_mean({2'd0, e4c}); contrast_c <= sat_mean({2'd0, dvc});
            bright_c <= sat_mean(lumc_acc >> 2);
            brightness <= sat_mean(lum_acc >> 2);  // ~ sum / (4 * cells)
            lum_acc <= 27'd0;
            {e1o, e4o, dvo, e1c, e4c, dvc} <= 150'd0;
            lumc_acc <= 27'd0;
            dph <= 2'd1; dn <= 5'd0;
        end else if (s_v) begin
            {lo1, lo2, lo3, lo4} <= {lo, lo1, lo2, lo3};
            {lc1, lc2, lc3, lc4} <= {lc, lc1, lc2, lc3};
            if (s_k >= 9'd1) begin e1o <= acc_ad(e1o, lo, lo1); e1c <= acc_ad(e1c, lc, lc1); end
            if (s_k >= 9'd4) begin e4o <= acc_ad(e4o, lo, lo4); e4c <= acc_ad(e4c, lc, lc4); end
            dvo <= acc_ad(dvo, lo, brightness);
            dvc <= acc_ad(dvc, lc, bright_c);
            lumc_acc <= lumc_acc + s_lc;
            // (the composite's luminance sum: s_lo is p3_out's r + 2g + b one clock later, so this sums
            // the same cells as summing p3_out on p3_v between frame events -- one adder instead of three
            // chained 27-bit ones; brightness updates at ev_fq, one clock after ev_frame)
            lum_acc <= lum_acc + s_lo;
        end
        // once per frame: the two divisions, then the governor step
        if (!ev_fq && dph != 2'd0) begin
            if (dph != 2'd3 && dn == 5'd0) begin
                dq <= {(dph == 2'd1) ? m1o : m1c, 7'd0};
                dden <= (dph == 2'd1) ? m4o : m4c;
                drem <= 9'd0; dn <= 5'd1;
            end else if (dph != 2'd3 && dn <= 5'd15) begin
                if (dsh >= {1'b0, dden}) begin drem <= dsh - dden; dq <= {dq[13:0], 1'b1}; end
                else begin drem <= dsh; dq <= {dq[13:0], 1'b0}; end
                dn <= dn + 1'b1;
            end else if (dph != 2'd3) begin              // 15 steps done
                if (dph == 2'd1) rough_o <= dres; else rough_c <= dres;
                dn <= 5'd0;
                dph <= dph + 1'b1;
            end else begin
                if (!gv_en || !use_fb || show_field) gv_level <= 8'd0;
                else if (gv_bad) gv_level <= ({1'b0, gv_level} + gv_rate > {1'b0, gv_max}) ? gv_max : gv_level + gv_rate;
                else if (gv_level > gv_max) gv_level <= gv_max;
                else if (gv_level != 8'd0) gv_level <= gv_level - 1'b1;
                dph <= 2'd0;
            end
        end
        decay_g <= decay - mul8(decay, gv_level);
    end

    // ------------------------------------------------------------------ flash governor
    // One word per tile (16 x 9 tiles of 30 x 30 cells at 1080p; the LCD's 400 x 240 grid: 10 x 12 tiles of
    // 40 x 20 cells, 80 x 40 px -- the whole picture, each tile ~ the same share of the screen (0.8 % vs 0.7 %);
    // addresses {tile row, tile column}, 16 a row): [17:0] luminance sum this frame,
    // [25:18] last extreme of the tile mean, [26] direction of the last transition (1 = rising),
    // [34:27] leaky transition count (Q4: +16 per transition, -1/32 per frame; ~34 per flash/s).
    localparam TCW = (GW == 480) ? 30 : (GW == 400) ? 40 : 20,             // tile size (cells; 40 x 20 for the LCD's
               TCH = (GW == 480) ? 30 : (GW == 400) ? 20 : 10;             //  2 x 2 cells: 10 x 12 tiles; 20 x 10 on a 200-cell grid)
    localparam NTC = GW / TCW, NTR = GH / TCH;                           // tiles a row, tile rows (16 x 9 / 10 x 12)
    localparam [7:0] T_LAST = NTR * 16 - 1;                             // the last tile address (143 at 1080p)
    localparam [8:0] TMUL = (65536 + TCW * TCH / 2) / (TCW * TCH);      // the mean: sum x TMUL / 65536 (73 at 1080p)
    reg  [35:0] tw [0:NTR * 16 - 1];
    integer twi;
    initial for (twi = 0; twi < NTR * 16; twi = twi + 1) tw[twi] = 36'd0;   // (as the BSRAM starts; the sim's X otherwise)
    reg  [7:0]  t_a = 8'd0;
    reg  [35:0] t_q = 36'd0, t_d = 36'd0;
    reg         t_we = 1'b0;
    always @(posedge clk) begin
        if (t_we) tw[t_a] <= t_d;
        t_q <= tw[t_a];
    end
    reg  [5:0]  segc = 6'd0;                  // cell within the tile's segment (TCW cells, up to 40)
    reg  [3:0]  tcol = 4'd0;                  // tile column
    reg  [4:0]  rowc = 5'd0;                  // grid row within the tile row
    reg  [3:0]  trow = 4'd0;                  // tile row
    reg  [14:0] seg = 15'd0;                  // luminance sum of this segment
    reg  [1:0]  tph = 2'd0;                   // 0 idle, 1 read issued, 2 write
    reg  [14:0] seg_p;
    reg         first_p, pend = 1'b0;     // a finished segment waiting for the tile RAM
    reg  [7:0]  pend_a;
    reg  [7:0]  tfi = 8'd0;                   // frame-end tile index
    reg  [2:0]  tfs = 3'd0;                   // frame-end phase
    reg  [7:0]  nr_acc = 8'd0;
    // x TMUL as shifts and adds (no DSP): 73 = 64 + 8 + 1 at 1080p, 82 = 64 + 16 + 2 for the LCD's 40 x 20 tiles,
    // 328 = 256 + 64 + 8 for 20 x 10 tiles
    wire [26:0] tq = t_q[17:0];
    wire [26:0] tsum_m = (TMUL == 73) ? (tq << 6) + (tq << 3) + tq :
                         (TMUL == 82) ? (tq << 6) + (tq << 4) + (tq << 1) : (tq << 8) + (tq << 6) + (tq << 3);
    reg  [7:0]  tmean = 8'd0, t_ext = 8'd0, t_cnt = 8'd0;   // registered from the tile word
    reg         t_dir = 1'b0;
    // transition threshold from the last extreme: ~0.1 relative linear luminance needs fewer
    // steps of the (gamma-coded) mean at bright levels: 20 below 150, 16 below 200, 12 above
    reg  [7:0]  t_thr = 8'd20;
    wire [8:0]  ext_t = {1'b0, t_ext} + {1'b0, t_thr}, mean_t = {1'b0, tmean} + {1'b0, t_thr};
    wire        up_tr = !t_dir && {1'b0, tmean} >= ext_t && t_ext < 8'd235;    // dark -> light
    wire        dn_tr =  t_dir && mean_t <= {1'b0, t_ext} && tmean < 8'd235;   // light -> dark
    wire [8:0]  cnt_r = {1'b0, t_cnt} + 9'd31;                                // decay rounds up: reaches 0
    wire [7:0]  cnt_d = t_cnt - {3'd0, cnt_r[8:5]};
    wire [8:0]  cnt_u = {1'b0, cnt_d} + 9'd16;
    always @(posedge clk) begin
        t_we <= 1'b0;
        // ---- accumulate cell luminance into the tile of each TCW-cell segment ----
        if (s_v) begin
            if (s_k == 9'd0) begin
                segc <= 6'd1; tcol <= 4'd0; seg <= {7'd0, lo};
                if (rowc == TCH - 1) begin rowc <= 5'd0; trow <= trow + 1'b1; end else rowc <= rowc + 1'b1;
            end else if (segc == TCW - 1) begin
                segc <= 6'd0;
                seg_p <= seg + lo; first_p <= (rowc == 5'd0);
                pend <= 1'b1; pend_a <= {trow, tcol};
                tcol <= tcol + 1'b1; seg <= 15'd0;
            end else begin
                segc <= segc + 1'b1; seg <= seg + lo;
            end
        end
        // the tile RAM has one port: a pending segment goes first unless the frame loop is mid-tile
        if (pend && tph == 2'd0 && tfs != 3'd2 && tfs != 3'd5 && tfs != 3'd3) begin
            t_a <= pend_a; tph <= 2'd1; pend <= 1'b0;                // read the tile word
        end else if (tph == 2'd1) tph <= 2'd2;
        else if (tph == 2'd2) begin
            t_we <= 1'b1;
            t_d  <= {t_q[35:18], first_p ? {3'd0, seg_p} : t_q[17:0] + seg_p};
            tph  <= 2'd0;
        end
        // ---- once per frame: tile means, transitions, risk, calm ----
        if (ev_fq) begin
            tfi <= 8'd0; tfs <= 3'd1; nr_acc <= 8'd0;
            rowc <= TCH - 1; trow <= 4'hF;            // the first row of the next frame starts tile row 0
        end else if (tfs == 3'd1) begin
            if (!pend && tph == 2'd0) begin t_a <= tfi; tfs <= 3'd2; end
        end
        else if (tfs == 3'd2) tfs <= 3'd5;            // reading
        else if (tfs == 3'd5) begin                   // tile word -> mean, extreme, direction, count
            tmean <= tsum_m[23:16]; t_ext <= t_q[25:18]; t_dir <= t_q[26]; t_cnt <= t_q[34:27];
            t_thr <= (t_q[25:18] >= 8'd200) ? 8'd12 : (t_q[25:18] >= 8'd150) ? 8'd16 : 8'd20;
            tfs <= 3'd3;
        end else if (tfs == 3'd3) begin
            t_we <= 1'b1;
            if (up_tr || dn_tr)
                t_d <= {1'b0, cnt_u[8] ? 8'hFF : cnt_u[7:0], up_tr, tmean, 18'd0};
            else
                t_d <= {1'b0, cnt_d, t_dir,
                        (t_dir ? (tmean > t_ext) : (tmean < t_ext)) ? tmean : t_ext, 18'd0};   // follow the extreme
            if (t_cnt >= 8'd64) nr_acc <= nr_acc + 1'b1;          // ~1.9 flashes/s, or a burst of 4 transitions
            if (tfi == T_LAST) tfs <= 3'd4;          // (addresses with a column >= NTC: never written, sum 0)
            else begin tfi <= tfi + 1'b1; tfs <= 3'd1; end
        end else if (tfs == 3'd4) begin
            n_risk <= nr_acc;
            if (!safe) calm <= 8'd0;
            else if (nr_acc >= 8'd2) calm <= (calm > 8'd223) ? 8'hFF : calm + 8'd32;
            else if (calm != 8'd0) calm <= calm - 1'b1;
            tfs <= 3'd0;
        end
    end

    // ------------------------------------------------------------------ job sequencer
    always @(posedge clk) begin
        m_start <= 1'b0; f_go <= 1'b0; f_start <= 1'b0;
        ws_q <= fs[wc_n[8:0]];
        case (job)
        J_IDLE: begin
            sd_req <= 1'b0;
            if (ev_frame) begin
                buf_sel <= ~buf_sel; wb_done <= 9'd0;
                fb_ok <= use_fb && sd_okf && sd_ok; sd_okf <= 1'b1;
                use_fb  <= (fb_en || safe) && sd_ok;
                job <= J_COEF; cstep <= 4'd0;
            end else if (ev_slot) begin
                row <= yrow_q + 1'b1;
                job <= J_SETUP; sstep <= 3'd0; m_wait <= 1'b0; m7s <= 4'd0;
            end
        end
        J_COEF: begin
            // frame transform: a = s cos(theta), bq = s sin(theta) (small-angle cos), and the
            // source (u00, v00) of cell (0, 0); one product at a time on the shared multiplier
            if (cstep == 0) begin
                CX  <= $signed({22'd0, GW[9:1]}) + ($signed(cxo) <<< 1);
                CY  <= $signed({22'd0, GH[9:1]}) + $signed(cyo);
                nCX <= -$signed({10'd0, GW[9:1]}) - ($signed(cxo) <<< 1);
                t1  <= rot_b <<< 6;                                 // theta in Q16 (rot / 1024 rad)
                t2  <= 32'sd65536 + (zoom_b <<< 7);                 // scale in Q16 (1 + zoom / 512)
                u00 <= (tx_b <<< 12) + $signed({16'd0, dither ? dq_u : 16'd0});   // the shift (+ dither)
                v00 <= (ty_b <<< 12) + $signed({16'd0, dither ? dq_v : 16'd0});
                dq_u <= dq_u + 16'hB505; dq_v <= dq_v + 16'h6A0A;
                t_phx <= t_phx + {{4{turb_speed[7]}}, turb_speed, 4'd0};
                t_phy <= t_phy + {{4{turb_speed[7]}}, turb_speed, 4'd0} + {{5{turb_speed[7]}}, turb_speed, 3'd0};
                t_pm  <= t_pm  + {{5{turb_speed[7]}}, turb_speed, 3'd0};
                m7_pe <= m7_pn; m7_on <= (m7_pn != 8'sd0);                           // Mode 7: glide
                m7_he <= (m7_he < m7_h) ? m7_he + 1'b1 : (m7_he > m7_h) ? m7_he - 1'b1 : m7_he;
                m7_cap <= (safe && m7_cfg[2]) ? 2'd1 : m7_cfg[2:1]; m7_sf <= safe; m7_fog <= m7_cfg[3];
                cstep <= 4'd1; m_wait <= 1'b0;
            end else if (!m_wait) begin
                m_start <= 1'b1; m_wait <= 1'b1;
                case (cstep)
                    4'd1: begin m_a <= t1; m_b <= t1; end                         // theta^2
                    4'd2: begin m_a <= t2; m_b <= 32'sd65536 - t3; end            // s cos
                    4'd3: begin m_a <= t2; m_b <= t1; end                         // s sin
                    4'd4: begin m_a <= a;   m_b <= nCX; end
                    4'd5: begin m_a <= bq;  m_b <= CY; end
                    4'd6: begin m_a <= bq;  m_b <= CX; end
                    default: begin m_a <= a; m_b <= CY; end
                endcase
            end else if (m_done) begin
                m_wait <= 1'b0;
                cstep  <= cstep + 1'b1;
                case (cstep)
                    4'd1: begin
                        t3  <= m_p >>> 17;                         // theta^2 / 2
                        u00 <= u00 + (CX <<< 16);                  // (the centre: + (CX, CY))
                        v00 <= v00 + (CY <<< 16);
                        cu  <= u00 + (CX <<< 16); cv <= v00 + (CY <<< 16);
                    end
                    4'd2: a    <= m_p >>> 16;
                    4'd3: bq   <= m_p >>> 16;
                    4'd4: u00  <= u00 + m_p[27:0];                 // - a CX
                    4'd5: u00  <= u00 + m_p[27:0];                 // + bq CY
                    4'd6: v00  <= v00 - m_p[27:0];                 // - bq CX
                    default: begin
                        v00 <= v00 - m_p[27:0];                    // - a CY
                        row <= 9'd0;                               // prepare row 0
                        job <= J_SETUP; sstep <= 3'd0; m7s <= 4'd0;
                    end
                endcase
            end
        end
        J_SETUP: begin
            // source of cell (0, row): (u00, v00) + row * (-sin, cos) * s, and the turbulence phases:
            // steps 0..3 products row * bq, row * a, row * k, row * k2; 4 the row's meander of the column
            // shears; 5 start the row (the row shear is added per cell, see t_step)
            if (m7_on && m7s != 4'd9) begin
                // Mode 7 instead of steps 0, 1: 0 horizon row, 1 D = 1 + p (row - horizon) 2^M7SH, 2 sigma
                // = 1 / D (18 clocks), 3, 4 the steps (a, bq) sigma, 5..8 the row's start: the centre +
                // sigma ((-bq, a) (row - CY) - (a, bq) CX)
                if (m7s == 4'd2) begin
                    if (m7_dc != 5'd0) begin
                        m7_dc <= m7_dc - 1'b1;
                        if (m7_r2 >= {1'b0, m7_d}) begin m7_rem <= m7_r2[19:0] - m7_d; m7_q <= {m7_q[16:0], 1'b1}; end
                        else begin m7_rem <= m7_r2[19:0]; m7_q <= {m7_q[16:0], 1'b0}; end
                    end else begin
                        m7_dep <= m7_q[17:10] | {8{m7_q[17] & m7_q[16]}};          // (sigma >= 3: 255)
                        m7s <= 4'd3;
                    end
                end else if (!m_wait) begin
                    m_start <= 1'b1; m_wait <= 1'b1;
                    case (m7s)
                        4'd0: begin m_a <= {12'd0, m7_he}; m_b <= {10'd0, GH}; end
                        4'd1: begin m_a <= {{12{m7_pe[7]}}, m7_pe}; m_b <= $signed({11'd0, row}) - $signed({11'd0, m7_hr}); end
                        4'd3: begin m_a <= $signed({2'b00, m7_q}); m_b <= a[19:0]; end
                        4'd4: begin m_a <= $signed({2'b00, m7_q}); m_b <= bq[19:0]; end
                        4'd5: begin m_a <= bqr[19:0]; m_b <= $signed({11'd0, row}) - CY; end
                        4'd6: begin m_a <= ar[19:0];  m_b <= $signed({11'd0, row}) - CY; end
                        4'd7: begin m_a <= ar[19:0];  m_b <= CX; end
                        default: begin m_a <= bqr[19:0]; m_b <= CX; end
                    endcase
                end else if (m_done) begin
                    m_wait <= 1'b0;
                    m7s <= m7s + 1'b1;
                    case (m7s)
                        4'd0: m7_hr <= m_p[16:8];
                        4'd1: begin
                            m7_d <= ($signed(m7_dr) < $signed({8'd0, m7_dmin})) ? m7_dmin :
                                    ($signed(m7_dr) > $signed({8'd0, m7_dmax})) ? m7_dmax : m7_dr[19:0];
                            m7_rem <= 20'd16384; m7_dc <= 5'd18;
                        end
                        4'd3: ar  <= m_p >>> 16;
                        4'd4: bqr <= m_p >>> 16;
                        4'd5: u <= u_nx;                   // cu - p
                        4'd6: v <= v_nx;                   // cv + p
                        4'd7: u <= u_nx;                   // u - p
                        default: begin v <= v_nx; sstep <= 3'd2; end   // v - p
                    endcase
                end
            end else if (sstep < 3'd4 && !m_wait) begin
                m_start <= 1'b1; m_wait <= 1'b1;
                m_a <= (sstep == 3'd0) ? bq : (sstep == 3'd1) ? a : (sstep == 3'd2) ? {8'd0, t_k} : {23'd0, t_k2};
                m_b <= {11'd0, row};
            end else if (sstep < 3'd4 && m_done) begin
                m_wait <= 1'b0;
                if (sstep == 3'd0) u <= u_nx; else if (sstep == 3'd1) v <= v_nx;            // u00 - p, v00 + p
                else if (sstep == 3'd2) t_phr <= t_phy + m_p[15:0];
                else t_pmc <= t_pm + 16'h5555 + m_p[15:0];                                 // (the row's meander phase)
                sstep <= sstep + 1'b1;
            end else if (sstep == 3'd4 && (u[27] || $signed(u[27:16]) >= $signed(GW12) || v[27] || $signed(v[27:16]) >= $signed(GH12))) begin
                u <= wr1(u, GW12); v <= wr1(v, GH12);                                    // the row's start point into the period
            end else if (sstep == 3'd4) begin
                t_mrow <= t_pmo[11:0]; t_mrs <= t_smo; t_col <= 9'd0;                     // (a clock early: stb_q reads column 0)
                sstep <= 3'd5;
            end else if (sstep == 3'd5) begin
                t_ph3 <= t_mrs ? t_phx - {t_mrow, 4'd0} : t_phx + {t_mrow, 4'd0}; t_pmc <= t_pm; t_init <= 3'd0;
                if (!m7_on) begin ar <= a; bqr <= bq; end
                n_iss <= 10'd0; n_ret <= 10'd0;
                job <= J_WAITCA;
            end
        end
        J_WAITCA: begin                                              // wait for the CA and field rows
            nf_buf <= row % 3;
            rsel   <= row % 5;
            uan_r <= ua_nx; van_r <= va_nx; rd_first <= 1'b1;       // (u, v settled)
            // fill the shear pipeline: steps 0..2 bring cell 0 to stage 3, step 3 adds its shears (cell 0)
            // and brings cell 1; then every accepted read (and the first J_READ clock) steps it
            if (t_init == 3'd3) begin un_r <= un_nx; vn_r <= vn_nx; end
            if (t_init != 3'd4) begin
                `T_STEP
                t_init <= t_init + 1'b1;
            end
            if (ca_ok_r && nf_row_ok && t_init == 3'd4) begin
                job <= J_READ;
                // glitch band for this row
                if (g_left != 4'd0 && g_act) g_left <= g_left - 1'b1;
                else if (g_rng[7:0] < g_amount) begin
                    g_act <= 1'b1;
                    g_left <= g_rng[11:8] & {g_band[1:0], 2'b11};
                    g_slip <= g_slip_c;
                end else g_act <= 1'b0;
            end
            else if (!sd_ok) job <= J_IDLE;
        end
        J_READ: begin
            if (use_fb) begin
                if (n_iss < GW) begin
                    sd_req <= 1'b1; sd_we <= 1'b0;
                    if (rd_first) begin                              // (sd_req is 0 here: no accept)
                        rd_first <= 1'b0;
                        sd_addr_r <= base_rd | {3'd0, gbend(fw_next)};   // cell 0
                        un_r <= un_nx; uan_r <= ua_nx;             // next: cell 1
                        vn_r <= vn_nx; van_r <= va_nx;
                        `T_STEP
                    end else if (sd_req && sd_ready) begin
                        n_iss <= n_iss + 1'b1;
                        un_r <= un_nx; uan_r <= ua_nx;
                        vn_r <= vn_nx; van_r <= va_nx;
                        `T_STEP
                        if (n_iss == GW - 1) sd_req <= 1'b0;
                        else sd_addr_r <= base_rd | {3'd0, gbend(fw_next)};
                    end
                end
            end
            if (ret_v) n_ret <= n_ret + 1'b1;
            if (n_ret == GW && !p1_v && !pb_v && !ps_v && !pq_v && !pd_v && !p2_v && !pz_v && !pa_v && !p3_v) begin
                // write back the row two above through the filter (it now has its neighbours);
                // after the last row, the last two as well
                if (use_fb && row >= 9'd2) begin
                    wq <= row - 9'd2; f_extra <= ({1'b0, row} == GH - 10'd1) ? 2'd2 : 2'd0;
                    w_last <= {1'b0, row} == GH - 10'd1;
                    f_start <= 1'b1; job <= J_FILT;
                end else if (use_fb && {1'b0, row} == GH - 10'd1) begin      // (tiny frames)
                    wq <= 9'd0; f_extra <= row[1:0]; f_start <= 1'b1; job <= J_FILT; w_last <= 1'b1;
                end else job <= J_IDLE;
            end
        end
        J_FILT: begin
            // start the filter (wq settles first); the write-back follows it cell by cell
            f_go <= f_start; f_start <= 1'b0;
            if (f_go) begin job <= J_WRITE; wc <= 10'd0; wc1 <= 10'd1; w_go <= 1'b0; end
        end
        J_WRITE: begin
            // stream the row: once the filter is WGO cells ahead the request stays up and each accepted write presents the
            // next cell at once (ws_q follows wc_n), a write a clock while the controller takes them. Trickled at the
            // filter's pace (one in 3 clocks) the gaps let the lower clients in, each a read-to-write turnaround and a row
            // change: at 2 x 2 cells the rows would overrun their time
            sd_we <= 1'b1;
            if (f_cnt >= WGO) w_go <= 1'b1;
            if (w_acc) begin
                wc <= wc1; wc1 <= wc1 + 1'b1;
                sd_addr_r <= base_wr | {3'd0, wq, wc1[8:0]};
                sd_req <= f_cnt > wc1 && wc1 != GW && !w_yield;
                if (wc == GW - 1) begin
                    sd_req <= 1'b0;
                    wb_done <= wq + 1'b1;                    // (rows 0 .. wq written back)
                    if (f_extra != 2'd0) begin                  // the frame's last rows
                        wq <= wq + 1'b1; f_extra <= f_extra - 1'b1;
                        f_start <= 1'b1; job <= J_FILT;
                    end else begin job <= J_IDLE; w_last <= 1'b0; end
                end
            end else begin
                sd_addr_r <= base_wr | {3'd0, wq, wc[8:0]};
                sd_req <= (w_go || f_cnt >= WGO) && f_cnt > wc && !w_yield;   // (fs[wc] in ws_q: written a clock before f_cnt passed it)
            end
        end
        default: job <= J_IDLE;
        endcase
        if (ev_frame && job != J_IDLE && job != J_COEF && job != J_SETUP) begin
            // overran (shouldn't happen): abandon the row and start the frame
            if (overruns != 16'hFFFF) overruns <= overruns + 1'b1;
            job <= J_COEF; cstep <= 4'd0; sd_req <= 1'b0;
            buf_sel <= ~buf_sel; use_fb <= (fb_en || safe) && sd_ok; wb_done <= 9'd0;
            fb_ok <= use_fb && sd_okf && sd_ok; sd_okf <= 1'b1;
        end
        if (!sd_ok) sd_okf <= 1'b0;
        if (ev_frame) w_last <= 1'b0;
        if (rst) begin job <= J_IDLE; sd_req <= 1'b0; w_last <= 1'b0; end
    end

    // ------------------------------------------------------------------ write-back filter
    // Row wq is streamed from the ring into fs, one cell every 3 clocks and one colour channel per
    // clock through a single datapath (the three channels share it). It runs alongside J_WRITE,
    // which waits for each cell (f_cnt); the write-back needs at least 3 clocks per cell anyway.
    // Per channel
    //     out = C + (k1 L1 - k2 L2) / 512,   L_d = (sum of the 4 neighbours at distance d) - 4 C,
    // neighbours outside the frame replaced by C. f >= 0: k1 = min(f, 64), k2 = 0: diffusion
    // (k1 <= 64 keeps every spatial pattern from changing sign between frames: no flicker).
    // f < 0: k1 = 64, k2 = |f|: blur at distance 1, sharpening at distance 2 -- a band-pass, so
    // patterns ~4 cells across grow (Turing-like) while the one-cell checkerboard is damped.
    // Pipeline: read and a 5-tap chain that brings the cell to the centre (vertical neighbours
    // ride along), both advancing once per 3 clocks (f_en); then per clock: the channel's bytes;
    // sums; |L1|, |L2| and signs; products; their signed sum; C + sum / 512, clamped.
    // Unsigned maths with explicit two's complement only (see turb_sin).
    reg        f_run = 1'b0;
    reg [9:0]  fc = 10'd0;
    reg [1:0]  f_ph = 2'd0;                  // channel slot 0..2; the chain advances after slot 2
    wire       f_en = (f_ph == 2'd2);
    reg [2:0]  s_m2 = 3'd0, s_m1 = 3'd0, s_c = 3'd0, s_p1 = 3'd0, s_p2 = 3'd0;  // slots of rows wq-2 .. wq+2
    reg        e_m2 = 1'b0, e_m1 = 1'b0, e_p1 = 1'b0, e_p2 = 1'b0;          // those rows exist
    reg        f_v1 = 1'b0, f_vA = 1'b0, f_vB = 1'b0, f_vC = 1'b0;
    reg [8:0]  f_k1 = 9'd0, f_kA = 9'd0, f_kB = 9'd0, f_kC = 9'd0;
    reg [26:0] hA = 27'd0, hB = 27'd0, hC = 27'd0;     // cells kC+2 .. kC ({optics, colour})
    reg [23:0] hL1 = 24'd0, hL2 = 24'd0;               // cells kC-1, kC-2
    // the vertical neighbours (rows wq-2, wq-1, wq+1, wq+2 at the centre cell kC) are not carried down
    // a chain: the four non-centre ring memories are read a second time, in channel slot 1, at cell
    // f_kB (the cell that enters the centre at the next f_en), and the byte of the channel the next
    // clock works on is registered per memory (fx). (The centre row's memory is read in slot 2, for
    // the horizontal chain.) The same values at stage S as a carried chain, clock for clock.
    reg [7:0]  fx0 = 8'd0, fx1 = 8'd0, fx2 = 8'd0, fx3 = 8'd0, fx4 = 8'd0;
    reg        f_l1ok = 1'b0, f_l2ok = 1'b0;   // the centre cell has a left neighbour at 1 / 2
    // per-clock single-channel stages (S: the channel's bytes, then 2..5), tagged
    reg        f_vS = 1'b0, f_v2 = 1'b0, f_v3 = 1'b0, f_v4 = 1'b0, f_v5 = 1'b0;
    reg [8:0]  f_kS = 9'd0, f_k2 = 9'd0, f_k3 = 9'd0, f_k4 = 9'd0, f_k5 = 9'd0;
    reg [1:0]  f_hS = 2'd0, f_h2 = 2'd0, f_h3 = 2'd0, f_h4 = 2'd0, f_h5 = 2'd0;   // channel
    reg [63:0] f_nS = 64'd0;                 // {L1, R1, U1, D1, L2, R2, U2, D2}
    reg [7:0]  f_cS = 8'd0, f_c2 = 8'd0, f_c3 = 8'd0, f_c4 = 8'd0, f_c5 = 8'd0;
    reg [9:0]  f_cpt = 10'd0, f_cmt = 10'd0; // erosion: C + T and C + 256 - T (never negative)
    reg [19:0] f_sm2 = 20'd0;                // {N1, N2}
    reg [31:0] f_eu2 = 32'd0, f_ed2 = 32'd0; // the 4 uphill excesses {L, R, U, D}, the 4 downhill
    reg [21:0] f_m3 = 22'd0;                 // {L1, L2} (11-bit two's complement); erosion {P, D}
    // {k1 L1 (18 bits), k2 L2 (19 bits)}, two's complement (signed DSP products; kept apart from the
    // subtraction after them so the two multipliers are not fused with it)
    reg [36:0] f_t4 /* synthesis syn_keep=1 */ = 37'd0;
    reg [19:0] f_s5 = 20'd0;                 // signed sum, 20 bits two's complement
    reg [7:0]  f_o0 = 8'd0, f_o1 = 8'd0;     // channels 0, 1 of the cell being assembled
    reg [1:0]  f_lS = 2'd0, f_l2 = 2'd0, f_l3 = 2'd0;   // the cell's blur level (depth of field)
    wire [7:0] f_fab = filt_e[7] ? (~filt_e + 8'd1) : filt_e;            // |filt|
    wire [6:0] f_ke  = (f_fab > 8'd64) ? 7'd64 : f_fab[6:0];               // erosion rate
    wire [6:0] f_k1m = ero_e ? f_ke : filt_e[7] ? 7'd64 : (filt_e > 8'd64) ? 7'd64 : filt_e[6:0];
    wire [7:0] f_k2m = ero_e ? {1'b0, f_ke} : filt_e[7] ? f_fab : 8'd0;
    wire [26:0] wqa [0:7];                   // ring outputs by slot
    assign wqa[0] = wq0; assign wqa[1] = wq1; assign wqa[2] = wq2; assign wqa[3] = wq3; assign wqa[4] = wq4;
    assign wqa[5] = wq4; assign wqa[6] = wq4; assign wqa[7] = wq4;
    function [2:0] slot_add; input [2:0] sl; input [2:0] d;   // (sl + d) mod 5, d < 5
        reg [3:0] t; begin t = {1'b0, sl} + {1'b0, d}; slot_add = (t >= 4'd5) ? t - 4'd5 : t[2:0]; end
    endfunction
    function [7:0] chb; input [23:0] w; input [1:0] c;         // channel c's byte
        chb = (c == 2'd0) ? w[7:0] : (c == 2'd1) ? w[15:8] : w[23:16];
    endfunction
    // the centre cell's neighbours, clamped at the edges
    wire [23:0] nL1 = f_l1ok ? hL1 : hC[23:0], nL2 = f_l2ok ? hL2 : hC[23:0];
    wire [23:0] nR1 = f_vB ? hB[23:0] : hC[23:0], nR2 = f_vA ? hA[23:0] : hC[23:0];
    wire [7:0]  cS = chb(hC[23:0], f_ph);
    wire [7:0]  fxa [0:7];                   // the per-memory bytes by slot
    assign fxa[0] = fx0; assign fxa[1] = fx1; assign fxa[2] = fx2; assign fxa[3] = fx3; assign fxa[4] = fx4;
    assign fxa[5] = fx4; assign fxa[6] = fx4; assign fxa[7] = fx4;
    wire [7:0]  bU2 = e_m2 ? fxa[s_m2] : cS, bU1 = e_m1 ? fxa[s_m1] : cS;
    wire [7:0]  bD1 = e_p1 ? fxa[s_p1] : cS, bD2 = e_p2 ? fxa[s_p2] : cS;
    // ring reads: slot 2 (f_en) the centre row's memory at fc, slot 1 the other four at f_kB
    wire        f_rv = (f_ph == 2'd1);
    wire [8:0]  f_ra = f_rv ? f_kB : fc[8:0];
    wire [1:0]  f_ph_nx = (f_go || f_en) ? 2'd0 : f_ph + 1'b1;   // (f_ph after this clock)
    // stage 2b: the neighbour sums; erosion: per neighbour n, uphill excess max(n - (C + T), 0)
    // and downhill excess max((C - T) - n, 0) (as (C + 256 - T) - (n + 256)), 8 bits each,
    // the comparison being the borrow of the subtraction
    wire [9:0] f_s1 = ({2'b00, f_nS[63:56]} + {2'b00, f_nS[55:48]}) + ({2'b00, f_nS[47:40]} + {2'b00, f_nS[39:32]});
    wire [9:0] f_s2 = ({2'b00, f_nS[31:24]} + {2'b00, f_nS[23:16]}) + ({2'b00, f_nS[15:8]}  + {2'b00, f_nS[7:0]});
    wire [31:0] f_eu, f_ed;
    genvar fe;
    generate for (fe = 0; fe < 4; fe = fe + 1) begin : g_ero
        wire [10:0] du = {3'b000, f_nS[32 + 8*fe +: 8]} - {1'b0, f_cpt};
        wire [10:0] dd = {1'b0, f_cmt} - {3'b001, f_nS[32 + 8*fe +: 8]};
        assign f_eu[8*fe +: 8] = du[10] ? 8'd0 : du[7:0];
        assign f_ed[8*fe +: 8] = dd[10] ? 8'd0 : dd[7:0];
    end endgenerate
    // stage 3: |L1|, |L2| and the signs of the two terms (+k1 L1, -k2 L2); erosion: the uphill
    // sum P and downhill sum D (+k P, -k D)
    wire [9:0]  f_c4x = {f_c2, 2'b00};
    wire [10:0] f_d1 = {1'b0, f_sm2[19:10]} - {1'b0, f_c4x};
    wire [10:0] f_d2 = {1'b0, f_sm2[9:0]}   - {1'b0, f_c4x};
    wire [9:0]  f_ep = ({2'b00, f_eu2[31:24]} + {2'b00, f_eu2[23:16]}) + ({2'b00, f_eu2[15:8]} + {2'b00, f_eu2[7:0]});
    wire [9:0]  f_en2 = ({2'b00, f_ed2[31:24]} + {2'b00, f_ed2[23:16]}) + ({2'b00, f_ed2[15:8]} + {2'b00, f_ed2[7:0]});
    // stage 5: signed sum (20-bit two's complement); stage 6: centre + sum / 512, clamped
    // depth of field: out of focus, at least blur 16 / 32 / 64 and the sharpening halved / gone
    wire        f_dof = dof_on && !ero_e && f_l3 != 2'd0;
    wire [6:0]  f_kb  = (f_l3 == 2'd1) ? 7'd16 : (f_l3 == 2'd2) ? 7'd32 : 7'd64;
    wire [6:0]  f_k1c = (f_dof && f_kb > f_k1m) ? f_kb : f_k1m;
    wire [7:0]  f_k2c = !f_dof ? f_k2m : (f_l3 == 2'd1) ? {1'b0, f_k2m[7:1]} : 8'd0;
    wire signed [17:0] f_p1 = $signed(f_m3[21:11]) * $signed({1'b0, f_k1c});   // (|.| <= 1020 x 64)
    wire signed [18:0] f_p2 = $signed(f_m3[10:0])  * $signed({1'b0, f_k2c});   // (|.| <= 1020 x 255)
    wire [19:0] f_b1 = {{2{f_t4[36]}}, f_t4[36:19]};
    wire [19:0] f_b2 = {f_t4[18], f_t4[18:0]};
    wire [11:0] f_dl  = {f_s5[19], f_s5[9 +: 11]};
    wire [11:0] f_o12 = {4'd0, f_c5} + f_dl;
    wire [7:0]  f_out = f_o12[11] ? 8'd0 : (f_o12[10:8] != 3'd0) ? 8'd255 : f_o12[7:0];

    always @(posedge clk) begin
        f_ph <= f_en ? 2'd0 : f_ph + 1'b1;
        if (f_en) begin
            if (f_run) begin fc <= fc + 1'b1; if (fc == GW - 1) f_run <= 1'b0; end
            // stage 1: the centre row at cell fc (its memory is read below)
            f_v1 <= f_run; f_k1 <= fc[8:0];
            // stage 2: the chain
            f_vA <= f_v1; f_kA <= f_k1; hA <= wqa[s_c];
            f_vB <= f_vA; f_kB <= f_kA; hB <= hA;
            f_vC <= f_vB; f_kC <= f_kB; hC <= hB;
            hL1 <= hC[23:0]; hL2 <= hL1;
            f_l1ok <= f_kB >= 9'd1; f_l2ok <= f_kB >= 9'd2;   // (for the cell entering the centre)
        end
        // ring reads (each memory once per cell: the centre row's in slot 2, the others in slot 1)
        if (s_c == 3'd0 ? f_en : f_rv) wq0 <= ws0[f_ra];
        if (s_c == 3'd1 ? f_en : f_rv) wq1 <= ws1[f_ra];
        if (s_c == 3'd2 ? f_en : f_rv) wq2 <= ws2[f_ra];
        if (s_c == 3'd3 ? f_en : f_rv) wq3 <= ws3[f_ra];
        if (s_c >= 3'd4 ? f_en : f_rv) wq4 <= ws4[f_ra];
        // the vertical neighbours' bytes of the next clock's channel
        fx0 <= chb(wq0, f_ph_nx); fx1 <= chb(wq1, f_ph_nx); fx2 <= chb(wq2, f_ph_nx);
        fx3 <= chb(wq3, f_ph_nx); fx4 <= chb(wq4, f_ph_nx);
        // stage S: channel f_ph of the centre cell and its neighbours
        f_vS <= f_vC; f_kS <= f_kC; f_hS <= f_ph; f_cS <= cS; f_lS <= hC[26:25];
        f_nS <= {chb(nL1, f_ph), chb(nR1, f_ph), bU1, bD1,
                 chb(nL2, f_ph), chb(nR2, f_ph), bU2, bD2};
        f_cpt <= {2'b00, cS} + {2'b00, tal_e};
        f_cmt <= {2'b01, cS} - {2'b00, tal_e};
        // stage 2b: sums
        f_v2 <= f_vS; f_k2 <= f_kS; f_h2 <= f_hS; f_c2 <= f_cS; f_l2 <= f_lS;
        f_sm2 <= {f_s1, f_s2}; f_eu2 <= f_eu; f_ed2 <= f_ed;
        // stage 3
        f_v3 <= f_v2; f_k3 <= f_k2; f_h3 <= f_h2; f_c3 <= f_c2; f_l3 <= f_l2;
        // out = C + (k1 L1 - k2 L2) / 512; erosion C + k (P - D) / 512
        f_m3 <= ero_e ? {1'b0, f_ep, 1'b0, f_en2} : {f_d1, f_d2};
        // stage 4: products
        f_v4 <= f_v3; f_k4 <= f_k3; f_h4 <= f_h3; f_c4 <= f_c3;
        f_t4 <= {f_p1, f_p2};
        // stage 5
        f_v5 <= f_v4; f_k5 <= f_k4; f_h5 <= f_h4; f_c5 <= f_c4;
        f_s5 <= f_b1 - f_b2;
        // stage 6: assemble the cell, then into the write-back buffer
        if (f_v5) begin
            if (f_h5 == 2'd0) f_o0 <= f_out;
            else if (f_h5 == 2'd1) f_o1 <= f_out;
            else begin fs[f_k5] <= {f_out, f_o1, f_o0}; f_cnt <= {1'b0, f_k5} + 10'd1; end
        end
        if (f_go) begin
            fc <= 10'd0; f_run <= 1'b1; f_ph <= 2'd0; f_cnt <= 10'd0;
            s_c  <= wq % 5;
            s_m2 <= slot_add(wq % 5, 3'd3); s_m1 <= slot_add(wq % 5, 3'd4);
            s_p1 <= slot_add(wq % 5, 3'd1); s_p2 <= slot_add(wq % 5, 3'd2);
            e_m2 <= wq >= 9'd2; e_m1 <= wq >= 9'd1;
            e_p1 <= {1'b0, wq} + 10'd1 < GH; e_p2 <= {1'b0, wq} + 10'd2 < GH;
        end
    end

    // ------------------------------------------------------------------ picture for the noise field
    localparam [14:0] PW = GWM / 2;              // blocks per row
    reg [7:0]  pic [0:(PW * ((GH + 1) / 2)) - 1];
    reg [14:0] pic_rb = 15'd0, pw_addr = 15'd0;
    reg [7:0]  pw_data = 8'd0;
    reg        pw_we = 1'b0;
    reg [7:0]  pw_v;
    always @(posedge clk) begin
        case (pic_sel)
            2'd1:    pw_v = p3_out[23:16];
            2'd2:    pw_v = p3_out[15:8];
            2'd3:    pw_v = p3_out[7:0];
            default: pw_v = ({2'b00, p3_out[23:16]} + {1'b0, p3_out[15:8], 1'b0} + {2'b00, p3_out[7:0]}) >> 2;
        endcase
        pw_we   <= p3_v && p3_row0 && p3_k[0];
        pic_rb  <= {7'd0, row[8:1]} * PW;                       // (constant: shifts and adds)
        pw_addr <= pic_rb + {7'd0, p3_k[8:1]};
        pw_data <= pic_inv ? ~pw_v : pw_v;
        if (pw_we) pic[pw_addr] <= pw_data;
        pic_q <= pic[pic_raddr];
    end

    // ------------------------------------------------------------------ display
    // the geometry engine's rows: while on, it writes the display line buffer instead of the
    // compositor (the compositor still writes back to SDRAM as always)
    wire        dr_lbwe, dr_on;
    wire [9:0]  dr_lbwa;
    wire [23:0] dr_lbwd;
    // the geometry engine (geng.v): rows into the line buffer (instead of the compositor, while its rows are on), a column and
    // a brightness per display pixel
    wire        g_cols, g_lines;
    wire [10:0] g_col;
    wire [8:0]  g_light;
    wire [15:0] g_icount;
    geng #(.GW(GW), .GH(GH), .CELL_LOG2(CELL_LOG2), .H_ACTIVE(H_ACTIVE), .V_ACTIVE(V_ACTIVE), .H_TOTAL(H_TOTAL), .V_TOTAL(V_TOTAL)) u_geng (
        .clk(clk), .x(x), .y(y), .frame(ev_frame), .use_fb(mix_fb), .safe(safe), .base(base_rd),
        .reg_wr(gp_wr), .reg_addr(gp_wa), .reg_data(gp_wd),
        .req(dr_req), .addr(dr_addr), .ready(dr_ready), .rvalid(dr_rvalid), .rdata(sd_rd_data),
        .lb_we(dr_lbwe), .lb_wa(dr_lbwa), .lb_wd(dr_lbwd), .rows_on(dr_on), .lines(g_lines),
        .cols_on(g_cols), .col(g_col), .light(g_light), .miss(dr_miss), .cut_y(dr_cuty), .icount(g_icount));
    assign gp_stat = {1'b1, g_icount[14:0]};
    always @(posedge clk)
        if (dr_on ? dr_lbwe : p3_v) lb[dr_on ? dr_lbwa : {p3_row0, p3_k}] <= dr_on ? dr_lbwd : p3_out;
    reg [9:0]  d_addr;
    reg [23:0] lb_q2, lb_q3;
    reg [11:0] x1, y1, x2, y2, x3, y3, x4, y4;
    reg        de1, hs1, vs1, de2, hs2, vs2, de3, hs3, vs3, de4, hs4, vs4;
    // the display stage: the engine's column (x while it has none) and its light (256 = 1) per pixel
    wire [11:0] m_px = g_cols ? {1'b0, g_col} : x;   // (no engine column: x itself)
    wire [11:0] m_pxc = m_px >> CELL_LOG2;
    wire [8:0]  m_col = m_pxc[8:0];
    reg  [8:0]  gl1 = 9'd256, gl2 = 9'd256, gl3 = 9'd256, gl4 = 9'd256;
    function [7:0] lit; input [7:0] c; input [8:0] l; reg [16:0] p; begin
        p = c * l; lit = p[16] ? 8'd255 : p[15:8];          // (c x 256 / 256 = c: light 256 is exact)
    end endfunction
    always @(posedge clk) begin
        d_addr <= {(dr_on && g_lines) ? y[0] : yrow[0], m_col};   // (the engine's line mode: a line a half)
        lb_q   <= lb[d_addr];
        lb_q2  <= lb_q;
        lb_q3  <= lb_q2;
        gl1 <= g_cols ? g_light : 9'd256; gl2 <= gl1; gl3 <= gl2; gl4 <= gl3;
        {de1, hs1, vs1, x1, y1} <= {de, hs, vs, x, y};
        {de2, hs2, vs2, x2, y2} <= {de1, hs1, vs1, x1, y1};
        {de3, hs3, vs3, x3, y3} <= {de2, hs2, vs2, x2, y2};
        {de4, hs4, vs4, x4, y4} <= {de3, hs3, vs3, x3, y3};
        {de_o, hs_o, vs_o, x_o, y_o} <= {de4, hs4, vs4, x4, y4};
        {r, g, b} <= !de4 ? 24'h000000 : {lit(lb_q3[23:16], gl4), lit(lb_q3[15:8], gl4), lit(lb_q3[7:0], gl4)};
    end
endmodule

// Turbulence shift: |A sin(phase)| as an unscaled product (shift = p * 16 in Q16 cells, i.e. up to
// 127 * 255 / 4096 ~ 8 cells) and its sign. Quarter-wave sine table (64 entries, 0..127);
// combinational, no signed arithmetic (Gowin handles signed functions differently from Icarus).
module turb_sin (
    input  wire [15:0] ph,      // phase, 65536 = one turn
    input  wire [7:0]  amp,
    output wire [14:0] p,
    output wire        neg
);
    wire [5:0] i = ph[14] ? ~ph[13:8] : ph[13:8];
    // (a function on a continuous assignment, not always @*: Icarus evaluates it from time 0 even when
    // the phase never changes -- a constant phase left the table's output X in simulation)
    function [6:0] qsin; input [5:0] ii; begin
        case (ii)
            0: qsin = 7'd2; 1: qsin = 7'd5; 2: qsin = 7'd8; 3: qsin = 7'd11; 4: qsin = 7'd14; 5: qsin = 7'd17; 6: qsin = 7'd20; 7: qsin = 7'd23;
            8: qsin = 7'd26; 9: qsin = 7'd29; 10: qsin = 7'd32; 11: qsin = 7'd35; 12: qsin = 7'd38; 13: qsin = 7'd41; 14: qsin = 7'd44; 15: qsin = 7'd47;
            16: qsin = 7'd50; 17: qsin = 7'd53; 18: qsin = 7'd56; 19: qsin = 7'd58; 20: qsin = 7'd61; 21: qsin = 7'd64; 22: qsin = 7'd67; 23: qsin = 7'd69;
            24: qsin = 7'd72; 25: qsin = 7'd74; 26: qsin = 7'd77; 27: qsin = 7'd79; 28: qsin = 7'd82; 29: qsin = 7'd84; 30: qsin = 7'd86; 31: qsin = 7'd89;
            32: qsin = 7'd91; 33: qsin = 7'd93; 34: qsin = 7'd95; 35: qsin = 7'd97; 36: qsin = 7'd99; 37: qsin = 7'd101; 38: qsin = 7'd103; 39: qsin = 7'd105;
            40: qsin = 7'd106; 41: qsin = 7'd108; 42: qsin = 7'd110; 43: qsin = 7'd111; 44: qsin = 7'd113; 45: qsin = 7'd114; 46: qsin = 7'd115; 47: qsin = 7'd117;
            48: qsin = 7'd118; 49: qsin = 7'd119; 50: qsin = 7'd120; 51: qsin = 7'd121; 52: qsin = 7'd122; 53: qsin = 7'd123; 54: qsin = 7'd124; 55: qsin = 7'd124;
            56: qsin = 7'd125; 57: qsin = 7'd125; 58: qsin = 7'd126; 59: qsin = 7'd126; 60: qsin = 7'd127; 61: qsin = 7'd127; 62: qsin = 7'd127; 63: qsin = 7'd127;
            default: qsin = 7'd0;
        endcase
    end endfunction
    wire [6:0] m = qsin(i);
    assign p   = m * amp;
    assign neg = ph[15];
endmodule
