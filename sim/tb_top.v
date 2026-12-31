// End-to-end testbench: simulates src/top.v (with Gowin's primitive models for the PLL, CLKDIV,
// OSER10 serialisers and output buffers) and recovers the TMDS symbols from the *serial pin
// outputs* the way an HDMI receiver does: word alignment comes only from the clock lane pattern,
// never from the design's internals. Each recovered symbol triple is written to symbols.txt as
//   <ch0> <ch1> <ch2>   (10-bit hex, bit 0 = first bit on the wire)
// for sim/check_hdmi.py to decode.  Run with sim/run_sim.ps1.
`timescale 1ps/1ps
module tb_top;
    reg clk27 = 1'b0;
    always #18519 clk27 = ~clk27;            // 27 MHz

    wire tmds_clk_p, tmds_clk_n;
    wire [2:0] tmds_d_p, tmds_d_n;
    wire [5:0] led;
    wire uart_tx;

    top u_top (
        .clk27(clk27),
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n),
        .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n),
        .led(led), .hdmi_hpd(1'b1), .uart_rx(1'b1), .uart_tx(uart_tx), .panel_rx(1'b1), .panel_tx(),
        .audio_sck(), .audio_bck(), .audio_lrck(), .audio_dout(1'b0), .amp_sd(), .sd_clk(), .full_flash_n(1'b1)
    );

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
    integer   fd, n_words, n_lines_limit;
    reg [9:0] sr_c, sr0, sr1, sr2;
    reg       started;
    real      t_last, half;
    initial begin
        fd = $fopen("symbols.txt", "w");
        n_words = 0; started = 0; half = 1347.0;
        sr_c = 0; sr0 = 0; sr1 = 0; sr2 = 0;
        if (!$value$plusargs("words=%d", n_lines_limit)) n_lines_limit = 2200 * 1130;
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
            $fdisplay(fd, "%03h %03h %03h", sr0, sr1, sr2);
            n_words = n_words + 1;
            if (n_words % 250000 == 0) $display("  %0d symbols", n_words);
            if (n_words >= n_lines_limit) begin
                $fclose(fd);
                $display("done: %0d symbols", n_words);
                $finish;
            end
        end
    end
endmodule
