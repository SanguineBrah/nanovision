// Unit test for src/attractor.v's music phase portrait: a tone is fed as 24 kHz samples; every
// deposit's cell must be the plot of some (s[k], s[k - d]) pair (sim/check_portrait.py), and a
// silent stretch must deposit nothing.   run: sim/run_portrait_test.ps1
`timescale 1ns/1ps
`ifndef PA
`define PA 8'd20
`endif
`ifndef PB
`define PB 8'hD0
`endif
`ifndef PF
`define PF 2'd0
`endif
`ifndef PAUTO
`define PAUTO 1'b0
`endif
`ifndef PWIN
`define PWIN 1'b0
`endif
module tb_portrait;
    reg clk = 0; always #5 clk = ~clk;
    reg tick = 0;
    reg [8:0] rd_row = 9'd100, wb_done = 9'd60;
    wire req, we; wire [20:0] addr; wire [31:0] wd; wire [3:0] wm; wire [15:0] pts;
    reg  rdy = 0;
    reg  s_v = 0; reg [15:0] s_q = 0;
    reg  silent = 1'b0;
    attractor #(.H_ACTIVE(1920), .V_ACTIVE(1080)) dut (
        .clk(clk), .rst(1'b0), .tick(tick), .intensity(8'd80), .density(8'd255),
        .pa(`PA), .pb(`PB), .pc(8'd51), .pd(8'hD6), .family(3'd1), .portrait(1'b1), .pfilt(`PF), .pauto(`PAUTO), .pwin(`PWIN), .s_v(s_v), .s_q(s_q),
        .use_fb(1'b1), .buf_sel(1'b1), .rd_row(rd_row), .wb_done(wb_done),
        .m_req(req), .m_we(we), .m_addr(addr), .m_wdata(wd), .m_wm(wm), .m_ready(rdy), .points(pts));
    // samples: every 40 clocks, a 2-tone signal (integer, from a table the checker recomputes)
    integer fs, fd, k = 0, n = 0, nsil = 0, sc = 0;
    integer cap_d = 0, cap_g = 0, dep_d = 0, dep_g = 0;
    real ph;
    always @(posedge clk) begin
        s_v <= 1'b0;
        sc = sc + 1;
        if (sc == 40) begin
            sc = 0;
            ph = k;
            s_q <= silent ? 16'd0 : $rtoi(9000.0 * $sin(ph * 0.0523) + 4000.0 * $sin(ph * 0.157 + 1.0)) + ($random % 1500);
            s_v <= 1'b1;
            k = k + 1;
        end
        if (s_v) $fdisplay(fs, "%0d %0d %0d %0d", $signed(s_q), $signed(dut.w_q), dut.zd, dut.agm);
        if (dut.st == 5'd23) cap_d = dut.dly;
        if (dut.st == 5'd25) cap_g = dut.pauto ? dut.agm : {1'b0, dut.pb_abs[7:1]};
        if (dut.st == 5'd28) begin dep_d = cap_d; dep_g = cap_g; end
    end
    // a frame tick every 800 samples (the auto gain is set on it)
    always @(posedge clk) begin tick <= s_v && (k % 800 == 0) && (k > 0); end
    always @(posedge clk) begin
        rdy <= ($random & 3) != 0;
        if (req && rdy) begin
            if (silent && dut.st == 5'd8) nsil = nsil + 1;
            else if (!silent) begin $fdisplay(fd, "%0d %0d %0d %0d %0d", addr[17:9], addr[8:0], k, dep_d, dep_g); n = n + 1; end
            else nsil = nsil + 1;
        end
    end
    initial begin
        fs = $fopen("portrait_samples.txt", "w"); fd = $fopen("portrait_out.txt", "w");
        repeat (40 * 1100) @(posedge clk);             // fill the ring first
        n = 0; $fclose(fd); fd = $fopen("portrait_out.txt", "w");
        wait (n == 3000);
        $fclose(fd);
        silent = 1'b1;
        repeat (40 * 1100) @(posedge clk);             // the ring is all zeros now
        nsil = 0;
        repeat (20000) @(posedge clk);
        $fclose(fs);
        $display("deposits %0d; during silence %0d", n, nsil);
        $finish;
    end
endmodule
