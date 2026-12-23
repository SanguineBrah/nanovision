// sdram_cal.v against the SDRAM controller and model: the model's read window passes settings 1
// and 5 (see run_sdram_test.ps1); the calibration must find exactly those and pick one of them.
`timescale 1ns/1ps
module tb_cal;
    reg clk = 0; always #6.734 clk = ~clk;
    reg rst = 1, start = 0;
    wire busy, ok, req, we, ready, rd_valid, init_done; wire [2:0] best, try; wire [7:0] pass;
    wire [20:0] addr; wire [31:0] wdata, rd_data;
    sdram_cal #(.BASE(21'h0FF00)) dut (.clk(clk), .rst(rst), .start(start), .busy(busy), .quiet(1'b1), .ok(ok), .best(best),
        .pass(pass), .try_sel(try), .req(req), .we(we), .addr(addr), .wdata(wdata),
        .ready(ready), .rd_valid(rd_valid), .rd_data(rd_data));
    wire sclk, cke, cs_n, ras_n, cas_n, we_n; wire [3:0] dqm; wire [10:0] a; wire [1:0] ba; wire [31:0] dq;
    sdram #(.T_INIT_CYCLES(200)) u_ctl (.clk(clk), .clk_o(clk), .wm(4'd0), .rst(rst), .rd_sel(try), .req(req), .we(we),
        .addr(addr), .wdata(wdata), .ready(ready), .rd_valid(rd_valid), .rd_data(rd_data), .init_done(init_done),
        .O_sdram_clk(sclk), .O_sdram_cke(cke), .O_sdram_cs_n(cs_n), .O_sdram_ras_n(ras_n),
        .O_sdram_cas_n(cas_n), .O_sdram_wen_n(we_n), .O_sdram_dqm(dqm), .O_sdram_addr(a),
        .O_sdram_ba(ba), .IO_sdram_dq(dq));
    sdram_model #(.WORDS(1 << 17)) u_mem (.clk(sclk), .cke(cke), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n),
        .we_n(we_n), .dqm(dqm), .a(a), .ba(ba), .dq(dq));
    initial begin
        repeat (5) @(posedge clk); rst = 0;
        wait (init_done); @(posedge clk) start <= 1; @(posedge clk) start <= 0;
        wait (busy); wait (!busy);
        $display("calibration: pass %b (settings 7..0), ok %0d, chose %0d; SDRAM model errors %0d", pass, ok, best, u_mem.errors);
        $display("%s", (pass == 8'b0010_0010 && ok && (best == 1 || best == 5)) ? "PASS" : "FAIL");
        $finish;
    end
endmodule
