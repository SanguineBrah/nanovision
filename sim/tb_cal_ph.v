// sdram_cal.v's phase sweep (NPH 9) at 99 MHz, CL 2, against the controller and the timed SDRAM model:
// the SDRAM clock pin is clk delayed by the calibration's phase (sixteenths of a period), so the
// model's read window moves with it. Undefined read data (outside the window) becomes garbage, so it
// fails the compare. The chosen setting must pass with at least 2 phases (1.26 ns) of margin each side.
// Run: sim/run_cal_ph.ps1
`timescale 1ps/1ps
module tb_cal_ph;
    localparam integer T = 10101;
    reg clk = 0; always #(T/2) clk = ~clk;
    reg rst = 1, start = 0;
    wire busy, ok, req, we, ready, rd_valid, init_done; wire [2:0] best, try; wire [7:0] pass;
    wire [3:0] phase; wire [3:0] wrun, wst;
    wire [20:0] addr; wire [31:0] wdata, rd_data;
    reg  [31:0] rd_g;
    always @* rd_g = ((^rd_data) === 1'bx) ? 32'hDEAD_BEEF : rd_data;
    sdram_cal #(.BASE(21'h0FF00), .NPH(9), .PH0(4'd12)) dut (.clk(clk), .rst(rst), .start(start), .busy(busy), .quiet(1'b1), .ok(ok),
        .best(best), .pass(pass), .try_sel(try), .phase(phase), .wrun(wrun), .wstart(wst), .req(req), .we(we), .addr(addr),
        .wdata(wdata), .ready(ready), .rd_valid(rd_valid), .rd_data(rd_g));
    // the pin clock: clk delayed by (phase as -8 .. 7) sixteenths, plus a whole period (delays can't be negative)
    integer sph; always @* sph = (phase >= 8) ? phase - 16 : phase;
    reg clk_o = 0; always @(clk) clk_o <= #((16 + sph) * T / 16) clk;
    wire sclk, cke, cs_n, ras_n, cas_n, we_n; wire [3:0] dqm; wire [10:0] a; wire [1:0] ba; wire [31:0] dq;
    sdram #(.T_INIT_CYCLES(200), .CL(2), .T_RP(2), .T_RCD(2), .T_RAS(5), .T_WR(2), .T_RFC(7), .T_MRD(2), .T_REFI(1400)) u_ctl (
        .clk(clk), .clk_o(clk_o), .wm(4'd0), .rst(rst), .rd_sel(try), .req(req), .we(we),
        .addr(addr), .wdata(wdata), .ready(ready), .rd_valid(rd_valid), .rd_data(rd_data), .init_done(init_done),
        .O_sdram_clk(sclk), .O_sdram_cke(cke), .O_sdram_cs_n(cs_n), .O_sdram_ras_n(ras_n),
        .O_sdram_cas_n(cas_n), .O_sdram_wen_n(we_n), .O_sdram_dqm(dqm), .O_sdram_addr(a),
        .O_sdram_ba(ba), .IO_sdram_dq(dq));
    sdram_model #(.WORDS(1 << 17), .T_AC(`TAC), .T_OH(`TOH)) u_mem (.clk(sclk), .cke(cke), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n),
        .we_n(we_n), .dqm(dqm), .a(a), .ba(ba), .dq(dq));
    integer i, k, kb, ci, lo, hi, run, mx;
    reg [3:0] lp, lp1, lm1;
    reg [7:0] pm [0:8];                      // the bench's own record: per phase, each setting's result
    always @(posedge clk)
        if (dut.cs == 4'd3 && dut.n_ret == 9'd256 && !dut.vfy) pm[dut.pi][dut.try_sel] <= !dut.err;
    task check;
        begin
            for (i = 0; i < 9; i = i + 1) $display("phase %0d: settings 7..0 pass %b", i - 4, pm[i]);
            mx = 0;                          // the longest run of passing phases of any setting
            for (k = 0; k < 8; k = k + 1) begin
                run = 0;
                for (i = 0; i < 9; i = i + 1) begin run = pm[i][k] ? run + 1 : 0; if (run > mx) mx = run; end
            end
            ci = ((phase >= 8) ? phase - 16 : phase) + 4;
            lo = ci - wst; hi = wst + wrun - 1 - ci;
            $display("ok %0d, setting %0d, phase %0d, run %0d from %0d (longest %0d), margin %0d / %0d phases, pass at it %b; model errors %0d",
                     ok, best, ci - 4, wrun, $signed({1'b0, wst}) - 4, mx, lo, hi, pass, u_mem.errors);
        end
    endtask
    initial begin
        repeat (5) @(posedge clk); rst = 0;
        wait (init_done); @(posedge clk) start <= 1; @(posedge clk) start <= 0;
        wait (busy); wait (!busy);
        check;
        if (!(ok && pm[ci][best] && pass[best] && wrun == mx && lo >= 2 && hi >= 2 && u_mem.errors == 0)) begin $display("FAIL"); $finish; end
        // a re-run (the phase walks back to the first one a step at a time) must reach the same choice
        lp = phase; kb = best;
        @(posedge clk) start <= 1; @(posedge clk) start <= 0;
        wait (busy);
        while (busy) begin
            @(posedge clk);
            lp1 = lp + 4'd1; lm1 = lp - 4'd1;
            if (dut.phase != lp && dut.phase != lp1 && dut.phase != lm1) begin
                $display("phase jumped %0d -> %0d", lp, dut.phase); $display("FAIL"); $finish;
            end
            lp = dut.phase;
        end
        check;
        $display("re-run: setting %0d (first run %0d)", best, kb);
        $display("%s", (ok && pm[ci][best] && pass[best] && wrun == mx && lo >= 2 && hi >= 2 && u_mem.errors == 0 && best == kb) ? "PASS" : "FAIL");
        $finish;
    end
endmodule
