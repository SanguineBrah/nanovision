// SDRAM clock-domain bridge (sd2x build): the clients and their arbiters stay on the pixel clock; the
// controller (sdram.v) runs on its own clock (clk_sd: 99 MHz with sd100, else 135 MHz, from its own PLL; no
// known phase relation to the pixel clock, so the crossing is asynchronous).
//
//   requests   pixel side -> FIFO (gray pointers) -> controller (req held until its ready)
//   read data  controller -> FIFO -> pixel side, in order (rd_valid / rd_data, as the controller's)
//
// Credits: reads accepted on the pixel side and not yet returned are counted, and `ready` drops at CREDIT,
// so the arbiters' owner FIFOs (sdram_arb.v, 16 deep) and the read-data FIFO can never overflow. The pixel
// side's ready comes from registers (the request FIFO's room and the credit count), as the controller's does.
// Quasi-static settings (rd_sel) and init_done cross through two flip-flops.
`default_nettype none
module async_fifo #(
    parameter W = 32,
    parameter AW = 3                     // depth 2^AW
) (
    input  wire          wclk, wrst,
    input  wire          we,
    input  wire [W-1:0]  wd,
    output reg           full = 1'b0,
    output reg           afull = 1'b0,   // (at most one entry left: the writer's ready, registered)
    input  wire          rclk, rrst,
    input  wire          re,
    output wire [W-1:0]  rd,
    output reg           empty = 1'b1
);
    reg  [W-1:0] mem [0:(1 << AW) - 1];
    reg  [AW:0]  wb = 0, wg = 0, rb = 0, rg = 0;            // binary / gray pointers
    (* ASYNC_REG = "TRUE" *) reg [AW:0] wg_r1 = 0, wg_r2 = 0;   // write pointer into the read clock
    (* ASYNC_REG = "TRUE" *) reg [AW:0] rg_w1 = 0, rg_w2 = 0;   // read pointer into the write clock
    function [AW:0] g2b; input [AW:0] g; integer k; begin
        g2b[AW] = g[AW];
        for (k = AW - 1; k >= 0; k = k - 1) g2b[k] = g2b[k + 1] ^ g[k];
    end endfunction
    // write side
    wire [AW:0] wb_n = wb + {{AW{1'b0}}, (we && !full)};
    wire [AW:0] rb_w = g2b(rg_w2);
    wire [AW:0] used_n = wb_n - rb_w;
    always @(posedge wclk) begin
        if (we && !full) mem[wb[AW-1:0]] <= wd;
        wb <= wb_n; wg <= wb_n ^ (wb_n >> 1);
        {rg_w2, rg_w1} <= {rg_w1, rg};
        full  <= used_n == (1 << AW);
        afull <= used_n >= (1 << AW) - 1;
        if (wrst) begin wb <= 0; wg <= 0; full <= 1'b0; afull <= 1'b0; end
    end
    // read side
    wire [AW:0] rb_n = rb + {{AW{1'b0}}, (re && !empty)};
    always @(posedge rclk) begin
        rb <= rb_n; rg <= rb_n ^ (rb_n >> 1);
        {wg_r2, wg_r1} <= {wg_r1, wg};
        empty <= (rb_n ^ (rb_n >> 1)) == wg_r2;
        if (rrst) begin rb <= 0; rg <= 0; empty <= 1'b1; end
    end
    assign rd = mem[rb[AW-1:0]];
endmodule

module sdram_cdc #(
    parameter CREDIT = 14                // reads in flight at most (< the owner FIFOs' 16)
) (
    // pixel side (the arbiters, calibration, memory test)
    input  wire        clk,
    input  wire        rst,
    input  wire        req, we,
    input  wire [20:0] addr,
    input  wire [31:0] wdata,
    input  wire [3:0]  wm,
    input  wire [2:0]  rd_sel,
    output wire        ready,
    output wire        rd_valid,
    output wire [31:0] rd_data,
    output wire        init_done,
    // controller side
    input  wire        clk_sd,
    input  wire        rst_sd,
    output wire        s_req, s_we,
    output wire [20:0] s_addr,
    output wire [31:0] s_wdata,
    output wire [3:0]  s_wm,
    output reg  [2:0]  s_rd_sel = 3'd0,
    input  wire        s_ready,
    input  wire        s_rd_valid,
    input  wire [31:0] s_rd_data,
    input  wire        s_init_done,
    output wire        idle                      // no read in flight (calibration's drain: sdram_cal.v)
);
    // ---- requests
    wire q_full, q_afull, q_empty;
    wire [57:0] q_out;
    reg  [4:0]  inflight = 5'd0;                     // reads accepted, not yet returned
    reg         room = 1'b0;                         // (registered: ready never depends on req / addr)
    assign ready = room;
    assign idle = (inflight == 5'd0);
    wire        acc = req && room;
    async_fifo #(.W(58), .AW(3)) u_rq (
        .wclk(clk), .wrst(rst), .we(acc), .wd({wm, we, addr, wdata}), .full(q_full), .afull(q_afull),
        .rclk(clk_sd), .rrst(rst_sd), .re(s_req && s_ready), .rd(q_out), .empty(q_empty));
    assign s_req = !q_empty;
    assign {s_wm, s_we, s_addr, s_wdata} = q_out;
    // ---- read data
    wire d_empty;
    async_fifo #(.W(32), .AW(4)) u_rd (
        .wclk(clk_sd), .wrst(rst_sd), .we(s_rd_valid), .wd(s_rd_data), .full(), .afull(),
        .rclk(clk), .rrst(rst), .re(!d_empty), .rd(rd_data), .empty(d_empty));
    assign rd_valid = !d_empty;
    // ---- credits: room for another request next clock (one accepted this clock is counted already)
    wire [4:0] inflight_n = inflight + {4'd0, acc && !we} - {4'd0, rd_valid};
    always @(posedge clk) begin
        inflight <= inflight_n;
        room <= !q_afull && !(acc && q_full) && inflight_n < CREDIT - 1;
        if (rst) begin inflight <= 5'd0; room <= 1'b0; end
    end
    // ---- quasi-static settings across
    (* ASYNC_REG = "TRUE" *) reg [2:0] sel_1 = 3'd0;
    (* ASYNC_REG = "TRUE" *) reg       init_1 = 1'b0, init_2 = 1'b0;
    always @(posedge clk_sd) {s_rd_sel, sel_1} <= {sel_1, rd_sel};
    always @(posedge clk) {init_2, init_1} <= {init_1, s_init_done};
    assign init_done = init_2;
endmodule
`default_nettype wire
