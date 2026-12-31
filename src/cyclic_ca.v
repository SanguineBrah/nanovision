// Cyclic cellular automaton on a (H_ACTIVE/cell) x (V_ACTIVE/cell) toroidal grid (480x270 at 1080p, 400x240 on
// the LCD), 4 bits per cell, with a 16-entry procedural palette. feedback.v draws it as 4x4-pixel blocks (2x2 on
// the LCD).
//
// Rule (Griffeath's cyclic CA): with N states, a cell in state s advances to (s+1) mod N when at
// least T of its neighbours are already in state (s+1) mod N. The neighbourhood has radius
// R = 1..3 and one of four shapes: von Neumann (|dx|+|dy| <= R), Moore (max <= R), cross
// (dx = 0 or dy = 0) or circle (dx^2 + dy^2 <= R^2 + R); up to 48 neighbours, T up to 48.
// From random noise this self-organises into spirals, waves, mazes and turbulence.
//
// Second family (family = 1), "generations" with birth / survival ranges: state 0 = empty,
// 1 = alive, 2 .. N-1 = dying (each step one older, the last back to 0). An empty cell is born when
// its alive neighbours number thresh .. b_hi (thresh is the field-modulated threshold above); an
// alive cell survives with s_lo .. s_hi alive neighbours, else it starts dying (N = 2: empty).
// Covers Brian's Brain / Star Wars style sparks and gliders and larger-than-life majority blobs.
//
// The grid lives in SDRAM (8 cells per 32-bit word; row r at CA_BASE + r * 64, GW/8 words).
// One generation per frame, in step with the display: while grid row s is on screen the engine
// pushes row s+3 into a buffer of the last 7 rows (and into one of 3 small buffers the compositor
// reads), then computes the new row s from the old rows s-3 .. s+3 and writes it back -- row s
// is already in the compositor's display buffer, so the picture always shows one complete
// generation. In vertical blanking it preloads rows GH-3 .. GH-1 (as rows -3 .. -1) and 0 .. 2, and
// copies those three to the SDRAM rows GH .. GH+2, which the last three slots load (the wrap-around).
module cyclic_ca #(
    parameter H_ACTIVE = 1920,
    parameter V_ACTIVE = 1080,
    parameter [20:0] CA_BASE = 21'h100000,
    parameter CELL_LOG2 = 2           // cells of 2^CELL_LOG2 pixels square (2: 4 x 4, HDMI; 1: 2 x 2, LCD)
) (
    input  wire        clk,
    input  wire        rst,
    input  wire [11:0] x,
    input  wire [11:0] y,
    input  wire        de,
    input  wire        hs,
    input  wire        vs,

    // parameters (register map: wiki Register-Map)
    input  wire        run,          // advance one generation every (frame_div + 1) frames
    input  wire [7:0]  frame_div,
    input  wire [4:0]  n_states,     // 2..16
    input  wire [5:0]  thresh,       // 1..48
    input  wire [1:0]  shape,        // {cross/circle, moore}: 0 von Neumann, 1 Moore, 2 cross, 3 circle
    input  wire [1:0]  radius,       // 1..3 (0 = 1)
    input  wire        family,       // 0 cyclic, 1 generations (birth thresh..b_hi, survival s_lo..s_hi)
    input  wire [5:0]  b_hi,
    input  wire [5:0]  s_lo,
    input  wire [5:0]  s_hi,
    input  wire [15:0] noise,        // per-cell probability of a random state, /65536 per generation
    input  wire        reseed,       // pulse: fill the grid with random states next frame
    input  wire [7:0]  pal_step,     // palette: t = state * step + offset
    input  wire [7:0]  pal_offset,
    input  wire [7:0]  pal_speed,    //   offset drift per frame (signed)
    input  wire [11:0] pal_freq,     //   per channel {b, g, r} 4-bit multipliers of t
    input  wire [23:0] pal_phase,    //   per channel {b, g, r} 8-bit phase

    // noise field (noise_field.v): value of cell nf_addr of the row in buffer nf_buf, 1 clock later
    output reg  [1:0]  nf_buf = 2'd3,      // 3 = none: an idle CA must not hold a field buffer's read port
    output reg  [8:0]  nf_addr = 9'd0,
    input  wire [8:0]  nf,           // [8]: the previous picture is bright here (noise_field.v)
    input  wire        fld_seed,     // reseed from the field (coherent patches) instead of white noise
    input  wire        fld_inject,   // injected cells take the field's state instead of a random one
    input  wire        fld_nbhd,     // where the field is >= 128, use the other shape (Moore <-> VN ...)
    input  wire [7:0]  fld_gate,     // inject only where the field >= this
    input  wire [7:0]  fld_tdepth,   // signed: local threshold = thresh + (field - 128) * depth / 512
    // rule B: in regions -- where the field is above ruleb_thr, or (ruleb_pic) where the previous picture
    // is bright -- cells follow a second rule: its own family, threshold / birth range and survival range
    // (states, neighbourhood and the field's threshold modulation are shared). Where the regions come from
    // the picture, the automaton's own output redraws its territories.
    input  wire        ruleb,
    input  wire        ruleb_pic,
    input  wire [7:0]  ruleb_thr,    // field regions: field > this (the picture's threshold is applied in noise_field.v)
    input  wire        family_b,
    input  wire [5:0]  thresh_b,
    input  wire [5:0]  b_hi_b,
    input  wire [5:0]  s_lo_b,
    input  wire [5:0]  s_hi_b,

    // SDRAM client (requests held until m_ready; reads return in order)
    input  wire        sd_ok,
    output reg         m_req = 1'b0,
    output reg         m_we = 1'b0,
    output reg  [20:0] m_addr = 21'd0,
    output wire [31:0] m_wdata,
    input  wire        m_ready,
    input  wire        m_rvalid,
    input  wire [31:0] m_rdata,

    // rows for the compositor: it asks for row cb_req; cb_valid when that row (of the generation
    // on screen) is loaded; cb_state = its cell cb_addr, one clock later
    input  wire [8:0]  cb_req,
    input  wire [8:0]  cb_addr,
    output wire [3:0]  cb_state,
    output wire        cb_valid,
    output wire [16*24-1:0] palette,   // entry i = {r, g, b} at bits [24*i +: 24]
    output reg  [16:0] activity,       // cells the rule changed in the last generation (not noise/reseed)
    output wire [7:0]  div_pos,        // div_cnt: 1 on a generation's frame, up to frame_div, 0 on its last (xfade.v)
    output reg  [15:0] generation,
    output wire        slot_miss           // a slot's fill or compute queued over one not yet started: lost
);
    // grid: cells of 2^CELL_LOG2 x 2^CELL_LOG2 pixels (4 x 4 at CELL_LOG2 2)
    localparam CELL = 1 << CELL_LOG2;
    localparam GWM = H_ACTIVE / CELL;
    localparam [9:0] GW = H_ACTIVE / CELL, GH = (V_ACTIVE + CELL - 1) / CELL;
    wire [11:0] y_c  = y >> CELL_LOG2;
    wire [8:0]  yrow = y_c[8:0];                                   // grid row of this line
    wire        ytop = (y[CELL_LOG2-1:0] == 0);                    // first line of a grid row
    localparam [5:0] NW = GW / 8;                                    // SDRAM words per row
    initial begin activity = 17'd0; generation = 16'd0; end

    // ------------------------------------------------------------------ row buffers
    // One block RAM word per column: the last 7 rows loaded (nibble 0 the oldest .. 6 the newest) and in nibble 7
    // the new row COMP makes. A FILL pushes its row: each column is read, moved down a nibble and written back a
    // clock later with the new cell on top, so nibble dy+3 is row s+dy with no select. Everything is written
    // at the column read a clock before (c_wr); COMP's results come out 8 columns behind the reads, so the new
    // row's cell n is stored at column n + OB (mod GW), next to the newest row's cell, rewritten as just read.
    reg        f_v;
    reg [3:0]  f_d;
    reg [1:0]  ci;                    // cb buffer being filled (3 = none)
    reg [8:0]  c_rd = 9'd0;           // column read (COMP: GW-3, GW-2, GW-1, 0, 1, ... wrapping)
    reg [8:0]  c_wr = 9'd0;
    localparam [8:0] OB = 9'd8;
    reg        o_we;
    reg [3:0]  o_d;
    wire [31:0] rb_q;
    wire [3:0] q [0:7];
    genvar bi;
    generate for (bi = 0; bi < 8; bi = bi + 1) begin : g_buf
        assign q[bi] = rb_q[bi*4 +: 4];
    end endgenerate
    always @(posedge clk) c_wr <= c_rd;
    byte_ram u_rb (.clk(clk), .we(f_v || o_we), .be({1'b1, {3{f_v}}}), .wa(c_wr),
        .wd({o_d, f_v ? f_d : q[6], rb_q[27:4]}), .ra(c_rd), .q(rb_q));

    reg  [8:0] cb_tag [0:2];
    reg  [2:0] cb_ok = 3'b000;
    wire [2:0] cb_hit = {cb_ok[2] && cb_tag[2] == cb_req, cb_ok[1] && cb_tag[1] == cb_req,
                         cb_ok[0] && cb_tag[0] == cb_req};
    assign cb_valid = |cb_hit;
    wire [3:0] cbq [0:2];
    reg  [1:0] cb_sel = 2'd0;
    wire [11:0] cb_all;
    lane_ram #(.LANES(3), .W(4)) u_cbr (.clk(clk), .we(f_v), .wl({ci == 2'd2, ci == 2'd1, ci == 2'd0}),
        .wa(c_wr), .wd(f_d), .ra(cb_addr), .q(cb_all));
    generate for (bi = 0; bi < 3; bi = bi + 1) begin : g_cb
        assign cbq[bi] = cb_all[bi*4 +: 4];
    end endgenerate
    // which buffer holds the requested row (stable while the compositor works on it), so
    // cb_state follows cb_addr by one clock (the buffer read)
    always @(posedge clk) cb_sel <= cb_hit[1] ? 2'd1 : cb_hit[2] ? 2'd2 : 2'd0;
    assign cb_state = cbq[cb_sel];

    // ------------------------------------------------------------------ random numbers
    reg [31:0] rng = 32'h1234_5678;
    wire [31:0] r1 = rng ^ (rng << 13);
    wire [31:0] r2 = r1 ^ (r1 >> 17);
    wire [31:0] r3 = r2 ^ (r2 << 5);
    always @(posedge clk) rng <= r3;
    // uniform-ish state in 0..N-1: (4-bit random * N) >> 4, as shift-and-add (no DSP)
    wire [8:0] rnd_mul = (rng[16] ? {4'd0, n_states}       : 9'd0) + (rng[17] ? {3'd0, n_states, 1'b0} : 9'd0) +
                         (rng[18] ? {2'd0, n_states, 2'b0} : 9'd0) + (rng[19] ? {1'd0, n_states, 3'b0} : 9'd0);
    wire [3:0] rnd_state = rnd_mul[7:4];

    // ------------------------------------------------------------------ neighbourhood masks
    // bit (dy+3)*7 + (dx+3) for dy, dx in -3..3; the centre is never set
    function [48:0] nmask; input [1:0] shp; input [1:0] rad;
        integer dy, dx, r, ady, adx;
        reg in;
        begin
            r = (rad == 2'd0) ? 1 : rad;
            nmask = 49'd0;
            for (dy = -3; dy <= 3; dy = dy + 1)
                for (dx = -3; dx <= 3; dx = dx + 1) begin
                    ady = (dy < 0) ? -dy : dy;
                    adx = (dx < 0) ? -dx : dx;
                    case (shp)
                        2'd0: in = (ady + adx) <= r;                                  // von Neumann
                        2'd1: in = (ady <= r) && (adx <= r);                          // Moore
                        2'd2: in = ((dy == 0) || (dx == 0)) && (ady <= r) && (adx <= r); // cross
                        default: in = (dy * dy + dx * dx) <= (r * r + r);             // circle
                    endcase
                    if (in && !(dy == 0 && dx == 0)) nmask[(dy + 3) * 7 + (dx + 3)] = 1'b1;
                end
        end
    endfunction
    reg [48:0] m_main, m_alt;          // the shape, and the field-selected alternative (Moore bit flipped)
    always @(posedge clk) begin
        m_main <= nmask(shape, radius);
        m_alt  <= nmask(shape ^ 2'b01, radius);
    end

    // ------------------------------------------------------------------ frame / slot events
    wire ev_slot = de && (x == 0) && ytop;                    // grid row s comes on screen
    wire ev_vbl  = (x == 0) && (y == V_ACTIVE);               // start of vertical blanking
    wire [8:0] slot = yrow;

    reg        upd = 1'b0;            // generation being computed during this frame
    reg        reseeding = 1'b0;      // ... and it writes random states
    reg        reseed_pend = 1'b1;    // reseed once after configuration
    reg [7:0]  div_cnt = 8'd0;
    assign div_pos = div_cnt;
    reg [16:0] act_cnt = 17'd0;
    // activity reported in 1080p cells (the brain's governor limits and sources count 129 600 a frame): x AK / 64,
    // AK = 64 at 1080p (as counted), 346 for the LCD build's 24 000 cells, 86 for its 96 000 at 2 x 2 (64 + 16 + 4 + 2:
    // 86.4, -0.5 %)
    // (exactly 346 there, as 256 + 64 + 32 = 352 in shifts, +1.7 %: no DSP left in the LCD build)
    wire [25:0] act_x = act_cnt;
    wire [25:0] act_k = (GW == 200) ? (act_x << 8) + (act_x << 6) + (act_x << 5) :
                        (GW == 400) ? (act_x << 6) + (act_x << 4) + (act_x << 2) + (act_x << 1) : (act_x << 6);
    reg [1:0]  m3 = 2'd0;             // slot mod 3 (noise field / compositor buffers)

    // pending jobs (served in this order)
    reg [2:0]  p_pro = 3'd0;          // prologue fills still to do (6 .. 1)
    reg [1:0]  p_cp = 2'd0;           // then rows 0 .. 2 to copy to GH .. GH+2 (3 .. 1; a generation's frame only)
    reg        p_fill = 0, p_comp = 0, p_wr = 0;
    wire       s_in  = slot + 9'd3 < GH;                      // the slot's row to load is on the grid (else a copy)
    wire       s_fill = s_in || upd;
    assign slot_miss = ev_slot && sd_ok && ((s_fill && p_fill) || (upd && p_comp));
    reg [8:0]  q_fill_row, q_comp_row;
    reg [1:0]  q_fill_ci, q_m3;
    // rows pushed in unbroken order (up to 7): after a lost fill the buffer's rows are not s-3 .. s+3, so COMP
    // leaves its row as it is until 7 more have come
    reg [2:0]  n_ok = 3'd0;
    function [1:0] inc3; input [1:0] v; inc3 = (v == 2'd2) ? 2'd0 : v + 1'b1; endfunction

    // ------------------------------------------------------------------ engine
    localparam J_IDLE = 3'd0, J_FILL = 3'd1, J_COMP = 3'd2, J_WRITE = 3'd3;
    reg [2:0]  job = J_IDLE;
    reg [9:0]  j;
    reg [8:0]  jrow;
    reg        job_rs;                // this COMP job writes random states (reseed)

    // FILL / WRITE word sequencing
    reg [5:0]  w;
    reg [3:0]  k;                     // cell within the word
    reg [1:0]  ph;
    reg [31:0] word;
    // the controller latches wdata only when a write is accepted (sdram.v push); in
    // J_WRITE's request phase word is final and held, so m_wdata needs no copy of it (-32 FF)
    assign m_wdata = word;
    reg [1:0]  wsrc = 2'd0;           // WRITE's source: 0 the new row, 1 .. 3 the preloaded row 0 .. 2 (a copy)
    wire [3:0] w_nib = (wsrc == 2'd0) ? q[7] : (wsrc == 2'd1) ? q[4] : (wsrc == 2'd2) ? q[5] : q[6];
    wire       c_step = (job == J_COMP) || (job == J_FILL && ph[1]) || (job == J_WRITE && ph == 2'd1 && !k[3]);
    wire [20:0] row_addr = CA_BASE | {6'd0, jrow, 6'd0};

    // COMP: read columns GW-3 .. GW-1, 0 .. GW-1, 0 .. 2 (7-column window, toroidal)

    reg        c_v1 = 1'b0, c_v2 = 1'b0;          // q valid, window valid
    // no cell index down the pipeline (c_j1, c_j2, b_k, c_k, d_k: 47 FF): the valid cells
    // of a COMP job are one unbroken run 0 .. GW-1, so a flag for j >= 6 rides along (the results' column: c_wr)
    reg        c_g1 = 1'b0, c_g2 = 1'b0;
    reg [3:0]  win [0:6][0:6];                    // [row dy+3][column dx+3]

    // stage A: window copy, target state
    reg [3:0]  w_nxt = 4'd0;                      // the target state of the window's centre, win[3][3]
    reg [8:0]  nf_r;                              // field value (+ picture bit), registered
    wire [4:0] s_inc = {1'b0, win[3][4]} + 5'd1;    // (the column about to become the centre)
    // stage A2: matches against the target, local threshold / shape, injection, seeding
    reg [48:0] b_m;
    // (the delays stay flip-flops: a LUT RAM as a 2-clock delay costs more logic)
    reg [3:0]  b_nxt /* synthesis syn_srlstyle = "registers" */, b_mc, b_rnd;
    reg [5:0]  b_thr /* synthesis syn_srlstyle = "registers" */;
    reg        b_v = 1'b0, b_bad, b_rand;
    reg        b_sel = 1'b0;
    wire        a_sel = ruleb && (ruleb_pic ? nf_r[8] : nf_r[7:0] > ruleb_thr);   // this cell follows rule B
    wire        a_fam = a_sel ? family_b : family;
    wire [3:0]  a_tgt = a_fam ? 4'd1 : w_nxt;                         // the state counted
    wire signed [16:0] t_mod = ($signed({1'b0, nf_r[7:0]}) - 17'sd128) * $signed(fld_tdepth);
    wire signed [9:0]  t_loc = $signed({4'd0, a_sel ? thresh_b : thresh}) + (t_mod >>> 9);
    wire [12:0] nf_n = nf_r[7:0] * n_states;                           // field -> state 0..N-1
    wire [3:0]  nf_state = nf_n[11:8];
    wire [48:0] mask_c = (fld_nbhd && nf_r[7]) ? m_alt : m_main;
    // stage B: partial counts (7 groups of 7)
    reg [2:0]  c_ps [0:6];
    reg [3:0]  c_nxt /* synthesis syn_srlstyle = "registers" */, c_mc, c_rnd;
    reg [5:0]  c_thr /* synthesis syn_srlstyle = "registers" */;
    reg        c_v = 1'b0, c_bad, c_rand;
    reg        c_sel = 1'b0;
    // stage B2: total
    reg [5:0]  d_cnt, d_thr /* synthesis syn_srlstyle = "registers" */;
    reg [3:0]  d_nxt /* synthesis syn_srlstyle = "registers" */, d_mc, d_rnd;
    reg        d_v = 1'b0, d_bad, d_rand;
    reg        d_sel = 1'b0;
    // stage C: rule
    wire [4:0] d_age = {1'b0, d_mc} + 5'd1;                              // generations: dying cells age
    wire [5:0] r_bhi = d_sel ? b_hi_b : b_hi, r_slo = d_sel ? s_lo_b : s_lo, r_shi = d_sel ? s_hi_b : s_hi;
    wire       r_fam = d_sel ? family_b : family;
    wire [3:0] gen_rule = (d_mc == 4'd0) ? ((d_cnt >= d_thr && d_cnt <= r_bhi) ? 4'd1 : 4'd0)
                        : (d_mc == 4'd1) ? ((d_cnt >= r_slo && d_cnt <= r_shi) ? 4'd1 : (n_states == 5'd2) ? 4'd0 : 4'd2)
                        : (d_age >= {1'b0, n_states}) ? 4'd0 : d_age[3:0];
    wire [3:0] ruled = d_bad ? 4'd0 : r_fam ? gen_rule : (d_cnt >= d_thr) ? d_nxt : d_mc;
    wire [3:0] new_state = d_rand ? d_rnd : ruled;
    reg        changed = 1'b0;

    function [2:0] pop7; input [6:0] v;
        pop7 = v[0] + v[1] + v[2] + v[3] + v[4] + v[5] + v[6];
    endfunction

    integer ri, cj, n;
    always @(posedge clk) begin
        f_v  <= 1'b0;
        c_v1 <= 1'b0;
        o_we <= 1'b0;

        // ---- frame bookkeeping: every row of this generation has been computed by now ----
        if (ev_vbl) begin
            if (upd) begin
                activity   <= (act_k[25:6] > 20'd131071) ? 17'd131071 : act_k[22:6];
                generation <= generation + 1'b1;
            end
            act_cnt     <= 17'd0;
            reseeding   <= reseed_pend;
            if (sd_ok) reseed_pend <= 1'b0;    // (kept while the SDRAM is busy: else a reseed due at power-up, during calibration, is lost)
            upd         <= sd_ok && (reseed_pend || (run && div_cnt == 0));
            div_cnt     <= (div_cnt >= frame_div) ? 8'd0 : div_cnt + 1'b1;
            m3          <= 2'd0;
            if (sd_ok) p_pro <= 3'd6;
        end
        if (reseed) reseed_pend <= 1'b1;

        if (ev_slot && sd_ok) begin
            if (s_fill) begin
                p_fill <= 1'b1; q_fill_row <= slot + 9'd3;
                q_fill_ci <= s_in ? m3 : 2'd3;                             // (s+3) mod 3 = s mod 3
                if (p_fill) n_ok <= 3'd0;
            end
            if (upd) begin
                p_comp <= 1'b1; q_comp_row <= slot; q_m3 <= m3;
            end
            m3 <= inc3(m3);
        end

        // ---- jobs ----
        if (c_step) c_rd <= (c_rd == GW - 1) ? 9'd0 : c_rd + 1'b1;
        case (job)
        J_IDLE: begin
            j <= 10'd0; c_rd <= 9'd0; w <= 6'd0; k <= 4'd0; ph <= 2'd0;
            if (p_wr) begin                      // write-back first: later jobs may read the row
                p_wr <= 1'b0; job <= J_WRITE; wsrc <= 2'd0; c_rd <= OB;
            end else if (p_pro != 0) begin
                // prologue: rows GH-3 .. GH-1, then 0 .. 2 (these also into cb)
                p_pro <= p_pro - 1'b1; job <= J_FILL; n_ok <= n_ok + 1'b1;
                if (p_pro == 3'd6) begin n_ok <= 3'd1; p_fill <= 1'b0; p_comp <= 1'b0; end   // (jobs a stall left over)
                if (p_pro == 3'd1 && upd) p_cp <= 2'd3;
                if (p_pro > 3) begin
                    jrow <= GH - {6'd0, p_pro} + 9'd3;         // 6, 5, 4 -> GH-3, GH-2, GH-1
                    ci <= 2'd3;
                end else begin
                    jrow <= 9'd3 - p_pro;                      // 3, 2, 1 -> rows 0, 1, 2
                    ci <= 2'd3 - p_pro[1:0];
                    cb_ok[2'd3 - p_pro[1:0]] <= 1'b0;
                end
            end else if (p_cp != 0) begin
                p_cp <= p_cp - 1'b1; job <= J_WRITE; wsrc <= 2'd0 - p_cp;      // 3, 2, 1 -> source 1, 2, 3
                jrow <= GH + 9'd3 - {7'd0, p_cp};                              //   -> rows GH, GH+1, GH+2
            end else if (p_fill) begin
                p_fill <= 1'b0; job <= J_FILL; jrow <= q_fill_row; ci <= q_fill_ci;
                if (q_fill_ci != 2'd3) cb_ok[q_fill_ci] <= 1'b0;
                if (n_ok != 3'd7) n_ok <= n_ok + 1'b1;
            end else if (p_comp) begin
                p_comp <= 1'b0;
                if (n_ok == 3'd7) begin
                    p_wr <= 1'b1; job <= J_COMP; jrow <= q_comp_row; job_rs <= reseeding; c_rd <= GW - 3;
                    nf_buf <= q_m3;                            // noise field row s: buffer s mod 3
                end
            end
        end
        J_FILL: begin
            // read word w, then unpack its 8 cells into the buffer(s)
            case (ph)
            2'd0: begin
                m_req <= 1'b1; m_we <= 1'b0; m_addr <= row_addr | {15'd0, w};
                if (m_req && m_ready) begin m_req <= 1'b0; ph <= 2'd1; end
            end
            2'd1: if (m_rvalid) begin word <= m_rdata; k <= 4'd0; ph <= 2'd2; end
            default: begin
                f_v <= 1'b1; f_d <= word[3:0];
                word <= word >> 4;
                k <= k + 1'b1;
                if (k == 4'd7) begin
                    ph <= 2'd0; w <= w + 1'b1;
                    if (w == NW - 1) begin
                        job <= J_IDLE;
                        if (ci != 2'd3) begin cb_tag[ci] <= jrow; cb_ok[ci] <= 1'b1; end
                    end
                end
            end
            endcase
        end
        J_COMP: begin
            j <= j + 1'b1;
            nf_addr <= j - 10'd5;        // field value of the cell stage A2 will handle (one clock ahead: no stage A)
            if (j <= GW + 5) c_v1 <= 1'b1;
            c_g1 <= (j >= 10'd6);
            if (j == GW + 14) begin             // let the pipeline drain; then release the field buffer
                job <= J_IDLE; nf_buf <= 2'd3;  // (it has priority over the compositor's reads: held through
            end                                 // frames the CA skips, it zeroed every third compositor row)
        end
        J_WRITE: begin
            // gather 8 cells from the row buffer (1 clock read latency), then write the word
            case (ph)
            2'd0: begin k <= 4'd0; ph <= 2'd1; end
            2'd1: begin
                if (k != 0) word <= {w_nib, word[31:4]};
                k <= k + 1'b1;
                if (k == 4'd8) ph <= 2'd2;
            end
            default: begin
                m_req <= 1'b1; m_we <= 1'b1; m_addr <= row_addr | {15'd0, w};
                if (m_req && m_ready) begin
                    m_req <= 1'b0; ph <= 2'd0; w <= w + 1'b1;
                    if (w == NW - 1) job <= J_IDLE;
                end
            end
            endcase
        end
        default: job <= J_IDLE;
        endcase

        // COMP: shift the buffer outputs into the 7x7 window (column of j enters on the right)
        c_v2 <= c_v1;
        c_g2 <= c_g1;
        if (c_v1) begin
            for (ri = 0; ri < 7; ri = ri + 1) begin
                for (cj = 0; cj < 6; cj = cj + 1) win[ri][cj] <= win[ri][cj + 1];
                win[ri][6] <= q[ri];
            end
            w_nxt <= (s_inc >= n_states) ? 4'd0 : s_inc[3:0];   // the cyclic target (generations: 1, per cell in A2)
        end
        // stage A2, straight from the window (its centre is cell j - 6; no one-clock copy of the window,
        // which would cost 196 flip-flops): neighbours in the target state within
        // the (possibly field-selected) shape
        nf_r   <= nf;
        b_v <= c_v2 && c_g2; b_nxt <= a_tgt; b_mc <= win[3][3]; b_sel <= a_sel;
        b_bad <= {1'b0, win[3][3]} >= n_states;
        for (ri = 0; ri < 7; ri = ri + 1)
            for (cj = 0; cj < 7; cj = cj + 1) b_m[ri * 7 + cj] <= mask_c[ri * 7 + cj] && (win[ri][cj] == a_tgt);
        b_thr  <= (t_loc < 1) ? 6'd1 : (t_loc > 48) ? 6'd48 : t_loc[5:0];
        b_rand <= job_rs || ((rng[15:0] < noise) && nf_r[7:0] >= fld_gate);
        b_rnd  <= (job_rs ? fld_seed : fld_inject) ? nf_state : rnd_state;
        // stage B: partial counts
        c_v <= b_v; c_sel <= b_sel; c_nxt <= b_nxt; c_mc <= b_mc; c_bad <= b_bad;
        c_thr <= b_thr; c_rand <= b_rand; c_rnd <= b_rnd;
        for (ri = 0; ri < 7; ri = ri + 1) c_ps[ri] <= pop7(b_m[ri * 7 +: 7]);
        // stage B2: total
        d_v <= c_v; d_sel <= c_sel; d_nxt <= c_nxt; d_mc <= c_mc; d_bad <= c_bad;
        d_thr <= c_thr; d_rand <= c_rand; d_rnd <= c_rnd;
        d_cnt <= c_ps[0] + c_ps[1] + c_ps[2] + c_ps[3] + c_ps[4] + c_ps[5] + c_ps[6];
        // stage C: apply the rule, store the cell for write-back
        changed <= 1'b0;
        if (d_v) begin
            o_we <= 1'b1; o_d <= new_state;
            changed <= (new_state != d_mc) && !d_rand;    // count rule-driven changes only
        end
        if (changed) act_cnt <= act_cnt + 1'b1;

        if (rst || !sd_ok) begin
            job <= J_IDLE; upd <= 1'b0; m_req <= 1'b0; cb_ok <= 3'b000;
            p_pro <= 3'd0; p_cp <= 2'd0; n_ok <= 3'd0; p_fill <= 0; p_comp <= 0; p_wr <= 0;
        end
    end

    // ------------------------------------------------------------------ palette (rebuilt per frame)
    // one channel after the other, 16 entries each, in the line before the compositor starts (LUT RAM: read one at a time)
    reg [7:0]  pal_r [0:15], pal_g [0:15], pal_b [0:15];
    integer pii;
    initial for (pii = 0; pii < 16; pii = pii + 1) begin pal_r[pii] = 8'd0; pal_g[pii] = 8'd0; pal_b[pii] = 8'd0; end
    genvar pg;
    generate for (pg = 0; pg < 16; pg = pg + 1) begin : g_pal
        assign palette[pg*24 +: 24] = {pal_r[pg], pal_g[pg], pal_b[pg]};
    end endgenerate
    reg [7:0]  pal_drift = 8'd0;
    wire       pal_go = (y == V_ACTIVE + 1) && (x < 48);
    reg [7:0]  pt;  reg [5:0] pi1, pi2;  reg pv1 = 1'b0, pv2 = 1'b0;     // pi: {channel, entry}
    reg [7:0]  pu;
    wire [7:0] pu_t = tri_wave(pu);
    // 4-bit x 8-bit product (low 8 bits) as shift-and-add, so it uses LUTs rather than DSPs
    function [7:0] mul4; input [3:0] a4; input [7:0] b8;
        mul4 = (a4[0] ? b8 : 8'd0) + (a4[1] ? {b8[6:0], 1'b0} : 8'd0) +
               (a4[2] ? {b8[5:0], 2'b0} : 8'd0) + (a4[3] ? {b8[4:0], 3'b0} : 8'd0);
    endfunction
    function [7:0] tri_wave; input [7:0] u;
        tri_wave = {u[7] ? ~u[6:0] : u[6:0], u[7]};
    endfunction
    // Step cap: the colours of states 0..N-1 should span at most two cycles of the fastest channel
    // (N x step x max freq <= 512), or neighbouring states land far apart in colour and the
    // automaton's waves read as noise. cap = floor(512 / (N x max freq)), by repeated subtraction
    // in the line after the frame (before the palette is rebuilt).
    wire [3:0] fr = pal_freq[3:0], fg = pal_freq[7:4], fb = pal_freq[11:8];
    wire [3:0] fmx_rg = (fr > fg) ? fr : fg;
    wire [3:0] fmx = (fmx_rg > fb) ? fmx_rg : fb;
    reg  [7:0] cap_n = 8'd0;
    reg  [9:0] cap_acc = 10'd0;
    reg  [8:0] cap_q = 9'd0;
    reg        cap_run = 1'b0;
    reg  [7:0] pal_cap = 8'd255;
    // (registered: the cap's compare would feed the stage-1 sum in one clock -- the 2x2 build's worst path; the
    // step, offset and drift settle in vertical blank, lines before the palette is rebuilt)
    reg  [7:0] step_c = 8'd0, pal_od = 8'd0;
    always @(posedge clk) if (!pal_go) begin step_c <= (pal_step > pal_cap) ? pal_cap : pal_step; pal_od <= pal_offset + pal_drift; end
    always @(posedge clk) begin
        if (ev_vbl) begin
            cap_n <= mul4(fmx, {3'd0, n_states}); cap_acc <= 10'd0; cap_q <= 9'd0; cap_run <= 1'b1;
        end else if (cap_run) begin
            if (cap_n == 8'd0) begin pal_cap <= 8'd255; cap_run <= 1'b0; end
            else if ({1'b0, cap_acc} + {3'd0, cap_n} <= 11'd512) begin cap_acc <= cap_acc + cap_n; cap_q <= cap_q + 1'b1; end
            else begin pal_cap <= (cap_q > 9'd255) ? 8'd255 : (cap_q == 9'd0) ? 8'd1 : cap_q[7:0]; cap_run <= 1'b0; end
        end
    end
    always @(posedge clk) begin
        if (ev_vbl) pal_drift <= pal_drift + pal_speed;
        // stage 1: t = i * step + offset
        pv1 <= pal_go;
        pi1 <= x[5:0];
        pt  <= (x[3:0] == 4'd0) ? pal_od : pt + step_c;
        // stage 2: the channel's frequency and phase
        pv2 <= pv1;
        pi2 <= pi1;
        pu  <= mul4(pi1[5] ? pal_freq[11:8] : pi1[4] ? pal_freq[7:4] : pal_freq[3:0], pt) +
               (pi1[5] ? pal_phase[23:16] : pi1[4] ? pal_phase[15:8] : pal_phase[7:0]);
        // stage 3: triangle wave -> palette entry
        if (pv2 && pi2[5:4] == 2'd0) pal_r[pi2[3:0]] <= pu_t;
        if (pv2 && pi2[4]) pal_g[pi2[3:0]] <= pu_t;
        if (pv2 && pi2[5]) pal_b[pi2[3:0]] <= pu_t;
    end
endmodule
