// End-to-end testbench for the LCD build (build.tcl lcd; sim/run_lcd_sim.ps1): simulates src/top.v with
// `LCD (+ Gowin's primitive models) and records the panel's pins the way the panel takes them -- at every
// falling edge of lcd_dclk -- one line per DCLK into lcd.txt:
//   <de><hs><vs> <r 2 hex> <g 2 hex> <b 2 hex>
// for sim/check_lcd.py. The picture is tb_top.v's: each 4x4 cell its own colour, forced into the output stage.
// With the SDRAM model (sim/sdram_model.v): each content frame is stored there and shown from it, twice, a frame later.
`timescale 1ps/1ps
module tb_top_lcd;
    reg clk27 = 1'b0;
    always #18519 clk27 = ~clk27;            // 27 MHz

    wire       lcd_dclk, lcd_hs, lcd_vs, lcd_de, lcd_bl;
    wire [4:0] lcd_r, lcd_b;
    wire [5:0] lcd_g;
    wire [5:0] led;
    wire       uart_tx;

    wire sclk, cke, cs_n, ras_n, cas_n, we_n; wire [3:0] dqm; wire [10:0] a; wire [1:0] ba; wire [31:0] dq;

    top u_top (
        .clk27(clk27),
        .lcd_dclk(lcd_dclk), .lcd_hs(lcd_hs), .lcd_vs(lcd_vs), .lcd_de(lcd_de), .lcd_bl(lcd_bl),
        .lcd_r(lcd_r), .lcd_g(lcd_g), .lcd_b(lcd_b),
        .led(led), .uart_rx(1'b1), .uart_tx(uart_tx), .panel_rx(1'b1), .panel_tx(),
        .audio_sck(), .audio_bck(), .audio_lrck(), .audio_dout(1'b0), .amp_sd(), .sd_clk(), .full_flash_n(1'b1),
        .O_sdram_clk(sclk), .O_sdram_cke(cke), .O_sdram_cs_n(cs_n), .O_sdram_ras_n(ras_n),
        .O_sdram_cas_n(cas_n), .O_sdram_wen_n(we_n), .O_sdram_dqm(dqm), .O_sdram_addr(a),
        .O_sdram_ba(ba), .IO_sdram_dq(dq)
    );
    // the SDRAM (the whole 2M words: the panel's stored picture is at 0x80000, the calibration at 0x1FFF00)
    sdram_model #(.WORDS(1 << 21)) u_mem (.clk(sclk), .cke(cke), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n),
        .we_n(we_n), .dqm(dqm), .a(a), .ba(ba), .dq(dq));
    integer mi;
    initial for (mi = 0; mi < (1 << 21); mi = mi + 1) u_mem.mem[mi] = 32'd0;

    GSR GSR (.GSRI(1'b1));

    // the smoother's row memory from 0, as the FPGA's (never written past the picture; undefined there, it would reach
    // the left column's sum, where its weight is 0)
    integer pbi;
    initial for (pbi = 0; pbi < 512; pbi = pbi + 1) u_top.u_smooth.pb[pbi] = 24'd0;

    wire [7:0] cell_r = u_top.ca_x[9:2] * 8'd7 + u_top.y[9:2] * 8'd3;
    wire [7:0] cell_g = u_top.ca_x[9:2] ^ u_top.y[9:2];
    wire [7:0] cell_b = u_top.y[9:2] * 8'd5 + 8'd40;
    initial begin force u_top.ca_r = cell_r; force u_top.ca_g = cell_g; force u_top.ca_b = cell_b; end

    integer fd, n, limit;
    initial begin
        fd = $fopen("lcd.txt", "w");
        n = 0;
        if (!$value$plusargs("dclks=%d", limit)) limit = 1100 * 1100;
    end

    // the DCLK period, measured (it must be exactly 2 pixel clocks: 26.936 ns)
    realtime t_fall = 0, per_min = 1e12, per_max = 0;
    always @(negedge lcd_dclk) if (u_top.pll_lock && !u_top.rst) begin
        if (t_fall > 0) begin
            if ($realtime - t_fall < per_min) per_min = $realtime - t_fall;
            if ($realtime - t_fall > per_max) per_max = $realtime - t_fall;
        end
        t_fall = $realtime;
        $fdisplay(fd, "%b%b%b %02h %02h %02h", lcd_de, lcd_hs, lcd_vs, lcd_r, lcd_g, lcd_b);
        n = n + 1;
        if (n % 200000 == 0) $display("  %0d dclks", n);
        if (n >= limit) begin
            $fclose(fd);
            $display("done: %0d dclks, period %0.1f .. %0.1f ps, backlight %b", n, per_min, per_max, lcd_bl);
            $finish;
        end
    end
endmodule
