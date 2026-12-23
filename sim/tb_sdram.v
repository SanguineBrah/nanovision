// SDRAM controller + self-test against the behavioural model: a calibration sweep over all
// eight read-capture settings. Expect errors = 0 only for the settings that sample inside the
// read-data window (falling edge, 3 clocks: rd_sel 1).   Run: sim/run_sdram_test.ps1
`timescale 1ns/1ps
module tb_sdram;
    reg clk = 0; always #6.734 clk = ~clk;       // 74.25 MHz
    reg rst = 1;
    wire        req, we, ready, rd_valid, init_done;
    wire [20:0] addr; wire [31:0] wdata, rd_data;
    wire [2:0]  rd_sel;
    wire [127:0] errors; wire [15:0] passes;
    wire sclk, cke, cs_n, ras_n, cas_n, we_n; wire [3:0] dqm; wire [10:0] a; wire [1:0] ba; wire [31:0] dq;

    sdram u_ctl (.clk(clk), .clk_o(clk), .wm(4'd0), .rst(rst), .rd_sel(rd_sel), .req(req), .we(we), .addr(addr), .wdata(wdata),
        .ready(ready), .rd_valid(rd_valid), .rd_data(rd_data), .init_done(init_done),
        .O_sdram_clk(sclk), .O_sdram_cke(cke), .O_sdram_cs_n(cs_n), .O_sdram_ras_n(ras_n),
        .O_sdram_cas_n(cas_n), .O_sdram_wen_n(we_n), .O_sdram_dqm(dqm), .O_sdram_addr(a),
        .O_sdram_ba(ba), .IO_sdram_dq(dq));
    sdram_test #(.WORDS(4096)) u_test (.clk(clk), .rst(rst), .enable(init_done), .sweep(1'b1),
        .fixed_sel(3'd1), .rd_sel(rd_sel), .req(req), .we(we), .addr(addr), .wdata(wdata),
        .ready(ready), .rd_valid(rd_valid), .rd_data(rd_data), .errors(errors), .passes(passes));
    sdram_model #(.WORDS(8192)) u_mem (.clk(sclk), .cke(cke), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n),
        .we_n(we_n), .dqm(dqm), .a(a), .ba(ba), .dq(dq));

    integer k;
    initial begin
        repeat (4) @(posedge clk); rst = 0;
        wait (passes == 9);
        $display("init_done=%0d  model timing errors=%0d", init_done, u_mem.errors);
        for (k = 0; k < 8; k = k + 1)
            $display("rd_sel %0d (%s, %0d clocks): %0d / 4096 words wrong", k, k[2] ? "rise" : "fall",
                     (k & 3) + 2, errors[k*16 +: 16]);
        // (verdict: the window setting reads every word; the wrong latencies either side of it are seen as wrong)
        $display("%s", (init_done && u_mem.errors == 0 && errors[1*16 +: 16] == 0 && errors[0*16 +: 16] != 0
                         && errors[2*16 +: 16] != 0) ? "PASS" : "FAIL");
        $finish;
    end
    initial begin #5000000; $display("TIMEOUT passes=%0d: FAIL", passes); $finish; end
endmodule
