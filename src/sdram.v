// Controller for the GW2AR-18's in-package 64 Mbit SDR SDRAM (2M x 32: 4 banks x 2048 rows x
// 256 columns), clocked from `clk`: the pixel clock (74.25 MHz, 13.47 ns) in a one-clock build, or (sd2x, the
// default build) the SDRAM's own PLL -- 99 MHz with sd100 -- behind sdram_cdc.v's FIFOs.
//
// Word address = {row[10:0], bank[1:0], col[7:0]} after the tiling below. Rows are left open (one per bank) so
// runs of accesses to the same row issue one READ/WRITE per clock; a different row costs PRE + ACT.
// Tiling (TILE): the stored pictures are {buffer, cell row v[8:0], cell column u[8:0]}; mapped straight, every
// picture row is its own SDRAM row, so the geometry engine's steep walks (a new v nearly every cell: kaleido,
// radial, corridors) pay PRE + ACT on almost every read and cut fetches short. TILE 1: an SDRAM row
// holds a 16 x 16-cell tile (col = {v[3:0], u[3:0]}), the four banks a 2 x 2 checkerboard of tiles (bank =
// {v[4], u[4]}), so a 32 x 32 block has one row index in all four banks and a walk in any direction stays in open
// rows. TILE 2: 8 x 32 tiles. A permutation of the address bits, the same for every client: nothing else changes.
// TILE 0: straight.
// Burst length 1, CAS latency CL.
//
// The SDRAM's clock pin is clk_o inverted (clk_o: clk, or in the sd2x build a phase-adjustable copy): commands
// change on the FPGA's rising edge and the SDRAM samples them half a period later. Read data is captured on both
// edges; `rd_sel` chooses which capture and how many clocks after the READ to take it ({rise, latency-2}), so
// it can be calibrated (sdram_cal.v at power-up; sdram_test.v, the memory test, in memtest builds). At 74.25 MHz
// with CL 2 the data is valid from tAC after the SDRAM edge following the READ until tOH after the next one,
// i.e. ~26-36 ns after the command leaves the FPGA: the falling-edge capture 3 clocks after the READ
// (rd_sel = 3'b001) sits in the middle of that window. (The ODDR / IDDR stages below add OD clocks.)
//
// Request interface: hold req/we/addr/wdata until `ready` is high in the same cycle. Requests
// go into a 2-entry queue, so `ready` ("there is room") comes straight from a register and does
// not depend on the address -- keeps the clients' handshake paths short.
// Read data comes back in order on rd_valid/rd_data.
module sdram #(
    parameter T_INIT_CYCLES = 15000,    // > 200 us power-up wait
    parameter CL = 2,                   // CAS latency: 2 at 74.25 or 99 MHz, 3 at 135 MHz
    parameter T_RP = 2, T_RCD = 2, T_RAS = 4, T_WR = 2, T_RFC = 8, T_MRD = 2,   // (clocks; the defaults: 13.47 ns)
    parameter T_REFI = 1000,            // < 15.6 us average refresh interval
    parameter TILE = 1                  // address tiling (above): 0 straight, 1 16 x 16 tiles, 2 8 x 32 tiles
) (
    input  wire        clk,
    input  wire        clk_o,           // the clock for the SDRAM's clock pin: clk, or (99 MHz) a phase-adjustable copy
    input  wire        rst,
    input  wire [2:0]  rd_sel,
    input  wire        req,
    input  wire        we,
    input  wire [20:0] addr,
    input  wire [31:0] wdata,
    input  wire [3:0]  wm,               // write byte mask (1 = byte left unchanged; DQM)
    output wire        ready,
    output wire        rd_valid,
    output wire [31:0] rd_data,
    output reg         init_done = 1'b0,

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
    // timing in clocks (parameters: standard -6/-7 grade SDR SDRAM figures at the clock used)
    localparam T_INIT = T_INIT_CYCLES;
    localparam RD2WR  = CL + 4;         // READ -> WRITE: let the read data clear the bus (6 at CL 2)

    localparam [3:0] C_NOP = 4'b0111, C_ACT = 4'b0011, C_RD = 4'b0101, C_WR = 4'b0100,
                     C_PRE = 4'b0010, C_REF = 4'b0001, C_MRS = 4'b0000;
    reg  [3:0]  cmd = C_NOP;
    reg  [10:0] sd_a = 11'd0;
    reg  [1:0]  sd_ba = 2'd0;
    reg  [3:0]  dqm_r = 4'd0;            // DQM: write byte masks (reads unmasked)
    reg  [31:0] dq_out = 32'd0;
    reg         dq_oe = 1'b0;
    localparam OD = 2;                   // (the ODDRs' delay, clocks: sdram_pins)
    sdram_pins u_pins (
        .clk(clk), .clk_o(clk_o), .cmd(cmd), .sd_a(sd_a), .sd_ba(sd_ba), .dqm_r(dqm_r), .dq_out(dq_out), .dq_oe(dq_oe),
        .rise(rd_sel[2]), .rd_data(rd_data),
        .O_sdram_clk(O_sdram_clk), .O_sdram_cke(O_sdram_cke), .O_sdram_cs_n(O_sdram_cs_n), .O_sdram_ras_n(O_sdram_ras_n),
        .O_sdram_cas_n(O_sdram_cas_n), .O_sdram_wen_n(O_sdram_wen_n), .O_sdram_dqm(O_sdram_dqm), .O_sdram_addr(O_sdram_addr),
        .O_sdram_ba(O_sdram_ba), .IO_sdram_dq(IO_sdram_dq));
    reg [11:0] rd_pipe = 12'd0;            // rd_pipe[k]: a READ was issued k+1 clocks ago
    // read latency as a registered one-hot (rd_sel changes rarely; keeps the adder and the variable
    // index -- which synthesis turned into a LUT RAM -- out of the read-valid path)
    reg  [11:0] lat_oh = 12'd0;
    always @(posedge clk) lat_oh <= (CL == 3 ? 12'd8 : 12'd4) << (rd_sel[1:0] + OD);   // (latency OD + CL + 1 .. OD + CL + 4)
    assign rd_valid = |(rd_pipe & lat_oh);

    // ---------------------------------------------------------------- state
    reg  [3:0]  open = 4'd0;
    reg  [10:0] open_row [0:3];
    reg  [3:0]  ras_ok = 4'hF;           // bank has been active >= T_RAS
    reg  [2:0]  ras_cnt [0:3];
    reg  [3:0]  wait_n = 4'd0;           // NOPs still required before the next command
    reg  [3:0]  since_wr = 4'd15, since_rd = 4'd15;
    reg  [$clog2(T_REFI)-1:0] refi = 0;      // 0 .. T_REFI - 1
    reg         ref_due = 1'b0;
    reg  [$clog2(T_INIT + 1)-1:0] init_cnt = 0;   // 0 .. T_INIT
    reg  [3:0]  init_step = 4'd0;

    // ---------------------------------------------------------------- request queue (2 entries)
    reg  [57:0] q0 = 58'd0, q1 = 58'd0;      // {wm, we, addr, wdata}
    reg         v0 = 1'b0, v1 = 1'b0;
    wire        push = req && ready;
    reg         consume;                     // the head request is issued this cycle
    wire        h_we   = q0[53];
    wire [10:0] a_row  = q0[52:42];
    wire [1:0]  a_bank = q0[41:40];
    wire [7:0]  a_col  = q0[39:32];
    wire [31:0] h_data = q0[31:0];
    // row hit per queued request, registered: the open-row select + 11-bit compare would be the controller's
    // longest path (q0's bank bits -> hit -> the command and address enables: 125-132 MHz). Each entry's flag is
    // computed once when it enters the queue and kept current as banks open and close (an ACT sets it for entries
    // of that bank and row, a PRECHARGE clears it), so the issue decision reads one flip-flop.
    reg         hf0 = 1'b0, hf1 = 1'b0;
    wire        hit    = hf0;
    wire [10:0] q1_row  = q1[52:42];
    wire [1:0]  q1_bank = q1[41:40];
    // the tiling: {row, bank, col} from the client's address (a bit permutation)
    wire [20:0] paddr = (TILE == 1) ? {addr[20:14], addr[8:5], addr[13], addr[4], addr[12:9], addr[3:0]} :
                        (TILE == 2) ? {addr[20:13], addr[8:6], addr[12], addr[5], addr[11:9], addr[4:0]} : addr;
    wire [10:0] n_row   = paddr[20:10];
    wire [1:0]  n_bank  = paddr[9:8];
    wire        can_pre_all = (ras_ok == 4'hF) && since_wr >= T_WR;

    // a READ/WRITE is issued (and the request accepted) this cycle when:
    assign ready = !(v0 && v1);
    always @* consume = init_done && wait_n == 0 && !ref_due && v0 && hit && (!h_we || since_rd >= RD2WR);

    // this cycle's bank-state changes (the same conditions as the command decode below)
    wire go         = init_done && wait_n == 0;
    wire preall_now = go && ref_due && open != 4'd0 && can_pre_all;
    wire act_now    = go && !ref_due && v0 && !hit && !open[a_bank];
    wire pre_now    = go && !ref_due && v0 && !hit && open[a_bank] && ras_ok[a_bank] && since_wr >= T_WR;
    function upd(input old, input [1:0] bk, input [10:0] rw, input pa, input ac, input pr, input [1:0] cb, input [10:0] cr);
        upd = pa ? 1'b0 : (bk == cb && ac) ? (rw == cr) : (bk == cb && pr) ? 1'b0 : old;   // (all inputs as arguments: a
    endfunction                                                                              //  continuous assign sees only those)
    wire n_cmp = open[n_bank] && open_row[n_bank] == n_row;   // (the new request against the banks as they are)
    wire h0u = upd(hf0, a_bank, a_row, preall_now, act_now, pre_now, a_bank, a_row),
         h1u = upd(hf1, q1_bank, q1_row, preall_now, act_now, pre_now, a_bank, a_row),
         hnu = upd(n_cmp, n_bank, n_row, preall_now, act_now, pre_now, a_bank, a_row);
    always @(posedge clk) begin
        if (consume) begin                       // (a READ / WRITE: no bank changes this cycle)
            if (v1) begin q0 <= q1; hf0 <= hf1; v1 <= push; if (push) begin q1 <= {wm, we, paddr, wdata}; hf1 <= hnu; end end
            else begin v0 <= push; if (push) begin q0 <= {wm, we, paddr, wdata}; hf0 <= hnu; end end
        end else begin
            hf0 <= h0u; hf1 <= h1u;
            if (push) begin
                if (!v0) begin q0 <= {wm, we, paddr, wdata}; v0 <= 1'b1; hf0 <= hnu; end
                else begin q1 <= {wm, we, paddr, wdata}; v1 <= 1'b1; hf1 <= hnu; end
            end
        end
        if (rst) begin v0 <= 1'b0; v1 <= 1'b0; hf0 <= 1'b0; hf1 <= 1'b0; end
    end
    // synthesis translate_off
    always @(posedge clk) if (init_done && !rst) begin
        if (v0 && hf0 != (open[a_bank] && open_row[a_bank] == a_row)) $display("SDRAM HIT FLAG MISMATCH q0 at %0t hf0 %b open %b bank %d row %h orow %h cmd %b wait %d ref %b", $time, hf0, open, a_bank, a_row, open_row[a_bank], cmd, wait_n, ref_due);
        if (v1 && hf1 != (open[q1_bank] && open_row[q1_bank] == q1_row)) $display("SDRAM HIT FLAG MISMATCH q1 at %0t", $time);
    end
    // synthesis translate_on

    integer i;
    initial for (i = 0; i < 4; i = i + 1) begin open_row[i] = 11'd0; ras_cnt[i] = 3'd0; end

    always @(posedge clk) begin
        cmd   <= C_NOP;
        dqm_r <= 4'd0;
        dq_oe <= 1'b0;
        rd_pipe <= {rd_pipe[10:0], 1'b0};
        if (since_wr != 4'd15) since_wr <= since_wr + 1'b1;
        if (since_rd != 4'd15) since_rd <= since_rd + 1'b1;
        for (i = 0; i < 4; i = i + 1)
            if (ras_cnt[i] != T_RAS) ras_cnt[i] <= ras_cnt[i] + 1'b1;
            else ras_ok[i] <= 1'b1;
        if (wait_n != 0) wait_n <= wait_n - 1'b1;

        refi <= refi + 1'b1;
        if (refi == T_REFI - 1) begin refi <= 0; ref_due <= 1'b1; end

        if (!init_done) begin
            // power-up: wait, PRECHARGE ALL, 8 x AUTO REFRESH, MODE REGISTER SET (BL1, CL2)
            ref_due <= 1'b0;
            if (init_cnt != T_INIT) init_cnt <= init_cnt + 1'b1;
            else if (wait_n == 0) begin
                init_step <= init_step + 1'b1;
                if (init_step == 0) begin
                    cmd <= C_PRE; sd_a <= 11'h400; wait_n <= T_RP - 1;
                end else if (init_step <= 8) begin
                    cmd <= C_REF; wait_n <= T_RFC - 1;
                end else if (init_step == 9) begin
                    cmd <= C_MRS; sd_ba <= 2'b00;
                    sd_a <= {4'b0_0_00, (CL == 3) ? 3'b011 : 3'b010, 4'b0_000};   // A9=0 burst write, CL, sequential, BL 1
                    wait_n <= T_MRD - 1;
                end else begin
                    init_done <= 1'b1;
                end
            end
        end else if (wait_n == 0) begin
            if (ref_due) begin
                if (open != 0) begin
                    if (can_pre_all) begin
                        cmd <= C_PRE; sd_a <= 11'h400; open <= 4'd0; wait_n <= T_RP - 1;
                    end
                end else begin
                    cmd <= C_REF; ref_due <= 1'b0; wait_n <= T_RFC - 1;
                end
            end else if (v0) begin
                if (hit) begin
                    if (!h_we) begin
                        cmd <= C_RD; sd_ba <= a_bank; sd_a <= {3'b000, a_col};
                        rd_pipe[0] <= 1'b1;
                        since_rd <= 4'd0;
                    end else if (since_rd >= RD2WR) begin
                        cmd <= C_WR; sd_ba <= a_bank; sd_a <= {3'b000, a_col}; dqm_r <= q0[57:54];
                        dq_out <= h_data; dq_oe <= 1'b1;
                        since_wr <= 4'd0;
                    end
                end else if (open[a_bank]) begin
                    // wrong row open in this bank: precharge it
                    if (ras_ok[a_bank] && since_wr >= T_WR) begin
                        cmd <= C_PRE; sd_ba <= a_bank; sd_a <= 11'h000;
                        open[a_bank] <= 1'b0; wait_n <= T_RP - 1;
                    end
                end else begin
                    cmd <= C_ACT; sd_ba <= a_bank; sd_a <= a_row;
                    open[a_bank] <= 1'b1; open_row[a_bank] <= a_row;
                    ras_ok[a_bank] <= 1'b0; ras_cnt[a_bank] <= 3'd0;
                    wait_n <= T_RCD - 1;
                end
            end
        end
        if (rst) begin
            init_done <= 1'b0; init_cnt <= 0; init_step <= 4'd0; wait_n <= 4'd0;
            open <= 4'd0; ref_due <= 1'b0;
        end
    end
endmodule

// The SDRAM's pins: every output from an ODDR, the reads into IDDRs (below), the same in every build.
module sdram_pins (
    input  wire        clk,
    input  wire        clk_o,
    input  wire [3:0]  cmd,              // {cs_n, ras_n, cas_n, we_n}
    input  wire [10:0] sd_a,
    input  wire [1:0]  sd_ba,
    input  wire [3:0]  dqm_r,            // write byte masks (reads unmasked)
    input  wire [31:0] dq_out,
    input  wire        dq_oe,
    input  wire        rise,             // which capture
    output wire [31:0] rd_data,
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
    localparam [3:0] C_NOP = 4'b0111;
    assign O_sdram_cke = 1'b1;
    // Inverted clock at the pin, from an output DDR register (low while clk is high, high while
    // it is low): keeps the inversion out of the fabric clock network, so the falling-edge
    // capture below uses clk's own falling edge and timing analysis sees the real relationship.
`ifdef NO_GOWIN_PRIMS
    assign O_sdram_clk = ~clk_o;
`else
    ODDR u_clk_oddr (.D0(1'b0), .D1(1'b1), .TX(1'b0), .CLK(clk_o), .Q0(O_sdram_clk), .Q1());
`endif

    // ---------------------------------------------------------------- the pins: every output from an ODDR
    // Plain output registers would leave the write data and its enable in the fabric (their pins' I/O cells hold the
    // IDDRs), so the write timing -- and with it the calibration's passing clock phases -- would move from one build
    // to the next. Each output leaves through an ODDR in its pin's I/O cell (the data pins' enables through its tristate
    // output), the same in every build. An ODDR delays by OD = 2 clocks, every pin alike: commands, addresses and
    // write data stay aligned; reads come back OD clocks later (lat_oh below).
    wire [31:0] dq_i;                                      // (the pins as inputs, to the IDDRs)
`ifdef NO_GOWIN_PRIMS
    reg  [3:0]  cmd_1 = C_NOP, cmd_2 = C_NOP, dqm_1 = 4'd0, dqm_2 = 4'd0;   // (the ODDRs' behaviour, Gowin prim_sim.v)
    reg  [10:0] a_1 = 11'd0, a_2 = 11'd0;
    reg  [1:0]  ba_1 = 2'd0, ba_2 = 2'd0;
    reg  [31:0] dq_1 = 32'd0, dq_2 = 32'd0;
    reg         oe_1 = 1'b0, oe_2 = 1'b0;
    always @(posedge clk) begin
        {cmd_2, cmd_1} <= {cmd_1, cmd}; {dqm_2, dqm_1} <= {dqm_1, dqm_r}; {a_2, a_1} <= {a_1, sd_a};
        {ba_2, ba_1} <= {ba_1, sd_ba}; {dq_2, dq_1} <= {dq_1, dq_out}; {oe_2, oe_1} <= {oe_1, dq_oe};
    end
    assign {O_sdram_cs_n, O_sdram_ras_n, O_sdram_cas_n, O_sdram_wen_n} = cmd_2;
    assign O_sdram_dqm = dqm_2, O_sdram_addr = a_2, O_sdram_ba = ba_2;
    assign IO_sdram_dq = oe_2 ? dq_2 : 32'bz;
    assign dq_i = IO_sdram_dq;
`else
    wire [20:0] o_d = {cmd, dqm_r, sd_a, sd_ba};
    wire [20:0] o_q;
    assign {O_sdram_cs_n, O_sdram_ras_n, O_sdram_cas_n, O_sdram_wen_n, O_sdram_dqm, O_sdram_addr, O_sdram_ba} = o_q;
    genvar oi;
    generate for (oi = 0; oi < 21; oi = oi + 1) begin : g_oc
        ODDR u_od (.D0(o_d[oi]), .D1(o_d[oi]), .TX(1'b0), .CLK(clk), .Q0(o_q[oi]), .Q1());
    end endgenerate
    wire [31:0] dq_o, dq_t;
    generate for (oi = 0; oi < 32; oi = oi + 1) begin : g_dqo
        ODDR u_od (.D0(dq_out[oi]), .D1(dq_out[oi]), .TX(!dq_oe), .CLK(clk), .Q0(dq_o[oi]), .Q1(dq_t[oi]));
        IOBUF u_io (.O(dq_i[oi]), .IO(IO_sdram_dq[oi]), .I(dq_o[oi]), .OEN(dq_t[oi]));
    end endgenerate
`endif

    // ---------------------------------------------------------------- read capture
    // Both edges are captured in the I/O cells (IDDR), so the read window is the same in every
    // build (fabric capture registers moved it by a whole clock between placements):
    //   dq_fall_r: sampled on the falling edge, handed over at the next rising edge
    //   dq_rise:   sampled on a rising edge, handed over one clock later
    wire [31:0] dq_fall_r, dq_rise;
`ifdef NO_GOWIN_PRIMS
    reg [31:0] f_s, f_r, r_s, r_r;               // the IDDR's behaviour (Gowin prim_sim.v)
    always @(negedge clk) f_s <= dq_i;
    always @(posedge clk) begin f_r <= f_s; r_s <= dq_i; r_r <= r_s; end
    assign dq_fall_r = f_r, dq_rise = r_r;
`else
    genvar di;
    generate for (di = 0; di < 32; di = di + 1) begin : g_dq
        IDDR u_dd (.D(dq_i[di]), .CLK(clk), .Q0(dq_rise[di]), .Q1(dq_fall_r[di]));
    end endgenerate
`endif
    assign rd_data = rise ? dq_rise : dq_fall_r;
endmodule
