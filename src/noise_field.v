// Multi-scale noise field over the CA grid (GW x GH cells, 8 bits per cell).
//
// field(x, y) = saturate( sum over layers of weight * layer / 256 ), layers:
//   0..3  noise on lattices of 64, 32, 16 and 8 cells, each drifting in its own direction, so the
//         sum changes shape over time. Per layer (`gradient`): value noise (random value per
//         lattice point, smoothstep-blended: soft blobs) or gradient noise (random direction per
//         lattice point, one of 8: flowing ridges and valleys, no lattice-aligned plateaus).
//         Gradient noise is done per lattice column like value noise: each column keeps a slope
//         A and an offset B (both already blended in y), and a cell blends A_c fx + B_c with
//         A_c+1 (fx - 1) + B_c+1 in x.
//   4     white noise, new every frame
//   5     the picture: the previous composite frame, one value per 2 x 2-cell block (feedback.v),
//         so the picture can steer the automaton through everything the field drives
// It is generated a row at a time into a ring of 3 row buffers: while grid row s is on screen
// (its 2^CELL_LOG2 output lines) row s+2 is generated, so the CA (row s) and the compositor (row s+1)
// always read finished rows from buffers nobody is writing. Rows 0 and 1 are generated in
// vertical blanking; `rows_ready` counts the rows of the current frame that are done.
// The buffer for row r is r mod 3; reads have one clock of latency.
module noise_field #(
    parameter H_ACTIVE = 1920,
    parameter V_ACTIVE = 1080,
    parameter CELL_LOG2 = 2           // cells of 2^CELL_LOG2 pixels square (2: 4 x 4, HDMI; 1: 2 x 2, LCD)
) (
    input  wire        clk,
    input  wire        rst,
    input  wire [11:0] x,
    input  wire [11:0] y,
    input  wire        de,

    input  wire [39:0] weights,      // {w4 white, w3 8-cell, w2 16, w1 32, w0 64}
    input  wire [7:0]  drift,        // octave drift speed, 1/256 cell per frame
    input  wire [3:0]  gradient,     // per layer (bit 0 = 64 cells): gradient instead of value noise
    input  wire [7:0]  w_rd,         // weight of the picture layer
    output reg  [14:0] rd_addr = 15'd0,   // block (row / 2) * GW/2 + column / 2 of feedback's picture ...
    input  wire [7:0]  rd_q,              // ... one clock later
    input  wire [7:0]  pic_thr,      // bit 8 of each cell (port A only): the picture is brighter than this ...
    input  wire        pic_need,     // ... computed (the picture pass runs even at weight 0) while this is set
    input  wire        new_seed,     // pulse: pick a new random field

    input  wire [1:0]  ra_buf,       // read port A (CA)
    input  wire [8:0]  ra_addr,
    output wire [8:0]  ra_q,         // {picture > pic_thr, field}
    input  wire [1:0]  rb_buf,       // read port B (compositor)
    input  wire [8:0]  rb_addr,
    output wire [7:0]  rb_q,
    output reg  [8:0]  rows_ready = 9'd0
);
    // grid: cells of 2^CELL_LOG2 x 2^CELL_LOG2 pixels (4 x 4 at CELL_LOG2 2)
    localparam CELL = 1 << CELL_LOG2;
    localparam GWM = H_ACTIVE / CELL;
    localparam [9:0] GW = H_ACTIVE / CELL, GH = (V_ACTIVE + CELL - 1) / CELL;
    wire [11:0] y_c  = y >> CELL_LOG2;
    wire [8:0]  yrow = y_c[8:0];                                   // grid row of this line
    wire        ytop = (y[CELL_LOG2-1:0] == 0);                    // first line of a grid row

    // ------------------------------------------------------------------ row buffers
    reg [8:0] nb0 [0:511], nb1 [0:511], nb2 [0:511];    // {picture bright, field}
    reg [8:0] q0, q1, q2;
    reg [8:0] g_raddr;                 // generator's read address (accumulate)
    reg       g_we;
    reg [8:0] g_waddr = 9'h1FF;      // (write counter; -1 before a pass)
    reg [8:0] g_wdata;
    reg [1:0] g_buf;                   // buffer being generated
    wire [8:0] a0 = (g_buf == 2'd0) ? g_raddr : (ra_buf == 2'd0) ? ra_addr : rb_addr;
    wire [8:0] a1 = (g_buf == 2'd1) ? g_raddr : (ra_buf == 2'd1) ? ra_addr : rb_addr;
    wire [8:0] a2 = (g_buf == 2'd2) ? g_raddr : (ra_buf == 2'd2) ? ra_addr : rb_addr;
    always @(posedge clk) begin
        q0 <= nb0[a0]; q1 <= nb1[a1]; q2 <= nb2[a2];
        if (g_we) case (g_buf)
            2'd0: nb0[g_waddr] <= g_wdata;
            2'd1: nb1[g_waddr] <= g_wdata;
            default: nb2[g_waddr] <= g_wdata;
        endcase
    end
    reg [1:0] ra_buf_d, rb_buf_d;
    always @(posedge clk) begin ra_buf_d <= ra_buf; rb_buf_d <= rb_buf; end
    function [8:0] sel3; input [1:0] s; input [8:0] v0, v1, v2;
        sel3 = (s == 2'd0) ? v0 : (s == 2'd1) ? v1 : v2;
    endfunction
    assign ra_q = sel3(ra_buf_d, q0, q1, q2);
    wire [8:0] rb_q9 = sel3(rb_buf_d, q0, q1, q2);
    assign rb_q = rb_q9[7:0];
    wire [8:0] g_q9 = sel3(g_buf, q0, q1, q2);
    wire [7:0] g_q = g_q9[7:0];

    // ------------------------------------------------------------------ hash (3-stage pipeline)
    reg  [31:0] key, hs1, hs2;
    wire [31:0] h_a  = key + (key << 10);
    wire [31:0] h_b  = hs1 + (hs1 << 3);
    wire [31:0] h_c0 = hs2 + (hs2 << 15);
    wire [7:0]  hout = h_c0[31:24] ^ h_c0[15:8];
    always @(posedge clk) begin
        hs1 <= h_a ^ (h_a >> 6);
        hs2 <= h_b ^ (h_b >> 11);
    end

    // smoothstep fade: t^2 (3 - 2t), t in 0..255
    function [7:0] fade2; input [15:0] t2; input [7:0] t;
        reg [25:0] p; begin p = t2 * (10'd768 - {t, 1'b0}); fade2 = p[23:16] | {8{p[24]}}; end
    endfunction

    // gradient directions: (2,1), (1,2), (-1,2), (-2,1), (-2,-1), (-1,-2), (1,-2), (2,-1)
    // (13-bit two's complement, unsigned function results: Gowin synthesis mishandles signed functions)
    function [12:0] ggx; input [2:0] i;
        case (i) 0, 7: ggx = 13'h0002; 1, 6: ggx = 13'h0001; 2, 5: ggx = 13'h1FFF; default: ggx = 13'h1FFE; endcase
    endfunction
    function [12:0] ggy; input [2:0] i;
        case (i) 1, 2: ggy = 13'h0002; 0, 3: ggy = 13'h0001; 4, 7: ggy = 13'h1FFF; default: ggy = 13'h1FFE; endcase
    endfunction
    reg signed [12:0] ac, bc, an, bn;          // gradient columns: slope (x) and offset, Q8
    reg signed [12:0] gb0, gb1, gx0_r, gdt_r;
    reg signed [3:0]  gdx_r;

    // ------------------------------------------------------------------ frame state
    // (registered: the y comparisons stay off the generator's state-machine paths; one clock later)
    reg  ev_vbl = 1'b0, ev_slot = 1'b0, ev_off = 1'b0;
    always @(posedge clk) begin
        ev_vbl  <= (x == 0) && (y == V_ACTIVE);
        ev_slot <= de && (x == 0) && ytop;
        ev_off  <= (x == H_ACTIVE) && (y == V_ACTIVE - 1);
    end
    reg [7:0]  frame = 8'd0;
    reg [7:0]  seed = 8'h5A;
    // octave offsets (Q16.8 cells) in one small LUT RAM, {y, octave}: read by the generator at the start
    // of each octave pass, and advanced one per clock at the end of the last line (the generator waits those 8
    // clocks; its rows are long done)
    reg [23:0] off [0:7];
    integer oi;
    initial for (oi = 0; oi < 8; oi = oi + 1) off[oi] = 24'd0;
    reg [3:0]  ou = 4'd0;                 // 1..8: advancing offset ou - 1
    reg [8:0]  gen_limit = 9'd0;
    wire [8:0] gen_next = rows_ready;  // (the next row to generate is always rows_ready)
    reg [1:0]  gen_m3 = 2'd0;
    reg [15:0] rng = 16'hACE1;
    always @(posedge clk) rng <= {rng[14:0], rng[15] ^ rng[13] ^ rng[12] ^ rng[10]};

    // ------------------------------------------------------------------ generator
    localparam G_IDLE = 3'd0, G_SETUP = 3'd1, G_COL = 3'd2, G_RUN = 3'd3, G_DRAIN = 3'd4, G_NEXT = 3'd5;
    // (rows start 5 clocks after the frame event)
    reg [3:0]  vb_d = 4'd0;
    wire       ev_vbl4 = |vb_d;
    always @(posedge clk) vb_d <= {vb_d[2:0], ev_vbl};
    reg [2:0]  gs = G_IDLE;
    reg [2:0]  oct;                    // 0..3 lattice, 4 white, 5 picture
    reg [8:0]  grow;                   // row being generated
    reg [8:0]  gx;                     // cell
    reg [2:0]  step;
    reg [12:0] iy;
    reg        cur_ix0;                // the current column's index, bit 0 (cells step it by 0 or 1)
    reg [7:0]  fy, fade_fy, lc, ln, h0, h1;
    reg        col_dst;                // 0: Lc, 1: Ln
    reg        first_col;
    reg [7:0]  w;

    wire [7:0]  wsel = (oct == 3'd5) ? w_rd : weights[oct * 8 +: 8];
    // picture block of grid cell (gx, grow): 2 x 2 cells per block
    localparam [14:0] PW = GWM / 2;
    reg  [14:0] rd_rb = 15'd0;
    always @(posedge clk) rd_rb <= {7'd0, grow[8:1]} * PW;
    // lattice = 2^(6 - oct) cells
    wire [2:0]  oa = (ou != 4'd0) ? ou[2:0] - 3'd1 : {step == 3'd0, oct[1:0]};
    wire [23:0] ofs = off[oa];
    // per-frame steps (x, y): octave 0 (+d, +d/2), 1 (-3d/4, +d/2), 2 (+d/2, -d), 3 (-d, -d/4)
    wire [7:0]  odm = (oa == 3'd0 || oa == 3'd3 || oa == 3'd6) ? drift : (oa == 3'd1) ? (drift >> 1) + (drift >> 2) :
                      (oa == 3'd7) ? (drift >> 2) : (drift >> 1);
    wire        ods = (oa[1:0] == 2'd3) || (oa == 3'd1) || (oa == 3'd6);
    always @(posedge clk) if (ou != 4'd0) off[oa] <= ofs + {{16{ods}}, odm ^ {8{ods}}} + {23'd0, ods};
    // Q.8 position along the row (running sum); the row's own position in the lattice goes through it first
    reg  [23:0] Xr;
    wire [15:0] xr_a = (gs == G_SETUP) ? ofs[23:8] : Xr[23:8];
    wire [15:0] xr_n = xr_a + ((gs != G_SETUP) ? 16'd1 : (step == 3'd0) ? {7'd0, grow} : 16'd0);
    // lattice column and fraction: fixed bit slices per octave (no variable shifter). The running position has no
    // bit 24: the lattice repeats every 2^24 / 256 cells, exactly where the 24-bit offsets wrap -- with it, an
    // offset's wrap would move every lattice index by 2^10 .. 2^13 at once and redraw the whole octave in one frame
    // (a "reseed" with no cause, every ~15-40 min of drift)
    function [23:0] lat; input [23:0] p; input [1:0] o;
        case (o)
            2'd0: lat = {6'd0, p[23:14], p[13:6]};
            2'd1: lat = {5'd0, p[23:13], p[12:5]};
            2'd2: lat = {4'd0, p[23:12], p[11:4]};
            default: lat = {3'd0, p[23:11], p[10:3]};
        endcase
    endfunction
    // lattice index arithmetic wraps at the octave's width (2^10 .. 2^13) like the index itself, so the last
    // column/row before the wrap blends into column/row 0 and the wrap is seamless
    function [15:0] wix; input [15:0] v; input [1:0] o;
        case (o)
            2'd0: wix = {6'd0, v[9:0]};
            2'd1: wix = {5'd0, v[10:0]};
            2'd2: wix = {4'd0, v[11:0]};
            default: wix = {3'd0, v[12:0]};
        endcase
    endfunction
    wire [23:0] lx = lat(Xr, oct[1:0]);
    wire [15:0] ix = lx[23:8];
    wire [7:0]  fx = lx[7:0];
    // lattice point being hashed: the cell's column or the next, row iy or the next
    wire [15:0] kx = wix(ix + {15'd0, col_dst}, oct[1:0]);
    wire [15:0] ky = wix({3'd0, iy} + {15'd0, step[0]}, oct[1:0]);
    wire [7:0]  oseed = seed + {oct, 5'd0};

    // the column's two lattice points one after the other: h0 in step 4, h1 in step 5 (with fy - 1 for fy: Q8, so
    // only the bits above fy differ)
    wire [2:0]         gh   = step[0] ? h1[7:5] : h0[7:5];
    wire signed [12:0] g_x  = $signed(ggx(gh)), g_y = $signed(ggy(gh));
    wire signed [12:0] fyf_s = $signed({5'd0, fade_fy});
    wire signed [12:0] g_f  = $signed({{5{step[0]}}, fy});
    // the gradient components are tiny (|g| <= 2, |gx1 - gx0| <= 4): shifts and adds, no multipliers
    wire signed [12:0] g_ft = (g_y == 13'sd2 || g_y == -13'sd2) ? (g_f <<< 1) : g_f;
    wire signed [12:0] g_w  = (g_ft ^ {13{g_y[12]}}) + {12'd0, g_y[12]};                    // gy0 fy, gy1 (fy - 1)
    wire signed [12:0] gdx  = g_x - gx0_r;
    wire [2:0]         gdxa = gdx_r[3] ? -gdx_r[2:0] : gdx_r[2:0];                          // 0 .. 4
    wire signed [12:0] gdt  = (gdxa[2] ? (fyf_s <<< 2) : gdxa[1] ? (fyf_s <<< 1) : 13'sd0) + (gdxa[0] ? fyf_s : 13'sd0);
    // per-cell pipeline: I (issue) -> F1 -> F2 -> F3 -> F4 (write)
    reg        i_v, f1_v, f2_v, f3_v;
    reg [8:0]  i_x /* synthesis syn_srlstyle = "registers" */, f1_x /* synthesis syn_srlstyle = "registers" */;    // (a LUT RAM as a 2-clock delay costs more logic)
    reg [7:0]  i_fx, f1_fx, f2_fade, f3_v8, f3_acc;
    reg        f3_pic = 1'b0, f4_pic = 1'b0;
    reg [15:0] f1_t2;
    reg        i_white, i_first;
    reg        i_grad, f1_grad, f2_grad;
    reg        i_rd = 1'b0;
    reg  [7:0] rd_q2 = 8'd0;
    reg signed [12:0] f1_l, f1_r, f2_l, f2_r;
    wire signed [22:0] gl_p = ac * $signed({1'b0, i_fx});                  // A_c fx
    wire signed [22:0] gr_p = an * ($signed({1'b0, i_fx}) - 13'sd256);     // A_c+1 (fx - 1)
    wire signed [22:0] gd   = (f2_r - f2_l) * $signed({1'b0, f2_fade});
    wire signed [12:0] gn   = f2_l + (gd >>> 8);
    reg  signed [12:0] f3_gn;
    reg        f3_grad, f4_v;
    reg [7:0]  f4_v8, f4_acc;
    wire signed [13:0] gm   = 14'sd128 + ((f3_gn + (f3_gn <<< 1)) >>> 3);     // 128 + 3/8 n
    wire [7:0]  gv8  = gm[13] ? 8'd0 : (gm[12:8] != 5'd0) ? 8'd255 : gm[7:0];
    wire signed [17:0] dl = ($signed({10'd0, ln}) - $signed({10'd0, lc})) * $signed({10'd0, f2_fade});
    wire [15:0] wv = f4_v8 * w;
    wire [8:0]  sum = {1'b0, i_first ? 8'd0 : f4_acc} + {1'b0, wv[15:8]};

    always @(posedge clk) begin
        g_we <= 1'b0;
        i_v  <= 1'b0;

        // ---- frame bookkeeping ----
        if (new_seed) seed <= rng[7:0];
        if (ev_off) ou <= 4'd1;
        else if (ou != 4'd0) ou <= (ou == 4'd8) ? 4'd0 : ou + 1'b1;
        if (ev_vbl) begin
            frame <= frame + 1'b1;
            gen_limit <= 9'd2; gen_m3 <= 2'd0; rows_ready <= 9'd0;
        end else if (ev_slot) begin
            gen_limit <= yrow + 9'd3;
        end

        // ---- hash input ----
        key <= 32'd0;

        case (gs)
        G_IDLE: begin
            g_buf <= 2'd3;                                    // no buffer claimed
            if (!ev_vbl && !ev_vbl4 && gen_next < gen_limit && gen_next < GH) begin
                grow <= gen_next; g_buf <= gen_m3;
                oct <= 3'd0; first_col <= 1'b1; i_first <= 1'b1;
                gs <= G_SETUP; step <= 3'd0;
            end
        end
        G_SETUP: begin
            // vertical lattice position for this octave, or skip it when its weight is 0
            w <= wsel;
            if (wsel == 8'd0 && !(oct == 3'd5 && (i_first || pic_need))) begin   // (picture: also for bit 8)
                gs <= G_NEXT;                                 // (the last pass always runs: zero row)
            end else if (oct >= 3'd4) begin
                gx <= 9'd0; gs <= G_RUN;
            end else if (step <= 3'd1 && ou != 4'd0) begin
                // (the offsets are being advanced: a pass running late into vblank waits)
            end else begin
                step <= step + 1'b1;
                case (step)
                    3'd0: begin gx <= 9'd0; Xr <= {xr_n, ofs[7:0]}; end                  // the row's position
                    3'd1: begin iy <= ix[12:0]; fy <= fx; i_fx <= fx; Xr <= {xr_n, ofs[7:0]}; end   // (fade(fy) via F1/F2); the first cell's
                    3'd2: ;
                    3'd3: ;
                    default: begin
                        fade_fy <= f2_fade;
                        col_dst <= 1'b0; gs <= G_COL; step <= 3'd0;
                    end
                endcase
            end
        end
        G_COL: begin
            // L(kx) = lerp(hash(kx, iy), hash(kx, iy + 1), fade(fy)), kx = ix, or ix + 1 (col_dst)
            step <= step + 1'b1;
            case (step)
                // key -> hs1 -> hs2 -> hout: a key set in step k is hashed by step k + 3
                3'd0, 3'd1: key <= {kx, ky} ^ {oseed, oseed, oseed, oseed};
                3'd2: begin lc <= ln; ac <= an; bc <= bn; end   // (shift on every visit)
                3'd3: h0 <= hout;
                3'd4: begin h1 <= hout; gx0_r <= g_x; gb0 <= g_w; end
                3'd5: begin : lerpy
                    reg signed [17:0] p;
                    reg [7:0] l;
                    p = ($signed({10'd0, h1}) - $signed({10'd0, h0})) * $signed({10'd0, fade_fy});
                    l = h0 + p[15:8];
                    // gradient: A = lerp(gx0, gx1) * 256, B = lerp(gy0 fy, gy1 (fy - 1)), finished next step
                    gdx_r <= gdx[3:0];
                    gb1 <= g_w;
                    ln <= l;
                end
                3'd6: begin                                   // gradient: (gx1 - gx0) fade
                    gdt_r <= gdt ^ {13{gdx_r[3]}};             // (negative: + 1 in the next step)
                end
                default: begin : lerpb
                    reg signed [22:0] pb;
                    reg signed [12:0] gb;
                    pb = (gb1 - gb0) * fyf_s;
                    gb = gb0 + (pb >>> 8);
                    bn <= gb; an <= (gx0_r <<< 8) + gdt_r + $signed({12'd0, gdx_r[3]});
                    if (!col_dst) begin                       // pass start: now L(ix + 1)
                        col_dst <= 1'b1; step <= 3'd0;
                    end else begin
                        cur_ix0 <= ix[0]; gs <= G_RUN;
                    end
                end
            endcase
        end
        G_RUN: begin
            if (oct == 3'd5) begin
                // the picture (arrives with the same timing as the hash)
                rd_addr <= rd_rb + {7'd0, gx[8:1]};
                i_v <= 1'b1; i_x <= gx; i_white <= 1'b0; i_rd <= 1'b1; i_grad <= 1'b0;
                gx <= gx + 1'b1;
                if (gx == GW - 1) gs <= G_DRAIN;
            end else if (oct == 3'd4) begin
                // white noise: hash of (cell, row, frame)
                key <= {7'd0, gx, 7'd0, grow} ^ {frame, seed, frame, 8'hC3};
                i_v <= 1'b1; i_x <= gx; i_white <= 1'b1; i_rd <= 1'b0; i_grad <= 1'b0;
                gx <= gx + 1'b1;
                if (gx == GW - 1) gs <= G_DRAIN;
            end else if (ix[0] != cur_ix0) begin
                // crossed into the next lattice column: shift and fetch L(ix + 1)
                col_dst <= 1'b1; gs <= G_COL; step <= 3'd0;
            end else begin
                i_v <= 1'b1; i_x <= gx; i_fx <= fx; i_white <= 1'b0; i_rd <= 1'b0;
                i_grad <= gradient[oct[1:0]];
                gx <= gx + 1'b1; Xr[23:8] <= xr_n;
                if (gx == GW - 1) gs <= G_DRAIN;
            end
        end
        G_DRAIN: begin
            if (!i_v && !f1_v && !f2_v && !f3_v && !f4_v) gs <= G_NEXT;
        end
        default: begin   // G_NEXT
            i_first <= i_first && (w == 8'd0 || wsel == 8'd0);
            g_waddr <= 9'h1FF;                                // (next pass writes from 0)
            if (oct == 3'd5) begin
                rows_ready <= gen_next + 1'b1;
                gen_m3 <= (gen_m3 == 2'd2) ? 2'd0 : gen_m3 + 1'b1;
                gs <= G_IDLE;
            end else begin
                oct <= oct + 1'b1; step <= 3'd0; gs <= G_SETUP;
            end
        end
        endcase

        // ---- per-cell pipeline ----
        g_raddr <= f1_x;                                                      // accumulate read
        f1_v <= i_v; f1_x <= i_x; f1_fx <= i_fx;
        f1_t2 <= i_fx * i_fx;
        f1_grad <= i_grad; f1_l <= bc + (gl_p >>> 8); f1_r <= bn + (gr_p >>> 8);
        f2_v <= f1_v;
        f2_fade <= fade2(f1_t2, f1_fx);
        f2_grad <= f1_grad; f2_l <= f1_l; f2_r <= f1_r;
        f3_v <= f2_v;
        rd_q2 <= rd_q;                                                       // (lines up with the hash)
        f3_v8 <= i_white ? hout : i_rd ? rd_q2 : lc + dl[15:8];
        f3_gn <= gn; f3_grad <= f2_grad;
        f3_pic <= i_rd && rd_q2 > pic_thr;                                   // (bit 8: picture pass only)
        // stage F4: gradient noise to 8 bits; accumulator read of this cell (address set at F2)
        f4_v <= f3_v;
        f4_v8  <= f3_grad ? gv8 : f3_v8; f4_pic <= f3_pic;
        f4_acc <= g_q;
        if (f4_v) begin
            g_we <= 1'b1; g_waddr <= g_waddr + 1'b1;
            g_wdata <= {f4_pic, sum[8] ? 8'hFF : sum[7:0]};
        end

        if (rst) begin gs <= G_IDLE; rows_ready <= 9'd0; gen_limit <= 9'd0; end
    end
endmodule
