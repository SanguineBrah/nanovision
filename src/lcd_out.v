// LCD output (build.tcl lcd): the finished picture to a parallel RGB565 panel (the Sipeed 5" 800 x 480 on the
// Tang Nano 20K's LCD connector), in the engine's own clock domain.
//
// Composition decoupled from the panel scan: the engine makes its 480 lines over the WHOLE content
// frame (H_TOTAL x V_TOTAL clocks: 3960 x 625 at 74.25 MHz -- 1080p's 2200 x 1125 frame, ~30 Hz), so each grid row
// gets 1.8x the time of a 2200-clock line (in 2200-clock lines the 2 x 2 grid's compositor / CA / geometry fetch
// would starve: 0.091 cells a clock, against HDMI's 0.055; this way 0.050). Every finished line goes to the SDRAM (two pixels a word, 512
// words a line) into one of two frame buffers (BASE, BASE + 0x40000), while the panel -- on a timing of its own,
// P_H x P_V = 2200 x 1125 clocks, the same frame length, resynchronised at each content frame -- shows the other
// buffer TWICE (~60 Hz: at ~30 Hz it flickers), both refreshes from the SDRAM, so they cannot differ.
// The buffers swap at each content frame: the panel shows the frame finished one frame earlier (33 ms later).
//
// The store: each live line written as it is made into smem (512 x 32: two pixels a word), read back in chunks of
// at most BURST words chasing the writes and sent to the SDRAM; a line has the whole engine line (3960 clocks).
// The replay: a rolling stream into mem (one line), which the panel reads a word every 4 clocks: word w of the next
// panel line is fetched once the panel has read word w of this one, and is due when the panel reaches it on the
// next line -- a whole panel line (~2200 clocks) for every word.
// Deadline priority: both have far more time than they need, so the port asks LOW (m_urg low: below
// the geometry engine's picture fetch, whose window is short, above the deposit engines) and HIGH (m_urg: first of
// all) only once a deadline is near (UM_R / UM_S clocks; at top priority both stream a word a clock). The two share
// the one port in chunks (<= BURST words: no row thrash between them); an urgent one goes first at a chunk's end.
// A panel line still short at its end, or a line not all stored by its end, is counted (late: status, should stay
// 0); the missing words are stale.
//
// The panel line (DCLK): 800 active, then a front porch, a 20-clock HS (active low), and the back porch's 46 DCLK
// from HS to the first pixel (the HV-mode figure of these panels; in DE mode they need only DE); each panel frame:
// 480 active lines, VS (active low) 3 lines starting 23 lines before line 0, its edges with HS's falling edge
// (HV-mode panels count lines in HS pulses from VS). DCLK is a register: the data change with its rising edge (as
// harbaum/NanoMig drives this panel) and are stable at its falling edge, where the panel takes them. RGB565
// through a 2 x 2 ordered dither (no banding on slow gradients). Without the SDRAM (not yet ready, or taken over
// by the memory test / calibration), or before a whole frame is stored, the panel is black.
module lcd_out #(
    parameter H_TOTAL  = 3960,          // the engine's (composition's) clocks a line
    parameter V_ACTIVE = 480,
    parameter V_TOTAL  = 625,           // the engine's lines a content frame
    parameter P_H      = 2200,          // the panel's line, engine clocks (even; DCLK = P_H / 2)
    parameter P_V      = 1125,          // the panel's lines a content frame: two panel frames (P_H x P_V = H_TOTAL x V_TOTAL)
    parameter [20:0] BASE = 21'h80000   // the stored pictures (SDRAM words; 512 a line; the second + 0x40000)
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        on,              // the backlight (after reset)
    input  wire [11:0] x,               // the finished picture: coordinates (counting through blanking)
    input  wire [11:0] y,
    input  wire        de,
    input  wire [7:0]  r,
    input  wire [7:0]  g,
    input  wire [7:0]  b,
    // the stored pictures: an SDRAM client (requests held until m_ready; reads return in order)
    input  wire        mem_ok,
    output wire        m_req,
    output reg         m_urg = 1'b0,    // a deadline near: ask first of all (else below the picture fetch)
    output reg  [7:0]  late = 8'd0,     // last content frame: [7:4] panel lines short, [3:0] lines not all stored (each <= 15; should be 0)
    output wire        m_we,
    output wire [20:0] m_addr,
    output wire [31:0] m_wdata,
    input  wire        m_ready,
    input  wire        m_rvalid,
    input  wire [31:0] m_rdata,
    output reg         lcd_dclk = 1'b0,
    output reg         lcd_hs = 1'b1,
    output reg         lcd_vs = 1'b1,
    output reg         lcd_de = 1'b0,
    output reg  [4:0]  lcd_r = 5'd0,
    output reg  [5:0]  lcd_g = 6'd0,
    output reg  [4:0]  lcd_b = 5'd0,
    output reg         lcd_bl = 1'b0
);
    localparam H_LCD = P_H / 2;                     // DCLK a line
    localparam HS_AT = H_LCD - 46;                  // HS starts 46 DCLK before the first pixel ...
    localparam HS_W  = 20;
    localparam VP    = P_V / 2;                     // the first panel frame's lines (the second: P_V - VP)
    localparam VS_W  = 3;                           // ... VS 23 lines before each panel frame's line 0
    localparam WPL   = 400;                         // words a line

    // 2 x 2 ordered dither (in the panel's pixel grid), then 5 / 6 / 5 bits
    // (as a carry into the bits kept, saturating)
    function cy; input [1:0] v, bay; cy = (v[1] && bay[1]) || ((v[1] ^ bay[1]) && v[0] && bay[0]); endfunction
    wire [1:0] bay = {x[0] ^ y[0], y[0]};           // (0 2 / 3 1, in quarters of a step)
    wire [15:0] px565 = {r[7:3] + {4'd0, cy(r[2:1], bay) && r[7:3] != 5'h1F},
                         g[7:2] + {5'd0, cy(g[1:0], bay) && g[7:2] != 6'h3F},
                         b[7:3] + {4'd0, cy(b[2:1], bay) && b[7:3] != 5'h1F}};

    // ---- the panel's own timing: pc (clock of the panel line), pl (panel line of its panel frame), pf (the second) ----
    // Set at each content frame's start to the line BEFORE line 0, so the fetch of panel line 0 (during that line)
    // comes after the buffers have swapped. (The two frames are the same length: a no-op once running.)
    reg  [11:0] pc = 12'd0;
    reg  [9:0]  pl = P_V - 1 - VP;
    reg         pf = 1'b1;
    wire        f0 = x == 12'd0 && y == 12'd0;      // (the content frame's start)
    wire        pc_end = pc == P_H - 1;
    wire        pc_0 = pc == 12'd0;
    wire        pl_end = pl == (pf ? P_V - 1 - VP : VP - 1);
    wire [9:0]  pl_nx = pl_end ? 10'd0 : pl + 1'b1;             // (the next one)
    always @(posedge clk) begin
        if (f0) begin pc <= 12'd0; pl <= P_V - 1 - VP; pf <= 1'b1; end
        else if (pc_end) begin pc <= 12'd0; pl <= pl_nx; pf <= pf ^ pl_end; end
        else pc <= pc + 1'b1;
    end

    // ---- the two frame buffers ----
    reg         wsel = 1'b0;                        // the buffer being stored; the panel shows the other
    reg         w_ok = 1'b0;                        // this frame's store has had the SDRAM throughout
    reg         rp_ok = 1'b0;                       // the shown buffer is a whole stored frame

    // ---- the store ----
    localparam  BURST = 7'd64;
    reg  [15:0] lo = 16'd0;                         // (a word's first pixel)
    reg  [31:0] smem [0:511];
    reg  [31:0] sq;                                 // (smem's read register: word bp, offered)
    reg  [8:0]  bp = 9'd0;                          // the word offered (sq)
    reg  [8:0]  sl = 9'd0;                          // the line
    reg  [5:0]  cn = 6'd0;                          // (words taken in this chunk: the store's or the replay's)
    reg         s_run = 1'b0, s_val = 1'b0, cs = 1'b0;   // (cs: a store chunk has the port)
    wire        s_acc = s_val && m_ready;           // (a word taken)
    wire        cn_end = cn == BURST - 1;
    wire        s_cap = s_acc && cn_end;            // (the chunk's last word taken)
    wire        live_w = de && x[0];
    wire        s_all = x >= 12'd800;            // (the whole line is in smem)
    wire [9:0]  s_avail = s_all ? 10'd400 : {1'b0, x[10:1]};   // (words in smem: word w is there from clock 2w + 2)
    wire [8:0]  bp_nx = bp + {8'd0, s_acc};         // (the word to offer next)
    // (a store read this clock: never one that would be withdrawn -- cs only drops once nothing is offered)
    wire [10:0] sd = {1'b0, s_avail} - {2'd0, bp};  // (words in smem not yet sent)
    wire        s_1 = !sd[10] && sd[9:0] != 10'd0;
    wire        s_rd = s_run && cs && (s_acc ? !cn_end && !sd[10] && sd[9:1] != 9'd0 : s_1);
    wire        st_one = s_run && s_1;
    wire        st_bst = s_run && ((!sd[10] && sd[9:6] != 4'd0) || s_all);   // (BURST = 64 words)
    // urgent from 2.25 x words left + 256 clocks before the line's end: x + 256 + (9 (400 - bp)) / 4 >= H_TOTAL, as
    // x >= H_TOTAL - 1156 + (9 bp + 3) / 4
    wire [12:0] s_9 = {1'b0, bp, 3'd3} + {4'd0, bp};
    wire        st_u_nx = s_run && {1'b0, x} >= {2'd0, s_9[12:2]} + (H_TOTAL - 13'd1156);
    always @(posedge clk) begin                     // (alone in its block: a block RAM)
        if (live_w) smem[x[9:1]] <= {px565, lo};
        sq <= smem[bp_nx];
    end

    // ---- the replay: a rolling stream, a line ahead of the panel ----
    reg  [31:0] mem [0:511];
    reg  [31:0] rdq;                                // (the RAM's read register)
    reg  [8:0]  rb = 9'd0;                          // the next word returned (mod WPL)
    reg  [8:0]  ma = 9'd0;                          // the next word asked for (mod WPL: the line is whole when it wraps)
    reg  [8:0]  rl = 9'd0;                          // the line fetched
    reg         ah = 1'b1, dn = 1'b1;               // rl is the NEXT panel line (else this one) / rl whole, or none due
    reg         cr = 1'b0;                          // (cr: a replay chunk has the port, asking)
    reg         rp_u = 1'b0, st_u = 1'b0;
    reg  [3:0]  late_r = 4'd0, late_s = 4'd0;
    wire [8:0]  ra = pc[10:2];
    wire [9:0]  pc4 = pc[11:2];
    wire        rp_acc = cr && m_ready;
    wire        rp_wrap = rp_acc && ma == WPL - 1;
    wire        rp_all = !ah || pl >= V_ACTIVE;     // every word may be fetched (this line's own, or the panel idle)
    wire        rp_pc = !pc_end && !pc_0;   // (none across the line's turn: rl / ah change at pc 0)
    // word w of the next line once the panel has read word w of this one (at clock 4w; the write lands later still)
    wire [10:0] rd = {1'b0, pc4} - {2'd0, ma};      // (words the panel is past it)
    wire        el0 = rp_all || (!rd[10] && rd[9:0] > 10'd2);
    wire        el1 = rp_all || (!rd[10] && rd[9:0] > 10'd3);
    wire        rp_one = !dn && rp_pc && el0;
    wire        rp_bst = !dn && rp_pc && (rp_all || (!rd[10] && rd[9:0] >= BURST + 10'd2));
    wire        rp_more = cr && !dn && rp_pc && (rp_acc ? (ma != WPL - 1 && !cn_end && el1) : el0);
    // urgent from 160 clocks before the panel reads the word (at clock 4 ma, of the next line: + P_H)
    wire        rp_u_nx = !dn && (ah ? !rd[10] && rd[9:0] >= (P_H - 160) / 4 : !rd[10] || rd[9:0] >= 10'd984);
    wire        vld_c = pl < V_ACTIVE && rp_ok && mem_ok;
    wire        vld_n = pl_nx < V_ACTIVE && rp_ok && mem_ok;
    wire        miss_r = pc_0 && !dn && !ah;                        // (the line just shown was short)
    wire        miss_s = x == 12'd0 && y < V_ACTIVE && mem_ok && s_run;    // (the line before not all stored)
    always @(posedge clk) begin                     // (the RAM alone in its block: Gowin infers a block RAM)
        if (m_rvalid) mem[rb] <= m_rdata;
        rdq <= mem[ra];
    end

    always @(posedge clk) begin
        if (de && !x[0]) lo <= px565;
        if (f0) begin
            wsel <= !wsel;
            rp_ok <= w_ok;                          // (the frame just stored is shown from now)
            w_ok <= mem_ok;
            late <= {late_r, late_s};
            late_r <= 4'd0;
            late_s <= 4'd0;
        end else begin
            if (miss_r && late_r != 4'hF) late_r <= late_r + 1'b1;
            if (miss_s && late_s != 4'hF) late_s <= late_s + 1'b1;
        end
        rp_u <= rp_u_nx;
        st_u <= st_u_nx;
        m_urg <= rp_u_nx || st_u_nx;
        // the store: each live line's words, as they are written, to buffer wsel + y x 512
        s_val <= s_rd;                              // (sq holds word bp_nx: offered from the next clock)
        if (cs && !s_rd && (s_cap || !s_all))
            cs <= 1'b0;                             // (caught up with the writes, or BURST words sent)
        bp <= bp_nx;
        if (s_acc) begin
            if (bp == WPL - 1) begin s_run <= 1'b0; cs <= 1'b0; end
        end
        // the replay
        if (cr) begin cr <= rp_more; end
        if (rp_acc) begin ma <= (ma == WPL - 1) ? 9'd0 : ma + 1'b1; end
        if (m_rvalid) rb <= (rb == WPL - 1) ? 9'd0 : rb + 1'b1;
        // the port idle: the next chunk (an urgent one first; else the replay, which keeps the panel's line ahead)
        cn <= cn + {5'd0, m_req && m_ready};
        if (!cs && !cr) begin
            cn <= 6'd0;
            if (rp_u && rp_one)      begin cr <= 1'b1; end
            else if (st_u && st_one) begin cs <= 1'b1; end
            else if (rp_bst)         begin cr <= 1'b1; end
            else if (st_bst)         begin cs <= 1'b1; end
        end
        // the panel line's turn: the line fetched ahead becomes this one; a whole one moves on to the next
        if (pc_0) begin
            if (dn) begin rl <= pl_nx[8:0]; ah <= 1'b1; dn <= !vld_n; end
            else if (ah) ah <= 1'b0;
            else begin rl <= pl[8:0]; dn <= !vld_c; end            // (short: on to the line now shown)
        end else if (rp_wrap) begin
            if (ah) dn <= 1'b1;
            else begin rl <= pl_nx[8:0]; ah <= 1'b1; dn <= !vld_n; end
        end
        // a new line to store
        if (x == 12'd0 && y < V_ACTIVE && mem_ok) begin
            s_run <= 1'b1; s_val <= 1'b0; cs <= 1'b0; bp <= 9'd0; sl <= y[8:0];
        end
        if (rst || !mem_ok) begin
            s_run <= 1'b0; s_val <= 1'b0; cs <= 1'b0; cr <= 1'b0; rp_ok <= 1'b0; w_ok <= 1'b0;
            ma <= 9'd0; rb <= 9'd0; ah <= 1'b1; dn <= 1'b1;
        end
    end
    assign m_req   = s_val || cr;
    assign m_we    = s_val;
    assign m_addr  = BASE | {2'd0, s_val ? wsel : !wsel, s_val ? sl : rl, s_val ? bp : ma};
    assign m_wdata = sq;

    // ---- the panel's signals ----
    reg  [31:0] qw = 32'd0;                         // the panel's word
    reg         psel = 1'b0, pslot_d = 1'b0;
    reg         ph = 1'b0;                          // (the pixel's second clock)
    reg         act = 1'b0, dark = 1'b0, hs_n = 1'b1, vs_n = 1'b1;
    // (from line pl, the line it leads into being pl + 1: VS starts 23 lines before the end of this panel frame)
    wire [9:0]  pf_n = pf ? P_V - VP : VP;          // (its lines)
    wire        vs_nx = pl == pf_n - 10'd24 || pl == pf_n - 10'd23 || pl == pf_n - 10'd22;
    wire [15:0] q = psel ? qw[31:16] : qw[15:0];
    always @(posedge clk) begin
        pslot_d <= pc[1:0] == 2'b00;                // (the panel's read slot: rdq holds word pc / 4 a clock later)
        if (pslot_d) qw <= rdq;
        psel <= pc[1];
        ph   <= pc[0];                              // (q holds pixel pc / 2 once pc is odd)
        act  <= pc < 12'd1600 && pl < V_ACTIVE;
        dark <= !rp_ok;
        hs_n <= !(pc >= 2 * HS_AT && pc < 2 * (HS_AT + HS_W));
        if (pc == 2 * HS_AT)                        // (at HS: for the line it leads into)
            vs_n <= !vs_nx;
        lcd_bl <= on;
        if (rst) begin
            lcd_dclk <= 1'b0;
            lcd_de <= 1'b0;
        end else if (ph) begin                      // a pixel's data, with DCLK rising
            lcd_dclk <= 1'b1;
            lcd_de <= act;
            lcd_hs <= hs_n;
            lcd_vs <= vs_n;
            lcd_r  <= (act && !dark) ? q[15:11] : 5'd0;
            lcd_g  <= (act && !dark) ? q[10:5]  : 6'd0;
            lcd_b  <= (act && !dark) ? q[4:0]   : 5'd0;
        end else
            lcd_dclk <= 1'b0;                       // (falling mid-pixel: the panel takes the data)
    end
endmodule
