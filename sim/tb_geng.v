`timescale 1ns/1ps
// tools/test_geng.py: src/geng.v on a small screen against a Python model. Stimulus (sim/geng_stim.txt):
//   R reg data       a control-register write (63 / 81 / 82: the program port)
//   F n              then run n frames, starting in vertical blanking
// Dump (sim/geng_out.txt): "W wa wd" per line-buffer write, "P y x col light" per active pixel (cols on),
// "M miss" per frame.
module tb_geng;
`ifndef TB_HA
`define TB_HA 1200
`endif
`ifndef TB_HT
`define TB_HT 1300
`endif
    localparam GW = 40, GH = 12, HA = `TB_HA, VA = 48, HT = `TB_HT, VT = 56;   // (HA 1200: room for the row + line programs before XL;
                                                                          //  tools/test_geng.py --lcd: the LCD build's 800 in 2200)
    reg clk = 0; always #5 clk = ~clk;
    reg [11:0] x = 0, y = VA + 1;
    reg run = 0;
    reg rw = 0; reg [7:0] ra = 0; reg [15:0] rd = 0;
    reg [20:0] base = 21'h40000;
    wire frame = run && x == 0 && y == VA + 2;
    // SDRAM model: ready on a pseudo-random half of the clocks; data 6 clocks after the request
    reg [15:0] lf = 16'hACE1;
    always @(posedge clk) lf <= {lf[14:0], lf[15] ^ lf[13] ^ lf[12] ^ lf[10]};
    wire ready = lf[3] | lf[7];
    wire req; wire [20:0] addr;
    reg [5:0] vq = 0; reg [20:0] aq [0:5];
    integer i;
    function [31:0] mem; input [20:0] a; reg [31:0] h; begin
        h = {11'd0, a} * 32'd2654435761;
        mem = {a[7:0] ^ 8'h5A, h[31:8]};
    end endfunction
    reg rv = 0; reg [31:0 ] rdat = 0;
    always @(posedge clk) begin
        rv <= vq[5]; rdat <= mem(aq[5]);
        for (i = 5; i > 0; i = i - 1) aq[i] <= aq[i - 1];
        aq[0] <= addr;
        vq <= {vq[4:0], req && ready};
    end
    wire lb_we, rows_on, cols_on; wire [9:0] lb_wa; wire [23:0] lb_wd; wire [10:0] col; wire [8:0] light;
    wire [7:0] miss; wire [15:0] icount;
    geng #(.GW(GW), .GH(GH), .H_ACTIVE(HA), .V_ACTIVE(VA), .H_TOTAL(HT), .V_TOTAL(VT)) u (
        .clk(clk), .x(x), .y(y), .frame(frame), .use_fb(1'b1), .safe(1'b0), .base(base),
        .reg_wr(rw), .reg_addr(ra), .reg_data(rd),
        .req(req), .addr(addr), .ready(ready), .rvalid(rv), .rdata(rdat),
        .lb_we(lb_we), .lb_wa(lb_wa), .lb_wd(lb_wd), .rows_on(rows_on), .lines(),
        .cols_on(cols_on), .col(col), .light(light), .miss(miss), .icount(icount));
    integer fi, fo, c, a, d, nf, done;
    reg [8*2-1:0] kind;
    always @(posedge clk) if (run) begin
        if (x == HT - 1) begin x <= 0; y <= (y == VT - 1) ? 0 : y + 1; end else x <= x + 1;
        if (frame) base <= base ^ 21'h40000;
        if (lb_we) $fwrite(fo, "W %0d %0d\n", lb_wa, lb_wd);
        if (cols_on && y < VA && x < HA) $fwrite(fo, "P %0d %0d %0d %0d\n", y, x, col, light);
        if (frame) $fwrite(fo, "M %0d\n", miss);
    end
    initial begin
        fi = $fopen("sim/geng_stim.txt", "r");
        fo = $fopen("sim/geng_out.txt", "w");
        for (i = 0; i < 6; i = i + 1) aq[i] = 0;
        @(posedge clk);
        while (!$feof(fi)) begin
            c = $fscanf(fi, "%s", kind);
            if (c != 1) begin end
            else if (kind[7:0] == "R") begin
                c = $fscanf(fi, "%d %d", a, d);
                @(negedge clk); rw = 1; ra = a; rd = d; @(negedge clk); rw = 0;
            end else if (kind[7:0] == "F") begin
                c = $fscanf(fi, "%d", nf);
                @(negedge clk); run = 1;
                done = 0;
                while (done < nf) begin @(negedge clk); if (x == 0 && y == VA + 1) done = done + 1; end
                run = 0;
            end
        end
        $fclose(fo);
        $finish;
    end
endmodule
