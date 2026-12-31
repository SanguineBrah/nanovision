// 720p output (build.tcl hd720): the finished picture to HDMI as 1280 x 720 at 60 Hz, in the engine's own clock domain.
//
// The picture is composed exactly as the HDMI build's (1920 x 1080 over 2200 x 1125 clocks at 74.25 MHz, ~30 Hz: the
// same grid, programs and brain) and scaled to 1280 x 720 on its way into the SDRAM: each 3 x 3 pixels become 2 x 2,
// the first of each three pixels (lines) taken as it is and the other two averaged -- samples at exactly 0 and 1.5,
// so the smoothed picture is resampled without a shift, and a one-pixel line still shows (at half strength at worst).
// The stored picture (two RGB565 pixels a word, 640 words a line) goes into one of two frame buffers (BASE0, BASE1),
// while the output -- standard 720p60 timing (CEA-861 VIC 4: 1650 x 750, P_H x P_V = 1650 x 1500 per content frame, the
// same length, resynchronised at each content frame) -- shows the other buffer TWICE, both refreshes from the SDRAM, so
// they cannot differ. The buffers swap at each content frame: the output shows the frame finished one frame earlier
// (33 ms later).
//
// In the SDRAM a picture is one run of 3600 chunks of 128 words (5 a line), each inside one SDRAM row; store and replay
// both go through it in order, a chunk at a time, through sdram_fs.v on the SDRAM's own clock:
// The store: of each three picture lines L0 L1 L2, L0 makes output line 2k and (L1 + L2) / 2 line 2k + 1. A line's
// words (each from three pixels) are written into smem (640 x 32) as they are made; L1's stay there, and L2 reads each
// back (smem's second port) to average with its own before writing the result over it. A chunk of L0's or L2's words is
// sent once whole; it must be gone before the next line's writes come to it (~1800 clocks).
// The replay: a ring of 8 chunks (two block RAMs), filled ahead of the output -- in the clocks the picture fetch leaves
// free, so it can stand back while a fetch runs.
// One command is out at a time. It is urgent (served before the other clients) once the output has less than 2 whole
// chunks ahead of it, or a chunk to store is about to be written over -- in both cases with two chunks' time to spare;
// otherwise its words go into the clocks the other clients leave free. A word shown before it came
// (counted once a line) or a chunk overwritten before it was sent is counted (late: status, should stay 0).
//
// RGB565 through a 2 x 2 ordered dither in the output's pixel grid (no banding on slow gradients; L1's held pixels
// rounded instead, dithered once averaged), widened back to 8 bits a channel by repeating the top bits. Without the
// SDRAM (not yet ready, or taken over by the memory test / calibration), or before a whole frame is stored, the
// picture is black (the output timing runs on: the sink keeps its lock).
// The output's x / y / de / hs / vs and pixel are aligned with each other (hdmi_tx.v takes them as one).
`default_nettype none
module hd_out #(
    parameter H_TOTAL  = 2200,          // the engine's (composition's) clocks a line
    parameter V_ACTIVE = 1080,          // the picture's lines (3 for every 2 stored)
    parameter V_TOTAL  = 1125,          // the engine's lines a content frame
    parameter P_H      = 1650,          // the output line (CEA 720p60)
    parameter P_HA     = 1280,
    parameter P_HFP    = 110,
    parameter P_HS     = 40,
    parameter P_V      = 1500,          // the output's lines a content frame: two output frames (P_H x P_V = H_TOTAL x V_TOTAL)
    parameter P_VA     = 720,
    parameter P_VFP    = 5,
    parameter P_VS     = 5,
    parameter [20:0] BASE0 = 21'h080000,   // the stored pictures (SDRAM words, whole chunks; 460 800 each)
    parameter [20:0] BASE1 = 21'h110000
) (
    input  wire        clk,
    input  wire        rst,
    input  wire [11:0] x,               // the finished picture (1920 x 1080): coordinates (counting through blanking)
    input  wire [11:0] y,
    input  wire        de,
    input  wire [7:0]  r,
    input  wire [7:0]  g,
    input  wire [7:0]  b,
    // the stored pictures: chunk commands to sdram_fs.v, and the two buffers' ports on its clock
    input  wire        mem_ok,
    input  wire        hold,            // no new command (calibration takes the SDRAM)
    output wire        idle,            // none out
    output reg  [7:0]  late = 8'd0,     // last content frame: [7:4] output lines short, [3:0] chunks not stored (each <= 15; should be 0)
    output reg         c_tog = 1'b0,
    output reg         c_we = 1'b0,
    output reg  [13:0] c_base = 14'd0,
    output reg  [2:0]  c_buf = 3'd0,
    output reg         c_urg = 1'b0,
    input  wire        c_done,
    input  wire        clk_sd,
    input  wire        sm_en,
    input  wire [9:0]  sm_addr,
    output reg  [31:0] sm_q,
    input  wire        ring_we,
    input  wire [9:0]  ring_addr,
    input  wire [31:0] ring_wd,
    // the output (to hdmi_tx.v)
    output reg  [11:0] o_x = 12'd0,
    output reg  [11:0] o_y = 12'd0,
    output reg         o_de = 1'b0,
    output reg         o_hs = 1'b0,
    output reg         o_vs = 1'b0,
    output reg  [7:0]  o_r = 8'd0,
    output reg  [7:0]  o_g = 8'd0,
    output reg  [7:0]  o_b = 8'd0
);
    localparam VP  = P_V / 2;                       // an output frame's lines (750)

    function [7:0] dith; input [7:0] v; input [2:0] t; reg [8:0] s; begin
        s = {1'b0, v} + {6'd0, t};
        dith = s[8] ? 8'hFF : s[7:0];
    end endfunction
    function [7:0] avg8; input [7:0] a, c; reg [8:0] s; begin s = {1'b0, a} + {1'b0, c} + 9'd1; avg8 = s[8:1]; end endfunction
    function [23:0] avg24; input [23:0] a, c; begin
        avg24 = {avg8(a[23:16], c[23:16]), avg8(a[15:8], c[15:8]), avg8(a[7:0], c[7:0])};
    end endfunction
    // to RGB565: od[2] 0 -- a 2 x 2 ordered dither (0 2 / 3 1, in quarters of a step) at the output pixel's x, y
    // parities od[0], od[1]; od[2] 1 -- rounded (L1's held pixels: dithered once averaged with L2's)
    function [15:0] to565; input [23:0] c; input [2:0] od; reg [1:0] bay; reg [7:0] dr, dg, db; begin
        bay = {od[0] ^ od[1], od[1]};
        dr = dith(c[23:16], od[2] ? 3'd4 : {bay, 1'b0});
        dg = dith(c[15:8],  od[2] ? 3'd2 : {1'b0, bay});
        db = dith(c[7:0],   od[2] ? 3'd4 : {bay, 1'b0});
        to565 = {dr[7:3], dg[7:2], db[7:3]};
    end endfunction
    function [23:0] from565; input [15:0] q; begin
        from565 = {q[15:11], q[15:13], q[10:5], q[10:9], q[4:0], q[4:2]};
    end endfunction

    // ---- the output's own timing: pc (clock of the output line), pl (the output line, in its output frame) ----
    // Set at each content frame's start to the line BEFORE line 0, so the fetch of output line 0 (during that line)
    // comes after the buffers have swapped. (The two frames are the same length: a no-op once running.)
    reg  [11:0] pc = 12'd0;
    reg  [11:0] pl = VP - 1;
    reg         pre = 1'b1;                         // (the blank line before line 0)
    wire        f0 = x == 12'd0 && y == 12'd0;      // (the content frame's start)
    wire [11:0] pl_nx = (pl == VP - 1) ? 12'd0 : pl + 1'b1;     // (the next one)
    always @(posedge clk) begin
        if (f0) begin
            pc <= 12'd0; pl <= VP - 1; pre <= 1'b1;
        end else if (pc == P_H - 1) begin
            pc <= 12'd0; pl <= pl_nx;
            pre <= pl_nx == VP - 1;
        end else pc <= pc + 1'b1;
    end

    wire        act = pc < P_HA && pl < P_VA;       // (the output showing pixels)

    // ---- the two frame buffers ----
    reg         wsel = 1'b0;                        // the buffer being stored; the output shows the other
    reg         w_ok = 1'b0;                        // this frame's store has had the SDRAM throughout
    reg         rp_ok = 1'b0;                       // the shown buffer is a whole stored frame

    // ---- the scaler: of each three pixels a (kept), b, c (averaged); of each three lines lp 0 (kept), 1 (held), 2
    //      (averaged with the held) ----
    reg  [1:0]  hp = 2'd0;                          // the next pixel's place in its three
    reg  [9:0]  m = 10'd0;                          // the word being made (of the line's 640)
    reg  [1:0]  lp = 2'd0;                          // this line's place in its three
    wire [1:0]  hph = (x == 12'd0) ? 2'd0 : hp;
    wire [1:0]  lpn = (y == 12'd0 || lp == 2'd2) ? 2'd0 : lp + 1'b1;      // (at x 0: the new line's)
    wire [23:0] pix = {r, g, b};
    reg  [23:0] pa = 24'd0, pb = 24'd0;
    reg  [23:0] w0 = 24'd0, w1 = 24'd0;             // a made word's two pixels (a; (b + c) / 2)
    reg  [23:0] h0 = 24'd0, h1 = 24'd0;             // (L2: L1's, read back)
    reg         wv = 1'b0;                          // (the word to be written: wm, of line phase wl)
    reg  [9:0]  wm = 10'd0;
    reg  [1:0]  wl = 2'd0;
    reg  [31:0] qa;                                 // (smem's second port: its read register)
    wire [23:0] v0 = (wl == 2'd2) ? avg24(w0, h0) : w0;
    wire [23:0] v1 = (wl == 2'd2) ? avg24(w1, h1) : w1;
    wire [2:0]  od = (wl == 2'd1) ? 3'b100 : {1'b0, wl[1], 1'b0};       // (L1 rounded; L0 even lines, L2 odd)
    wire [31:0] wd = {to565(v1, od | {2'b00, wl != 2'd1}), to565(v0, od)};
    wire [9:0]  pa_addr = wv ? wm : m;              // (written the clock after a word's last pixel; read at its second)

    // ---- the line buffer: the scaler's write / read-back, and the store's read on the SDRAM's clock ----
    reg  [31:0] smem [0:1023];
    always @(posedge clk) begin
        if (wv) smem[pa_addr] <= wd;
        else qa <= smem[pa_addr];                   // (a read only while not writing: the block RAM's normal mode)
    end
    always @(posedge clk_sd) if (sm_en) sm_q <= smem[sm_addr];

    // ---- the ring: filled on the SDRAM's clock, a word read every 2 pixels ----
    reg  [31:0] mem [0:1023];
    reg  [31:0] rdq;                                // (the RAM's read register)
    reg  [9:0]  rw = 10'd0;                         // the word shown next
    always @(posedge clk_sd) if (ring_we) mem[ring_addr] <= ring_wd;
    always @(posedge clk) rdq <= mem[rw];

    // ---- the chunks ----
    reg         done_1 = 1'b0, done_2 = 1'b0;       // (c_done across)
    reg         busy = 1'b0;                        // a command is out
    assign      idle = !busy;
    wire        fin = busy && done_2 == c_tog;      // (it is done)
    // the store
    reg         s_on = 1'b0;                        // this frame is being stored (from its start; else not at all)
    reg  [3:0]  sp = 4'd0;                          // chunks whole in smem, not yet sent
    reg  [2:0]  sb = 3'd0;                          // the next one's place in smem (0 .. 4)
    reg  [13:0] sa = 14'd0;                         // its place in the SDRAM
    wire        s_new = wv && wl != 2'd1 && wm[6:0] == 7'd127 && s_on;   // (a chunk of L0's / L2's made)
    wire        s_fin = fin && c_we;
    wire        s_hit = wv && wm[6:0] == 7'd0 && sp != 4'd0 && sb == wm[9:7];   // (written over before it was sent)
    // urgent: the next line's words reach its place within ~400 clocks (they are at chunk m[9:7]), or 4 wait
    wire        s_u = sp >= 4'd4 || (sb >= m[9:7] && {1'b0, sb} <= {1'b0, m[9:7]} + 4'd2) || y >= V_ACTIVE;
    // the replay
    reg         r_on = 1'b0;                        // an output frame is being fetched
    reg  [3:0]  ah = 4'd0;                          // chunks of the ring asked for, or there (0 .. 8)
    reg  signed [4:0] vd = 5'sd0;                   // chunks whole in the ring and not yet shown (< 0: behind)
    reg  [2:0]  rb = 3'd0;                          // the next one's place in the ring
    reg  [13:0] ra = 14'd0;                         // its place in the SDRAM
    reg         r_short = 1'b0;                     // (this output line had a word too late: counted once)
    wire        r_fin = fin && !c_we;
    wire        r_go = pc == 12'd0 && pre && rp_ok && mem_ok;   // (the blank line before line 0: a clock after the swap)
    wire        r_end = pc == 12'd0 && pl == P_VA;
    wire        r_use = act && pc[0] && rp_ok;                  // (a word shown)
    wire        r_got = r_use && rw[6:0] == 7'd127;             // (a chunk's last)
    wire        r_u = vd < 5'sd2;                               // (a whole chunk, 344 SDRAM clocks, or less is left)
    wire        r_w = r_on && !ah[3], s_w = sp != 4'd0;         // (chunks wanted)
    wire        pick_r = r_w && (r_u || !s_w || !s_u);
    reg  [3:0]  late_r = 4'd0, late_s = 4'd0;
    localparam [13:0] CB0 = BASE0[20:7], CB1 = BASE1[20:7];

    always @(posedge clk) begin
        // the scaler
        wv <= 1'b0;
        if (de) begin
            hp <= (hph == 2'd2) ? 2'd0 : hph + 1'b1;
            if (x == 12'd0) m <= 10'd0;
            else if (hph == 2'd2) m <= m + 1'b1;
            if (hph == 2'd0) pa <= pix;
            if (hph == 2'd1) pb <= pix;
            if (hph == 2'd2) begin
                w0 <= pa; w1 <= avg24(pb, pix);
                h0 <= from565(qa[15:0]); h1 <= from565(qa[31:16]);   // (read at the word's second pixel)
                wv <= 1'b1; wm <= m; wl <= lp;
            end
        end
        if (x == 12'd0) lp <= lpn;
        // the command: one at a time
        {done_2, done_1} <= {done_1, c_done};
        c_urg <= r_u && r_on || s_u && s_w;
        if (fin) busy <= 1'b0;
        if (!busy && !hold && mem_ok && (pick_r || s_w) && !r_go && !f0) begin
            busy <= 1'b1; c_tog <= !c_tog; c_we <= !pick_r;
            c_base <= pick_r ? ra : sa;
            c_buf <= pick_r ? rb : sb;
            if (pick_r) begin rb <= rb + 1'b1; ra <= ra + 1'b1; end
        end
        // the store's chunks
        sp <= sp + {3'd0, s_new} - {3'd0, s_fin && sp != 4'd0};
        if (s_fin) begin sb <= (sb == 3'd4) ? 3'd0 : sb + 1'b1; sa <= sa + 1'b1; end
        if (s_hit && late_s != 4'hF) late_s <= late_s + 1'b1;
        if (!mem_ok) begin s_on <= 1'b0; w_ok <= 1'b0; end
        // the replay's
        ah <= ah + {3'd0, !busy && !hold && mem_ok && pick_r && !r_go && !f0} - {3'd0, r_got && ah != 4'd0};
        vd <= vd + {4'd0, r_fin} - {4'd0, r_got};
        if (r_use) begin
            rw <= rw + 1'b1;
            if (vd < 5'sd1) r_short <= 1'b1;
        end
        if (pc == P_HA && r_short) begin r_short <= 1'b0; if (late_r != 4'hF) late_r <= late_r + 1'b1; end
        if (r_end || !mem_ok) r_on <= 1'b0;
        if (r_go) begin                             // (nothing is out: the last chunk went ~29 lines ago)
            r_on <= 1'b1; ah <= 4'd0; vd <= 5'sd0; rb <= 3'd0; rw <= 10'd0; ra <= wsel ? CB0 : CB1;
        end
        // a content frame's start: the buffers swap
        if (f0) begin
            wsel <= !wsel;
            rp_ok <= w_ok && sp == 4'd0;            // (the frame just stored is shown from now)
            w_ok <= mem_ok; s_on <= mem_ok;
            sp <= 4'd0; sb <= 3'd0; sa <= wsel ? CB0 : CB1;       // (the buffer stored from now: !wsel)
            late <= {late_r, late_s}; late_r <= 4'd0; late_s <= 4'd0;
        end
        if (rst || !mem_ok) rp_ok <= 1'b0;
    end

    // ---- the output's signals: word rw read at pc (rdq a clock later), the pixel picked and widened a clock
    //      after that: x / y / de / syncs delayed to match (2 clocks) ----
    reg  [11:0] x1 = 12'd0, y1 = 12'd0;
    reg         de1 = 1'b0, hs1 = 1'b0, vs1 = 1'b0, sel1 = 1'b0, dark1 = 1'b1;
    // syncs (positive, CEA 720p): HS from P_HA + P_HFP; VS P_VS lines from P_VA + P_VFP, its edges with HS's
    // leading edge (CEA-861 progressive lines begin there: as video_timing.v)
    wire        hs = pc >= P_HA + P_HFP && pc < P_HA + P_HFP + P_HS;
    wire [11:0] pls = (pc < P_HA + P_HFP) ? pl : pl_nx;
    wire        vs = pls >= P_VA + P_VFP && pls < P_VA + P_VFP + P_VS;
    wire [15:0] q = sel1 ? rdq[31:16] : rdq[15:0];
    always @(posedge clk) begin
        x1 <= pc; y1 <= pl; de1 <= act; hs1 <= hs; vs1 <= vs; sel1 <= pc[0]; dark1 <= !rp_ok;
        o_x <= x1; o_y <= y1; o_de <= de1; o_hs <= hs1; o_vs <= vs1;
        o_r <= (de1 && !dark1) ? {q[15:11], q[15:13]} : 8'd0;
        o_g <= (de1 && !dark1) ? {q[10:5],  q[10:9]}  : 8'd0;
        o_b <= (de1 && !dark1) ? {q[4:0],   q[4:2]}   : 8'd0;
    end
endmodule
`default_nettype wire
