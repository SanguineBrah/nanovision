// Display geometry engine (wiki: Geometry-Engine): the programmable processor (gp.v) and the fixed
// hardware around it, which draw the display from the stored frames:
//
//   events    FRAME (vertical blanking), ROW (prepare grid row T: during row T - 1; row 0 right after
//             FRAME, so a whole frame sees one frame state), LINE (prepare line y: as line y - 1 starts)
//   rows      after the ROW program ends (ROW: every line), the next line (line mode: vertical motion line-precise;
//             row mode, FETCH bit 2: once a grid row, a longer window for slanted walks) is fetched from the last
//             stored frame along a line through it: cell k of the row shows stored cell (u0 + k du,
//             v0 + k dv), wrapped round the torus (+ each word's deposited light, as the compositor adds
//             it). du = 1, dv = 0 is a plain source row; anything else rotates / skews / zooms (at cell
//             resolution). The repeat is mirrored (seamless) unless the row program asks for plain copies. Rows on / off (control bit 1), switched between rows.
//   columns   per pixel: u <- start; u += du; du += ddu, wrapped over the period (repeat) or twice it
//             and folded (mirrored repeat), + shift, bounced at the screen's edges -> the column shown;
//             at the column list's entries (below: u, du, ddu and the light reloaded at chosen pixels) the
//             spacing can change abruptly (a vertical lens, rod, panels). A reloaded u must lie within the
//             wrap range (only one correction a pixel).
//   light     per pixel: s <- s0; s += ds; ds += dds -> a brightness multiplier (256 = 1)
//
// Columns and light run while the processor runs (control bit 0); the line's outputs are taken in
// horizontal blanking (XL: H_ACTIVE + 16, or H_TOTAL - 264 if later), so a LINE program has ~1 900 clocks (~3 650 on the LCD). The column / light value for
// pixel p is presented while x = p (in step with the display path's x).
//
// The brain's write port: GP_ADDR (register 63) sets the address, GP_DATA_LO (81) holds the low half,
// a write to GP_DATA_HI (82) writes {82, 81} and steps the address -- a program loads at two writes a word.
// No signed arithmetic (Gowin synthesis and simulation can disagree on it): two's complement by hand.
`default_nettype none
module geng #(
    parameter GW = 480,
    parameter GH = 270,
    parameter CELL_LOG2 = 2,      // cells of 2^CELL_LOG2 pixels: a grid row is that many lines
    parameter H_ACTIVE = 1920,
    parameter V_ACTIVE = 1080,
    parameter H_TOTAL = 2200,
    parameter V_TOTAL = 1125
) (
    input  wire        clk,
    input  wire [11:0] x,
    input  wire [11:0] y,
    input  wire        frame,            // once a frame, in vertical blanking (after the last active line)
    input  wire        use_fb,           // the stored frames are being written (else: rows off)
    input  wire        safe,
    input  wire [20:0] base,             // the stored frame to read
    // the brain (control registers)
    input  wire        reg_wr,
    input  wire [7:0]  reg_addr,
    input  wire [15:0] reg_data,
    // SDRAM (below the CA and the compositor, above the deposit engines: top.v)
    output reg         req = 1'b0,
    output reg  [20:0] addr = 21'd0,
    input  wire        ready,
    input  wire        rvalid,
    input  wire [31:0] rdata,
    // the display line buffer: {row parity, cell}
    output reg         lb_we = 1'b0,
    output reg  [9:0]  lb_wa = 10'd0,
    output reg  [23:0] lb_wd = 24'd0,
    output reg         rows_on = 1'b0,   // the engine writes the line buffer this frame (not the compositor)
    output reg         lines = 1'b1,     // ... a line a half (line mode; else a grid row a half: row mode)
    // the display path
    output reg         cols_on = 1'b0,   // col / light are in force
    output reg  [10:0] col = 11'd0,      // the column (pixel) to show at pixel x
    output reg  [8:0]  light = 9'd256,   // its brightness, 256 = 1
    output reg  [7:0]  miss = 8'd0,      // rows cut short last frame (saturating)
    output reg  [3:0]  cut_y = 4'd0,     // where the last cut was: its line / 128 (diagnostics)
    output wire [15:0] icount
);
    localparam [8:0] GH1 = GH - 1;
    // the line's outputs are taken (1936 at 1080p; the LCD's 800 px in its 3960-clock line take them at 3696, so its
    // programs get ~3 650 clocks -- composition spread over the whole frame: the stepping past the
    // active pixels just runs on unseen)
    localparam [11:0] XL = (H_ACTIVE + 16 > H_TOTAL - 264) ? H_ACTIVE + 16 : H_TOTAL - 264;
    localparam [11:0] XS = H_TOTAL - 3;            // stepping starts (3 stages: pixel 0 out at x = 0)

    // ---------------------------------------------------------------- the brain's port
    reg  [10:0] wa = 11'd0;
    reg  [15:0] wlo = 16'd0;
    reg         w_en = 1'b0;
    reg  [10:0] w_addr = 11'd0;
    reg  [31:0] w_data = 32'd0;
    reg         c_run = 1'b0, c_rows = 1'b0;
    always @(posedge clk) begin
        w_en <= 1'b0;
        if (reg_wr) begin
            if (reg_addr == 8'd63) wa <= reg_data[10:0];
            if (reg_addr == 8'd81) wlo <= reg_data;
            if (reg_addr == 8'd82) begin
                w_en <= 1'b1; w_addr <= wa; w_data <= {reg_data, wlo}; wa <= wa + 1'b1;
            end
        end
        if (w_en && w_addr == 11'd1059) begin c_run <= w_data[0]; c_rows <= w_data[1]; end
    end

    // ---------------------------------------------------------------- events
    reg  [15:0] fcnt = 16'd0;
    reg  [8:0]  t_row = 9'd0;                      // the row being prepared
    reg  [11:0] t_y = 12'd0;                       // the line being prepared
    reg         e_f = 1'b0, e_r = 1'b0, e_l = 1'b0;
    localparam CELL = 1 << CELL_LOG2;
    wire [11:0] y_c = y >> CELL_LOG2;
    wire [8:0]  yrow = y_c[8:0];
    always @(posedge clk) begin
        e_f <= frame;
        e_r <= 1'b0; e_l <= 1'b0;
        if (frame) fcnt <= fcnt + 1'b1;
        if (x == 12'd0) begin
            // ROW: every line (prepare line y + 1; line 0 right after FRAME). At 4 x 4 cells IN ROW gives (y + 3) / 4: in row mode the
            // fetch for grid row T runs from line 4T - 3's event (the start of row T - 1), with row 0 at line 0's
            if (y == V_ACTIVE + 3) begin e_r <= 1'b1; t_y <= 12'd0; t_row <= 9'd0; end
            else if (y + 1'b1 < V_ACTIVE) begin e_r <= 1'b1; t_row <= (y + CELL) >> CELL_LOG2; end
            if (y + 1'b1 < V_ACTIVE) begin e_l <= 1'b1; t_y <= y + 1'b1; end
            else if (y == V_TOTAL - 1) begin e_l <= 1'b1; t_y <= 12'd0; end
        end
    end

    // ---------------------------------------------------------------- the processor
    wire [23:0] o_start, o_du, o_ddu, o_period, o_fold, o_s, o_shift, o_s0, o_ds, o_dds, o_v0, o_u0, o_duc, o_dvc, o_fetch, o_cw, o_ch, o_cx, o_cy;
    wire        cl_we, cl_bank, fl_bank;
    // 2 x 2 cells: a line-mode program fetches once a grid row too (row mode's lines and window) --
    // fetching each row twice, its walks would starve the line fetch under the brain's SDRAM load (streaks on the
    // right); its ROW events see Y + 1 (line 0 as 0): a fetch line (2T - 1) the row's first line, 2T, so its own
    // row is T; the other (2T) the row's second, 2T + 1 -- the parity a line-mode program may split its work by
    // stays (ball: the fetch list on even lines, its light on the column list on odd ones)
    wire        rm = o_fetch[2] || CELL_LOG2 == 1;
    wire [11:0] r_y = (CELL_LOG2 == 1 && !o_fetch[2] && t_y != 12'd0) ? t_y + 1'b1 : t_y;
    wire [7:0]  fl_n;
    wire [8:0]  cl_wa;
    wire [23:0] cl_wd;
    wire [7:0]  cl_n;
    wire        g_busy, d_f, d_r, d_l;
    // (inputs 4..7 -- BEATPH, BEAT, LEVEL, BARS -- are tied to 0: music reaches the programs through their
    //  parameters P8..P13, which the brain writes)
    gp u_gp (.clk(clk), .rst(1'b0), .ev_frame(e_f), .ev_row(e_r), .ev_line(e_l),
             .in_y(t_y), .in_ry(r_y), .in_row(t_row), .in_frame(fcnt), .in_beatph(8'd0), .in_beat(1'b0), .in_level(8'd0), .in_bars(8'd0),
             .in_width(H_ACTIVE[11:0]), .in_height(GH[8:0]), .in_picw(GW[9:0]), .in_safe(safe),
             .wr_en(w_en), .wr_addr(w_addr), .wr_data(w_data),
             .o_start(o_start), .o_du(o_du), .o_ddu(o_ddu), .o_period(o_period), .o_fold(o_fold), .o_s(o_s), .o_shift(o_shift),
             .o_s0(o_s0), .o_ds(o_ds), .o_dds(o_dds), .o_srow(o_v0), .o_u0(o_u0), .o_duc(o_duc), .o_dvc(o_dvc), .o_fetch(o_fetch), .o_cw(o_cw), .o_ch(o_ch), .o_cx(o_cx), .o_cy(o_cy),
             .cl_we(cl_we), .cl_wa(cl_wa), .cl_wd(cl_wd), .cl_n(cl_n), .cl_bank(cl_bank), .fl_n(fl_n), .fl_bank(fl_bank),
             .busy(g_busy), .done_f(d_f), .done_r(d_r), .done_l(d_l), .icount(icount));

    // ---- the column list: the line's list of segments, each a header {flags, x} and
    // the fields its flags name, in order: U (px x 256), D (x 65536), DD (x 2^24), S (light, 256 = 1), DS, DDS.
    // At pixel x the named ones are reloaded; the rest run on (u steps with the old du, du with the old ddu ...):
    // a breakpoint, a knot, a light change, all one kind. x increasing, >= 2 (or 0, first: in force from the line's
    // first pixel -- a shape cut by the left edge); each entry parsed before its pixel
    // (read ahead through a FIFO: fields + 3 px after the one before -- tools/check_gp_progs.py checks).
    // The list memory: one BSRAM, written by the processor (OUT CL), read here only. 0 .. 255 the column lists'
    // two banks; 256 .. 511 the fetch lists' two banks.
    reg  [23:0] lram [0:511];
    reg  [8:0]  lr_a = 9'd0;
    reg  [23:0] lq = 24'd0;
    always @(posedge clk) begin
        if (cl_we) lram[cl_wa] <= cl_wd;
        lq <= lram[lr_a];
    end
    reg  [11:0] pcnt = 12'd2;                                       // the pixel the stepper is on, + 2
    reg         cb = 1'b0;                                          // the line's bank
    reg         rd_p = 1'b0, rd_v = 1'b0;                           // a word asked for (lr_a set) / arrived (lq)
    reg         need_h = 1'b1;                                      // the next word is a header
    reg  [6:0]  efl = 7'd0;
    reg  [5:0]  erem = 6'd0;                            // the entry's flags, the fields still to come
    reg  [23:0] fq [0:3];                                           // the words read ahead (a FIFO of 4)
    integer fi;
    initial for (fi = 0; fi < 4; fi = fi + 1) fq[fi] = 24'd0;
    reg  [1:0]  fh = 2'd0, ft = 2'd0;
    reg  [2:0]  fc = 3'd0;
    reg  [11:0] ex = 12'd0;
    reg         efull = 1'b0;                                       // the next entry is ready
    reg  [23:0] eu = 24'd0, ed = 24'd0, edd = 24'd0, es = 24'd0, eds = 24'd0, edds = 24'd0;
    reg         seg_now = 1'b0;                                     // (the next pixel is the entry's: registered)
    wire [5:0]  elow = erem & (~erem + 1'b1);                       // the field this word fills (the lowest still to come)
    wire [23:0] fw   = fq[fh];   // the FIFO's head
    wire [5:0]  hfl  = fw[17:12];                                   // (a header's fields; fw [18]: the light back to the line's)
    wire        f_pop  = (fc != 3'd0) && !efull;
    wire [2:0]  f_room = fc + {2'd0, rd_p} + {2'd0, rd_v};          // (taken or on its way)
    reg         ph_load = 1'b0, ph_step = 1'b0;
    reg  [7:0]  cn = 8'd0, crp = 8'd0;                              // the line's list: its length, the next word to read
    // the list memory's read port: the column reader whenever it wants (its pixel timing), else the fetch's
    wire        c_iss = !ph_load && crp < cn && f_room < 3'd4;
    // ---- the fetch list: the ROW program's list for its fetch, as the column list's
    // entries (header {flags [17:12], x [11:0]: the cell}) with the fields U V (cells / rows x 256), DU DV (x 65536
    // a cell), DDU DDV (x 2^24 a cell^2): at cell x the named ones are reloaded, the rest run on. x increasing,
    // >= 1; a reloaded (u, v) within the wrap range. The fetch waits for an entry it can't yet see (no timing rule).
    reg         fbk = 1'b0;
    reg  [7:0]  fn = 8'd0, frp = 8'd0;
    reg         fr_p = 1'b0, fr_v = 1'b0, f_nh = 1'b1, ffull = 1'b0;
    reg  [5:0]  ffl = 6'd0, frem = 6'd0;
    reg  [11:0] fex = 12'd0;
    reg  [23:0] fe_u = 24'd0, fe_v = 24'd0, fe_du = 24'd0, fe_dv = 24'd0, fe_ddu = 24'd0, fe_ddv = 24'd0;
    wire [5:0]  flow = frem & (~frem + 1'b1);
    wire        f_start;                                             // (a fetch starts: below)
    wire        f_go = !c_iss && !ffull && frp < fn && !fr_p && !fr_v;     // (a read: one at a time)
    wire        f_unk = !ffull && (frp < fn || fr_p || fr_v || !f_nh);    // (the next entry not yet known)
    // ---------------------------------------------------------------- rows
    // (u, v: 16 fraction bits, kept in [0, GW) x [0, GH) by one add / subtract a step: |du| < GW, |dv| < GH)
    // the repeat: plain (the torus, period GW x GH) or mirrored (period 2 GW / 2 GH, folded back: no seams where
    // the picture's edges meet) per axis, as the row program asks (FETCH)
    // A chamber (CW x CH cells at CX, CY; 0: the whole picture) is repeated instead of the whole picture: a
    // small one mirrored is a kaleidoscope's tube (the program keeps CX + CW <= GW, CY + CH <= GH)
    reg  [31:0] RU = 2 * GW * 65536, RV = 2 * GH * 65536;
    reg         f_mu = 1'b1, f_mv = 1'b1;
    reg  [9:0]  pu = GW, pv = GH;                                   // the chamber
    reg  [8:0]  ox = 9'd0, oy = 9'd0;
    wire [9:0]  cwn = (o_cw[23:9] != 0 || o_cw[8:0] == 0 || o_cw[8:0] > GW) ? GW : {1'b0, o_cw[8:0]};
    wire [9:0]  chn = (o_ch[23:9] != 0 || o_ch[8:0] == 0 || o_ch[8:0] > GH) ? GH : {1'b0, o_ch[8:0]};
    reg  [8:0]  f_t = 9'd0;
    reg  [9:0]  f_ret = 10'd0;
    reg         f_act = 1'b0, f_pre = 1'b0;
    reg  [5:0]  f_pc = 6'd0;                                         // pre-wrap clocks
    reg  [20:0] f_base = 21'd0;
    reg  [31:0] nu = 32'd0, nv = 32'd0;                             // the queued cell's (u, v), wrapped
    reg  [39:0] fdu = 40'd0, fdv = 40'd0;                           // the steps (24 fraction bits)
    reg  [31:0] fddu = 32'd0, fddv = 32'd0;                         // their steps (x 2^24); while the start is
                                                                    //  wrapped: the first cell's step (fdu, fdv: 0)
    reg  [9:0]  kn = 10'd1;                                          // the cell after the queued one (none queued: after the last
                                                                    //  asked for): the next to compute
    reg         qv = 1'b0;                                           // (queued)
    reg         f_prime = 1'b0;
    reg  [7:0]  f_mc = 8'd0;
    reg         p_v = 1'b0;
    reg  [31:0] p_d = 32'd0;
    reg  [9:0]  p_a = 10'd0;
    // (u, v) + their steps, wrapped, from registers only: the bus's ready just takes it (timing: ready -> the
    // adders would miss 74.25 MHz)
    // (one add / subtract corrects either way: + the range below 0, else - the range, taken unless that is below 0;
    //  the range is whole cells, so only the upper halves)
    wire [31:0] u_a = nu + fdu[39:8];
    wire [31:0] v_a = nv + fdv[39:8];
    wire [15:0] u_r = u_a[31] ? u_a[31:16] + RU[31:16] : u_a[31:16] - RU[31:16];
    wire [15:0] v_r = v_a[31] ? v_a[31:16] + RV[31:16] : v_a[31:16] - RV[31:16];
    wire [31:0] u_n = {(u_a[31] || !u_r[15]) ? u_r : u_a[31:16], u_a[15:0]};
    wire [31:0] v_n = {(v_a[31] || !v_r[15]) ? v_r : v_a[31:16], v_a[15:0]};
    wire [39:0] fdu_s = fdu + {{8{fddu[31]}}, fddu}, fdv_s = fdv + {{8{fddv[31]}}, fddv};
    wire [9:0]  iu = nu[25:16], iv = nv[25:16];
    wire [9:0]  fu = (f_mu && iu >= pu) ? {pu, 1'b0} - 10'd1 - iu : iu;   // (folded back: mirrored)
    wire [9:0]  fvv = (f_mv && iv >= pv) ? {pv, 1'b0} - 10'd1 - iv : iv;
    wire [8:0]  cu = fu[8:0] + ox, cv = fvv[8:0] + oy;                    // (+ the chamber's corner)
    assign      f_start = d_r && rows_on && !e_r && (!rm || (t_y & (CELL - 1)) == 1 || t_y == 12'd0);
    wire        f_hit = ffull && fex == {2'd0, kn};                      // (the next cell has an entry)
    wire [31:0] u_nx = (f_hit && ffl[0]) ? {fe_u, 8'd0} : u_n;
    wire [31:0] v_nx = (f_hit && ffl[1]) ? {fe_v, 8'd0} : v_n;
    wire        f_take = qv && (req ? ready : f_act);                    // (the queued cell asked for)
    wire        f_adv = f_act && !f_unk && kn != GW && (!qv || f_take);
    function [7:0] sat8; input [7:0] a, b; reg [8:0] t; begin t = a + b; sat8 = t[8] ? 8'hFF : t[7:0]; end endfunction
    always @(posedge clk) begin
        if (frame) begin miss <= f_mc; f_mc <= 8'd0; end
        p_v <= rvalid && f_act;
        if (rvalid && f_act) begin p_d <= rdata; p_a <= {f_t[0], f_ret[8:0]}; f_ret <= f_ret + 1'b1; end
        lb_we <= p_v;
        if (p_v) begin
            lb_wa <= p_a;
            lb_wd <= {sat8(p_d[23:16], p_d[31:24]), sat8(p_d[15:8], p_d[31:24]), sat8(p_d[7:0], p_d[31:24])};
        end
        if (e_r) rows_on <= c_run && c_rows && use_fb;
        if (e_r && !(c_run && c_rows && use_fb)) begin              // (switched between rows: a stopped engine, e.g. while a
            f_act <= 1'b0; f_pre <= 1'b0; f_prime <= 1'b0; req <= 1'b0;   //  program loads, hands the rows back to the compositor
                                                                    //  within a row. Else a running fetch goes on: it must
                                                                    //  not miss a clock in which its request is taken)
        end else if (f_start) begin
            // the ROW program ended and asks for a fetch: line mode every line (the line buffer's half by the line's
            // parity), row mode (FETCH bit 2) once a grid row (by the row's); the one before is cut if unfinished
            if (f_act && f_ret != GW) begin f_mc <= (f_mc == 8'hFF) ? f_mc : f_mc + 1'b1; cut_y <= t_y[10:7]; end
            f_act <= 1'b0; req <= 1'b0; f_prime <= 1'b0;
            lines <= !rm;
            f_t <= {8'd0, rm ? t_row[0] : t_y[0]}; f_base <= base;
            f_mu <= o_fetch[0]; f_mv <= o_fetch[1];
            pu <= cwn; pv <= chn;
            ox <= (cwn == GW) ? 9'd0 : o_cx[8:0]; oy <= (chn == GH) ? 9'd0 : o_cy[8:0];
            RU <= {o_fetch[0] ? {cwn, 1'b0} : {1'b0, cwn}, 16'd0} ; RV <= {o_fetch[1] ? {chn, 1'b0} : {1'b0, chn}, 16'd0};
            nv <= {o_v0[23:0], 8'd0}; nu <= {o_u0[23:0], 8'd0};             // (x 256 -> 16 fraction bits)
            fdu <= 40'd0; fdv <= 40'd0; fddu <= {o_duc, 8'd0}; fddv <= {o_dvc, 8'd0};
            fbk <= fl_bank; fn <= fl_n; frp <= 8'd0; f_nh <= 1'b1; ffull <= 1'b0; frem <= 6'd0;
            kn <= 10'd1; qv <= 1'b1;
            f_pre <= 1'b1; f_pc <= 6'd63;
        end else if (f_pre) begin                                        // wrap the start into range (64 clocks)
            nu <= u_n; nv <= v_n; f_pc <= f_pc - 1'b1;
            if (f_pc == 6'd0) begin f_pre <= 1'b0; f_prime <= 1'b1; end
        end else if (f_prime) begin                                      // the first cell (cell 0, queued)
            f_prime <= 1'b0; f_act <= 1'b1;
            fdu <= fdu_s; fdv <= fdv_s; fddu <= 32'd0; fddv <= 32'd0;     // (0 + the first step)
            f_ret <= 10'd0;
            req <= 1'b1; addr <= f_base | {3'd0, cv, cu}; qv <= 1'b0;
        end else begin
            // the queue: (nu, nv) is cell kn - 1's, asked for in turn; the next computed (stepped, or an entry's) as
            // soon as the list says whether it has one (else the fetch waits: req drops, then rises again)
            if (f_take) begin req <= 1'b1; addr <= f_base | {3'd0, cv, cu}; end
            else if (ready) req <= 1'b0;                                 // (the cell asked for is taken, none queued)
            if (f_adv) begin
                nu <= u_nx; nv <= v_nx; kn <= kn + 1'b1; qv <= 1'b1;
                fdu <= (f_hit && ffl[2]) ? {{8{fe_du[23]}}, fe_du, 8'd0} : fdu_s;
                fdv <= (f_hit && ffl[3]) ? {{8{fe_dv[23]}}, fe_dv, 8'd0} : fdv_s;
                if (f_hit && ffl[4]) fddu <= {{8{fe_ddu[23]}}, fe_ddu};
                if (f_hit && ffl[5]) fddv <= {{8{fe_ddv[23]}}, fe_ddv};
            end else if (f_take) qv <= 1'b0;
        end
        // the fetch list's reader: a word at a time through the read port's free clocks (lr_a: the columns' block)
        if (!f_start) begin
            fr_p <= f_go; fr_v <= fr_p;
            if (f_go) frp <= frp + 1'b1;
            if (f_adv && f_hit) ffull <= 1'b0;
            else if (fr_v) begin
                if (f_nh) begin
                    ffl <= lq[17:12]; frem <= lq[17:12]; fex <= lq[11:0]; f_nh <= 1'b0;
                    if (lq[17:12] == 6'd0) begin ffull <= 1'b1; f_nh <= 1'b1; end
                end else begin
                    if (flow[0]) fe_u <= lq;
                    if (flow[1]) fe_v <= lq;
                    if (flow[2]) fe_du <= lq;
                    if (flow[3]) fe_dv <= lq;
                    if (flow[4]) fe_ddu <= lq;
                    if (flow[5]) fe_ddv <= lq;
                    frem <= frem & ~flow;
                    if ((frem & ~flow) == 6'd0) begin ffull <= 1'b1; f_nh <= 1'b1; end
                end
            end
        end else begin fr_p <= 1'b0; fr_v <= 1'b0; end
        if (f_act && f_ret == GW && !p_v) f_act <= 1'b0;
    end

    // ---------------------------------------------------------------- columns and light
    // (16 fraction bits on u and s, 24 on their steps)
    reg  [31:0] w = 32'd0, dacc = 32'd0, ddu = 32'd0, rr = 32'd0;   // u (wrapped), du, ddu, the wrap range
    reg  [11:0] pp = 12'd0;                                          // the period
    reg         fmir = 1'b0;                                         // mirrored repeat
    reg  [15:0] shf = 16'd0;
    reg  [31:0] sa = 32'd0, dsa = 32'd0, dds = 32'd0;
    reg  [31:0] oa = 32'd0, doa = 32'd0, ddo = 32'd0;           // the segments' light (in force while ov)
    reg         ov = 1'b0;
    wire [31:0] lsel = ov ? oa : sa;
    wire [31:0] d_u = ph_step ? {{8{dacc[31]}}, dacc[31:8]} : 32'd0;
    wire [31:0] w_a = w + d_u;
    wire [15:0] w_r = w_a[31] ? w_a[31:16] + rr[31:16] : w_a[31:16] - rr[31:16];   // (as u_r; no wrap: rr 0)
    wire [31:0] w_n = {(w_a[31] || !w_r[15]) ? w_r : w_a[31:16], w_a[15:0]};
    // per pixel: the fold, the shift, the bounce
    reg  [15:0] c1 = 16'd0, c2 = 16'd0;
    reg  [8:0]  l1 = 9'd256, l2 = 9'd256;
    wire [15:0] wi = w[31:16];
    wire [15:0] c2b = c2[15] ? 16'hFFFF - c2 : (c2 >= H_ACTIVE) ? (2 * H_ACTIVE - 1) - c2 : c2;   // (-1 - c2: ~c2)
    always @(posedge clk) begin
        ph_load <= (x == XL - 1);
        if (x == XS - 1) ph_step <= 1'b1;
        else if (x == XL - 1) ph_step <= 1'b0;
        if (c_iss) lr_a <= {1'b0, cb, crp[6:0]};                     // (the read port: the columns first)
        else if (f_go) lr_a <= {1'b1, fbk, frp[6:0]};
        if (ph_load) begin                                           // the line's outputs
            cols_on <= c_run;
            w    <= {o_start[23:0], 8'd0};                           // (px x 256 -> 16 fraction bits)
            dacc <= {o_du[23:0], 8'd0};
            ddu  <= {{8{o_ddu[23]}}, o_ddu};
            pp   <= o_period[11:0];
            fmir <= (o_fold[1:0] == 2'd2);
            rr   <= (o_fold[1:0] == 2'd0 || o_period[11:0] == 12'd0) ? 32'd0 :
                    (o_fold[1:0] == 2'd2) ? {3'd0, o_period[11:0], 1'b0, 16'd0} : {4'd0, o_period[11:0], 16'd0};
            shf  <= o_shift[23:8];
            sa   <= {o_s0[15:0], 16'd0};
            oa <= 32'd0; doa <= 32'd0; ddo <= 32'd0; ov <= 1'b0;
            dsa  <= {o_ds[23:0], 8'd0};
            dds  <= {{8{o_dds[23]}}, o_dds};
            pcnt <= 12'd2;
            cb <= cl_bank; cn <= c_run ? cl_n : 8'd0; crp <= 8'd0;   // (the list: read from the top)
            rd_p <= 1'b0; rd_v <= 1'b0; need_h <= 1'b1; erem <= 6'd0; efull <= 1'b0; seg_now <= 1'b0;
            fh <= 2'd0; ft <= 2'd0; fc <= 3'd0;
        end else begin
            if (ph_step) pcnt <= pcnt + 1'b1;
            // the list reader: a word a clock into a FIFO of 4 (read ahead), the entry parsed from it a word a
            // clock; the next entry waits, parsed, for its pixel
            rd_p <= 1'b0; rd_v <= rd_p;                              // (lr_a -> lq: a clock; lq read the next)
            if (c_iss) begin
                crp <= crp + 1'b1; rd_p <= 1'b1;
            end
            if (rd_v) begin
                fq[ft] <= lq;
                ft <= ft + 1'b1;
            end
            fc <= fc + {2'd0, rd_v} - {2'd0, f_pop};
            if (f_pop) begin
                fh <= fh + 1'b1;
                if (need_h) begin
                    efl <= fw[18:12]; erem <= hfl; ex <= fw[11:0]; need_h <= 1'b0;
                    if (hfl == 6'd0) begin efull <= 1'b1; need_h <= 1'b1; end
                end else begin
                    if (elow[0]) eu <= fw;
                    if (elow[1]) ed <= fw;
                    if (elow[2]) edd <= fw;
                    if (elow[3]) es <= fw;
                    if (elow[4]) eds <= fw;
                    if (elow[5]) edds <= fw;
                    erem <= erem & ~elow;
                    if ((erem & ~elow) == 6'd0) begin efull <= 1'b1; need_h <= 1'b1; end
                end
            end
            seg_now <= (ph_step && efull && pcnt == ex)           // (next clock: the step into pixel x;
                    || (x == XS - 2 && efull && ex == 12'd0);                //  x 0: just before the line's first pixel)
            if (seg_now) efull <= 1'b0;
            // wrap (before stepping: up to ~250 corrections bring the start into range)
            w <= (seg_now && efl[0]) ? {eu, 8'd0} : w_n;
            if (seg_now && efl[1]) dacc <= {ed, 8'd0};
            else if (ph_step) dacc <= dacc + ddu;
            if (seg_now && efl[2]) ddu <= {{8{edd[23]}}, edd};
            if (ph_step) begin                                       // the line's light (the row program's)
                sa   <= sa + {{8{dsa[31]}}, dsa[31:8]};
                dsa  <= dsa + dds;
            end
            // the segments' light: S / DS / DDS reload it and put it in force; header bit 18 hands back
            if (seg_now && efl[3]) oa <= {es[15:0], 16'd0};
            else if (ph_step) oa <= oa + {{8{doa[31]}}, doa[31:8]};
            if (seg_now && efl[4]) doa <= {eds, 8'd0};
            else if (ph_step) doa <= doa + ddo;
            if (seg_now && efl[5]) ddo <= {{8{edds[23]}}, edds};
            if (seg_now && efl[6]) ov <= 1'b0;
            else if (seg_now && efl[5:3] != 3'd0) ov <= 1'b1;
        end
        // stage 1: fold; light clamped
        c1 <= (fmir && !wi[15] && wi >= {4'd0, pp}) ? {3'd0, pp, 1'b0} - 16'd1 - wi : wi;
        l1 <= lsel[31] ? 9'd0 : (lsel[30:16] > 15'd511) ? 9'd511 : lsel[24:16];
        // stage 2: shift
        c2 <= c1 + shf;
        l2 <= l1;
        // stage 3: bounced at the edges (once), clamped
        col <= (c2b[15] || c2b >= H_ACTIVE) ? (c2[15] ? 11'd0 : H_ACTIVE - 1) : c2b[10:0];
        light <= l2;
    end
endmodule
`default_nettype wire
