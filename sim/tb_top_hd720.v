// End-to-end testbench for the 720p build (build.tcl hd720; sim/run_hd720_sim.ps1): tb_top.v's receiver (TMDS
// symbols recovered from the serial pins, word alignment from the clock lane only) with the SDRAM model
// (sim/sdram_model.v), as hd_out.v stores each content frame there and sends it twice, a frame later.
// Symbols are written to symbols_hd720.txt (as tb_top.v) from +skip= words on: the first two content frames are black.
`timescale 1ps/1ps
module tb_top_hd720;
    reg clk27 = 1'b0;
    always #18519 clk27 = ~clk27;            // 27 MHz

    wire tmds_clk_p, tmds_clk_n;
    wire [2:0] tmds_d_p, tmds_d_n;
    wire [5:0] led;
    wire uart_tx;
    wire sclk, cke, cs_n, ras_n, cas_n, we_n; wire [3:0] dqm; wire [10:0] a; wire [1:0] ba; wire [31:0] dq;

    top u_top (
        .clk27(clk27),
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n),
        .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n),
        .led(led), .hdmi_hpd(1'b1), .uart_rx(1'b1), .uart_tx(uart_tx), .panel_rx(1'b1), .panel_tx(),
        .audio_sck(), .audio_bck(), .audio_lrck(), .audio_dout(1'b0), .amp_sd(), .sd_clk(), .full_flash_n(1'b1),
        .O_sdram_clk(sclk), .O_sdram_cke(cke), .O_sdram_cs_n(cs_n), .O_sdram_ras_n(ras_n),
        .O_sdram_cas_n(cas_n), .O_sdram_wen_n(we_n), .O_sdram_dqm(dqm), .O_sdram_addr(a),
        .O_sdram_ba(ba), .IO_sdram_dq(dq)
    );
    // the SDRAM (the whole 2M words: the stored pictures at 0x80000 and 0x110000, the calibration at 0x1FFF00)
    sdram_model #(.WORDS(1 << 21)) u_mem (.clk(sclk), .cke(cke), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n),
        .we_n(we_n), .dqm(dqm), .a(a), .ba(ba), .dq(dq));
    integer mi;
    initial for (mi = 0; mi < (1 << 21); mi = mi + 1) u_mem.mem[mi] = 32'd0;

    // Gowin's primitive models reference the global set/reset block by the name GSR.
    GSR GSR (.GSRI(1'b1));

    // the smoother's row memory from 0, as the FPGA's (never written past the picture; undefined there, it would reach
    // the left column's sum, where its weight is 0)
    integer pbi;
    initial for (pbi = 0; pbi < 512; pbi = pbi + 1) u_top.u_smooth.pb[pbi] = 24'd0;

    // The test pattern is gone, and the compositor's first frame is unknown (X) in simulation (its
    // pipeline and the SDRAM model start undefined; the FPGA starts at 0). So a known picture is fed
    // into the output stage instead: each 4x4 cell its own colour; check_hdmi.py --cells checks
    // every pixel against the smoothing (bilinear, the default mode) + TMDS encoding.
    wire [7:0] cell_r = u_top.ca_x[9:2] * 8'd7 + u_top.y[9:2] * 8'd3;
    wire [7:0] cell_g = u_top.ca_x[9:2] ^ u_top.y[9:2];
    wire [7:0] cell_b = u_top.y[9:2] * 8'd5 + 8'd40;
    initial begin force u_top.ca_r = cell_r; force u_top.ca_g = cell_g; force u_top.ca_b = cell_b; end

    // Sample the serial pins in the middle of each bit: bits change on both edges of the serial
    // clock, so sample a quarter serial-clock period after every edge.
    integer   fd, n_words, n_lines_limit, n_skip;
    reg [9:0] sr_c, sr0, sr1, sr2;
    reg       started;
    real      t_last, half;
    initial begin
        fd = $fopen("symbols_hd720.txt", "w");
        n_words = 0; started = 0; half = 1347.0;
        sr_c = 0; sr0 = 0; sr1 = 0; sr2 = 0;
        if (!$value$plusargs("words=%d", n_lines_limit)) n_lines_limit = 1650 * 800;
        if (!$value$plusargs("skip=%d", n_skip)) n_skip = 0;
    end

    // measure the serial half-period once the PLL runs, to place the sample point
    always @(u_top.clk_ser) begin
        if ($realtime - t_last > 100 && $realtime - t_last < 5000) half = $realtime - t_last;
        t_last = $realtime;
    end

    reg [3:0] bitpos = 0;
    always @(u_top.clk_ser) if (u_top.pll_lock && !u_top.rst) begin
        #(half / 2);
        sr_c = {tmds_clk_p, sr_c[9:1]};
        sr0  = {tmds_d_p[0], sr0[9:1]};
        sr1  = {tmds_d_p[1], sr1[9:1]};
        sr2  = {tmds_d_p[2], sr2[9:1]};
        bitpos = (bitpos == 9) ? 0 : bitpos + 1;
        if (!started && sr_c == 10'b0000011111) begin
            started = 1; bitpos = 0;                    // word boundary found on the clock lane
        end
        if (started && bitpos == 0) begin
            if (sr_c !== 10'b0000011111) begin
                $display("ERROR: clock lane lost alignment at word %0d: %b", n_words, sr_c);
                $finish;
            end
            if (n_words >= n_skip) $fdisplay(fd, "%03h %03h %03h", sr0, sr1, sr2);
            n_words = n_words + 1;
            if (n_words % 250000 == 0) $display("  %0d symbols", n_words);
            if (n_words >= n_skip + n_lines_limit) begin
                $fclose(fd);
                $display("done: %0d symbols", n_words);
                $finish;
            end
        end
    end
endmodule
