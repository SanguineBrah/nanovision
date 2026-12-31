// The 720p build's SDRAM controller: sdram.v's pins, timing and address tiling, for two streams at once --
//
//   A   the other clients' words, behind sdram_cdc.v (as sdram.v: req / we / addr / wdata / wm until ready; reads
//       come back in order on rd_valid)
//   B   the frame store's chunks (hd_out.v): 128 words inside one SDRAM row, on this clock, into or out of its buffers
//
// The frame store moves more words than all the others together. A comes at most a word a pixel clock (3 of 4 clocks
// here) and waits at every row change; B's words go into the clocks A leaves -- between its words, during its
// PRECHARGE / ACTIVATE waits (another bank's row stays readable) -- so the replay costs A almost nothing.
//
// Each clock issues one command, the first of these that is legal:
//   open the row of A's first request, then of A's second (while the first one's words, or B's, still go)
//   B's word, when B is urgent                      (c_urg: its deadline is near; it keeps its bank from A)
//   A's word
//   B's word                                        (not a read among A's writes: each read -> write turn costs 5 clocks)
//   open B's row                                    (when neither of A's requests wants its bank)
// The banks run on timers of their own (tRCD, tRAS, tWR, tRP a bank; tRRD between ACTIVATEs).
//
//   B's commands  c_tog flips once c_we / c_base / c_buf are set (pixel side); they hold until c_done has flipped too
//   c_we 0        replay: 128 words from c_base x 128 into the ring's chunk c_buf (ring_*: its write port)
//   c_we 1        store: 128 words from the line buffer's chunk c_buf (sm_*: its read port, a clock's latency)
// c_done flips when a replay's last word is in the ring, or a store's last word is taken.
// c_base is a physical address: {row[10:0], bank[1:0], col[7]}.
`default_nettype none
module sdram_fs #(
    parameter T_INIT_CYCLES = 30000,    // (99 MHz, 10.1 ns: as sdram.v's in top.v)
    parameter T_RFC = 7,
    parameter T_REFI = 1400
) (
    input  wire        clk,
    input  wire        clk_o,
    input  wire        rst,
    input  wire [2:0]  rd_sel,
    // A
    input  wire        req,
    input  wire        we,
    input  wire [20:0] addr,
    input  wire [31:0] wdata,
    input  wire [3:0]  wm,
    output wire        ready,
    output wire        rd_valid,
    output wire [31:0] rd_data,
    output reg         init_done = 1'b0,
    // B
    input  wire        c_tog,
    input  wire        c_we,
    input  wire [13:0] c_base,
    input  wire [2:0]  c_buf,
    input  wire        c_urg,
    output reg         c_done = 1'b0,
    output wire        sm_en,
    output wire [9:0]  sm_addr,
    input  wire [31:0] sm_q,
    output wire        ring_we,
    output wire [9:0]  ring_addr,
    // the pins
    output wire        O_sdram_clk,
    output wire        O_sdram_cke,
    output wire        O_sdram_cs_n,
    output wire        O_sdram_ras_n,
    output wire        O_sdram_cas_n,
    output wire        O_sdram_wen_n,
    output wire [3:0]  O_sdram_dqm,
    output wire [10:0] O_sdram_addr,
    output wire [1:0]  O_sdram_ba,
    inout  wire [31:0] IO_sdram_dq
);
    // tRCD 2, tRP 2, tRAS 5, tWR 2, tRRD 2, CL 2 (clocks at 99 MHz): built into the timers below
    localparam [3:0] C_NOP = 4'b0111, C_ACT = 4'b0011, C_RD = 4'b0101, C_WR = 4'b0100,
                     C_PRE = 4'b0010, C_REF = 4'b0001, C_MRS = 4'b0000;
    localparam OD = 2;                   // (the pins' delay: sdram_pins)
    reg  [3:0]  cmd = C_NOP;
    reg  [10:0] sd_a = 11'd0;
    reg  [1:0]  sd_ba = 2'd0;
    reg  [3:0]  dqm_r = 4'd0;
    reg  [31:0] dq_out = 32'd0;
    reg         dq_oe = 1'b0;
    sdram_pins u_pins (
        .clk(clk), .clk_o(clk_o), .cmd(cmd), .sd_a(sd_a), .sd_ba(sd_ba), .dqm_r(dqm_r), .dq_out(dq_out), .dq_oe(dq_oe),
        .rise(rd_sel[2]), .rd_data(rd_data),
        .O_sdram_clk(O_sdram_clk), .O_sdram_cke(O_sdram_cke), .O_sdram_cs_n(O_sdram_cs_n), .O_sdram_ras_n(O_sdram_ras_n),
        .O_sdram_cas_n(O_sdram_cas_n), .O_sdram_wen_n(O_sdram_wen_n), .O_sdram_dqm(O_sdram_dqm), .O_sdram_addr(O_sdram_addr),
        .O_sdram_ba(O_sdram_ba), .IO_sdram_dq(IO_sdram_dq));

    // ---- the reads in flight: pa / pb [k]: A's / B's READ went k + 1 clocks ago
    reg  [7:0]  pa = 8'd0, pb = 8'd0, lat_oh = 8'd0;
    always @(posedge clk) lat_oh <= 8'd4 << (rd_sel[1:0] + OD);            // (as sdram.v)
    assign rd_valid = |(pa & lat_oh);
    assign ring_we  = |(pb & lat_oh);

    // ---- the banks
    reg  [3:0]  open = 4'd0;             // a row is open (from its ACTIVATE on)
    reg  [3:0]  col_ok = 4'd0;           // ... and tRCD has passed
    reg  [10:0] row [0:3];
    // (the last clock's command goes into the timers a clock later, from registers; for that clock its bank is known by abk)
    reg  [1:0]  abk = 2'd0;              // the last command's bank
    reg         rrd = 1'b0;              // it was an ACTIVATE (tRRD: no other this clock)
    reg         lp = 1'b0;               //  a PRECHARGE (tRP: its bank waits this clock)
    reg         lb = 1'b0;               //  an ACTIVATE or a WRITE (no PRECHARGE of its bank this clock; tWR's one)
    reg  [2:0]  no_pre0 = 3'd0, no_pre1 = 3'd0, no_pre2 = 3'd0, no_pre3 = 3'd0;   // tRAS: clocks still to wait (shifted out)
    reg  [3:0]  rd_w = 4'd0;             // clocks a WRITE must still wait after a READ (the bus; shifted out)
    wire        wr_ok = !rd_w[0];
    wire [3:0]  pre_ok = {!no_pre3[0] && !(lb && abk == 2'd3), !no_pre2[0] && !(lb && abk == 2'd2),
                          !no_pre1[0] && !(lb && abk == 2'd1), !no_pre0[0] && !(lb && abk == 2'd0)};

    // ---- A's queue: two requests {wm, we, row, bank, col, wdata}
    reg  [57:0] q0 = 58'd0, q1 = 58'd0;
    reg         v0 = 1'b0, v1 = 1'b0;
    reg         h0 = 1'b0, h1 = 1'b0;    // their rows are open and ready for a READ / WRITE
    reg         same = 1'b0;             // both in one bank
    wire        w0 = q0[53];
    wire [10:0] r0 = q0[52:42], r1 = q1[52:42];
    wire [1:0]  b0 = q0[41:40], b1 = q1[41:40];
    wire [20:0] pad = {addr[20:14], addr[8:5], addr[13], addr[4], addr[12:9], addr[3:0]};   // (sdram.v's TILE 1)
    wire [10:0] rn = pad[20:10];
    wire [1:0]  bn = pad[9:8];
    assign ready = !(v0 && v1);
    wire        push = req && ready;

    // ---- B's chunk
    (* ASYNC_REG = "TRUE" *) reg t1 = 1'b0, t2 = 1'b0, u1 = 1'b0, u2 = 1'b0;
    reg         tq = 1'b0;               // the last command taken
    reg         bv = 1'b0;               // a chunk has words to go
    reg         hb = 1'b0;               // its row is open and ready
    reg  [6:0]  cnt = 7'd0, ret = 7'd0;  // the word to go; the word coming back
    wire [10:0] rb = c_base[13:3];
    wire [1:0]  bb = c_base[2:1];
    reg         aw = 1'b0;               // A is writing (its last word was a write, within 8 clocks)
    reg  [2:0]  awc = 3'd0;
    reg         bu = 1'b0;               // urgent

    // ---- refresh
    reg  [$clog2(T_REFI)-1:0] refi = 0;
    reg         ref_due = 1'b0;
    reg  [3:0]  wait_n = 4'd0;           // (refresh, power-up: NOPs before the next command)
    reg  [$clog2(T_INIT_CYCLES + 1)-1:0] init_cnt = 0;
    reg  [3:0]  init_step = 4'd0;

    // ---- the choice
    wire        go   = init_done && !ref_due && wait_n == 4'd0;
    wire        b_c  = bv && hb && (!c_we || wr_ok);                         // B's word can go
    wire        hold = bu && bv;                                             // (an urgent B keeps its bank)
    wire        a_c  = v0 && h0 && (w0 ? wr_ok : !(hold && c_we && hb));     // A's (no more reads before an urgent store)
    wire        n0   = v0 && !h0 && !(hold && b0 == bb);                     // A's first needs its row
    wire        n1   = v1 && !h1 && !same && !(hold && b1 == bb);
    wire        nb   = bv && !hb && (bu || !(v0 && b0 == bb) && !(v1 && b1 == bb));
    wire        p0 = n0 && open[b0] && pre_ok[b0], a0 = n0 && !open[b0] && !(lp && abk == b0) && !rrd;
    wire        p1 = n1 && open[b1] && pre_ok[b1], a1 = n1 && !open[b1] && !(lp && abk == b1) && !rrd;
    wire        pp = nb && open[bb] && pre_ok[bb], ap = nb && !open[bb] && !(lp && abk == bb) && !rrd;
    wire        s_0  = p0 || a0;
    wire        s_1  = !s_0 && (p1 || a1);
    wire        s_bu = !s_0 && !s_1 && bu && (b_c || pp || ap);
    wire        s_a  = !s_0 && !s_1 && !s_bu && a_c;
    wire        s_b  = !s_0 && !s_1 && !s_bu && !s_a && (b_c && (c_we || !aw && !(v0 && w0)) || pp || ap);
    wire        sb   = s_bu || s_b;
    wire        a_go = go && s_a;                                            // A's word goes
    wire        b_go = go && sb && b_c;                                      // B's
    wire        do_p = go && (sb ? pp : s_0 ? p0 : s_1 && p1);
    wire        do_a = go && (sb ? ap : s_0 ? a0 : s_1 && a1);
    wire [1:0]  kb = sb ? bb : s_1 ? b1 : b0;
    wire [10:0] kr = sb ? rb : s_1 ? r1 : r0;
    wire        prea = init_done && ref_due && wait_n == 4'd0 && open != 4'd0 && (&(pre_ok | ~open));

    // a row flag's next value: set the clock after the row's ACTIVATE (col_ok's timing), cleared with its PRECHARGE
    function upd; input old; input [1:0] bk; input [10:0] rw; input pall, pr, ac; input [1:0] pbk, cbk; input [10:0] cr;
        upd = (pall || pr && bk == pbk) ? 1'b0 : (ac && bk == cbk) ? (rw == cr) : old;
    endfunction
    wire hn_c = col_ok[bn] && row[bn] == rn;
    wire h0u = upd(h0, b0, r0, prea, do_p, rrd, kb, abk, row[abk]);
    wire h1u = upd(h1, b1, r1, prea, do_p, rrd, kb, abk, row[abk]);
    wire hnu = upd(hn_c, bn, rn, prea, do_p, rrd, kb, abk, row[abk]);
    wire hbu = upd(bv ? hb : (col_ok[bb] && row[bb] == rb), bb, rb, prea, do_p, rrd, kb, abk, row[abk]);

    wire [6:0] cnt_nx = cnt + {6'd0, b_go};
    // the line buffer is read only while a store runs, from the clock before its first word: c_buf comes from the pixel
    // clock, and a block RAM whose address changes at an enabled clock edge can lose the word there
    assign sm_en = c_we && (bv || t2 != tq);
    assign sm_addr = {c_buf, cnt_nx};
    assign ring_addr = {c_buf, ret};
    integer i;
    initial for (i = 0; i < 4; i = i + 1) row[i] = 11'd0;

    always @(posedge clk) begin
        // A's queue
        if (a_go) begin
            q0 <= q1; h0 <= h1u; v0 <= v1;
            if (!v1) begin q0 <= {wm, we, pad, wdata}; h0 <= hnu; v0 <= push; end
            else v1 <= 1'b0;                                                 // (both full: no push this clock)
        end else begin
            h0 <= h0u; h1 <= h1u;
            if (push) begin
                if (!v0) begin q0 <= {wm, we, pad, wdata}; h0 <= hnu; v0 <= 1'b1; end
                else begin q1 <= {wm, we, pad, wdata}; h1 <= hnu; v1 <= 1'b1; same <= bn == b0; end
            end
        end
        // B's chunk
        {t2, t1} <= {t1, c_tog};
        {u2, u1} <= {u1, c_urg};
        bu <= u2;
        hb <= hbu;
        cnt <= cnt_nx;                                                       // (128 words: back at 0)
        if (!bv && t2 != tq) begin bv <= 1'b1; tq <= t2; end
        if (b_go && cnt == 7'd127) begin bv <= 1'b0; if (c_we) c_done <= tq; end
        if (ring_we) begin ret <= ret + 1'b1; if (ret == 7'd127) c_done <= tq; end
        if (a_go) begin aw <= w0; awc <= 3'd0; end
        else if (awc == 3'd7) aw <= 1'b0;
        else awc <= awc + 1'b1;
        // the banks' timers
        rrd <= do_a; lp <= do_p; lb <= do_a || (sb ? b_go && c_we : a_go && w0); abk <= kb;
        no_pre0 <= (rrd && abk == 2'd0) ? 3'b111 : {1'b0, no_pre0[2:1]};
        no_pre1 <= (rrd && abk == 2'd1) ? 3'b111 : {1'b0, no_pre1[2:1]};
        no_pre2 <= (rrd && abk == 2'd2) ? 3'b111 : {1'b0, no_pre2[2:1]};
        no_pre3 <= (rrd && abk == 2'd3) ? 3'b111 : {1'b0, no_pre3[2:1]};
        if (rrd) col_ok[abk] <= 1'b1;
        rd_w <= {1'b0, rd_w[3:1]};
        pa <= {pa[6:0], a_go && !w0}; pb <= {pb[6:0], b_go && !c_we};
        // the command
        cmd <= C_NOP; dqm_r <= 4'd0; dq_oe <= 1'b0;
        sd_ba <= kb;
        sd_a <= (do_a) ? kr : sb ? {3'b000, c_base[0], cnt} : {3'b000, q0[39:32]};
        dq_out <= sb ? sm_q : q0[31:0];
        if (a_go || b_go) begin
            if (sb ? c_we : w0) begin
                cmd <= C_WR; dq_oe <= 1'b1; if (!sb) dqm_r <= q0[57:54];
            end else begin cmd <= C_RD; rd_w <= 4'b1111; end                 // (a WRITE 5 clocks later at the earliest)
        end
        if (do_p) begin cmd <= C_PRE; sd_a <= 11'h000; open[kb] <= 1'b0; col_ok[kb] <= 1'b0; end
        if (do_a) begin cmd <= C_ACT; open[kb] <= 1'b1; row[kb] <= kr; end
        // refresh: every row closed first
        refi <= refi + 1'b1;
        if (refi == T_REFI - 1) begin refi <= 0; ref_due <= 1'b1; end
        if (wait_n != 4'd0) wait_n <= wait_n - 1'b1;
        if (init_done && ref_due && wait_n == 4'd0) begin
            if (open == 4'd0) begin
                if (!lp) begin cmd <= C_REF; ref_due <= 1'b0; wait_n <= T_RFC - 1; end
            end else if (prea) begin cmd <= C_PRE; sd_a <= 11'h400; open <= 4'd0; col_ok <= 4'd0; wait_n <= 4'd1; end
        end
        // power-up: wait, PRECHARGE ALL, 8 x AUTO REFRESH, MODE REGISTER SET (BL 1, CL 2; burst writes, sequential)
        if (!init_done) begin
            ref_due <= 1'b0;
            if (init_cnt != T_INIT_CYCLES) init_cnt <= init_cnt + 1'b1;
            else if (wait_n == 4'd0) begin
                init_step <= init_step + 1'b1;
                if (init_step == 4'd0) begin cmd <= C_PRE; sd_a <= 11'h400; wait_n <= 4'd1; end
                else if (init_step <= 4'd8) begin cmd <= C_REF; wait_n <= T_RFC - 1; end
                else if (init_step == 4'd9) begin cmd <= C_MRS; sd_ba <= 2'b00; sd_a <= 11'b0000_010_0_000; wait_n <= 4'd1; end
                else init_done <= 1'b1;
            end
        end
        if (rst) begin
            v0 <= 1'b0; v1 <= 1'b0; h0 <= 1'b0; h1 <= 1'b0; bv <= 1'b0; cnt <= 7'd0; ret <= 7'd0;
            init_done <= 1'b0; init_cnt <= 0; init_step <= 4'd0; wait_n <= 4'd0; open <= 4'd0; col_ok <= 4'd0; ref_due <= 1'b0;
        end
    end
    // synthesis translate_off
    always @(posedge clk) if (init_done && !rst) begin
        if (v0 && h0 != (col_ok[b0] && row[b0] == r0)) $display("SDRAM ROW FLAG MISMATCH A0 at %0t", $time);
        if (v1 && h1 != (col_ok[b1] && row[b1] == r1)) $display("SDRAM ROW FLAG MISMATCH A1 at %0t", $time);
        if (bv && hb != (col_ok[bb] && row[bb] == rb)) $display("SDRAM ROW FLAG MISMATCH B at %0t", $time);
        if (v1 && same != (b0 == b1)) $display("SDRAM BANK FLAG MISMATCH at %0t", $time);
    end
    // synthesis translate_on
endmodule
`default_nettype wire
