// Unit test for src/smooth.v: random 4x4-pixel cells through all three modes, checked against an
// independent reference (exact bilinear weights, round to nearest) with the 7-clock latency.
//   iverilog -g2012 -o tb_smooth.vvp tb_smooth.v ../src/smooth.v && vvp tb_smooth.vvp
`timescale 1ns/1ps
module tb_smooth;
    localparam W = 64, H = 24, HT = 80, VT = 28, GW = W / 4, GH = H / 4, LAT = 7;
    reg clk = 0;
    always #5 clk = ~clk;

    reg  [1:0]  mode = 0;
    reg  [7:0]  ri = 0, gi = 0, bi = 0;
    reg         de = 0, hs = 0, vs = 0;
    reg  [11:0] x = 0, y = 0;
    wire [7:0]  r, g, b;
    wire        de_o, hs_o, vs_o;
    wire [11:0] x_o; wire [11:0] y_o = 12'd0;
    smooth dut (.clk(clk), .mode(mode), .r_i(ri), .g_i(gi), .b_i(bi), .de_i(de), .hs_i(hs), .vs_i(vs),
                .x_i(x), .y_i(y), .r(r), .g(g), .b(b), .de_o(de_o), .hs_o(hs_o), .vs_o(vs_o), .x_o(x_o));

    reg [23:0] cl [0:GW*GH-1];
    integer errs = 0, checked = 0, f, k, cx, cy, sx, sy, wx, wy;

    function [23:0] cv(input integer gx, input integer gy);
        cv = cl[gy * GW + gx];
    endfunction

    // expected pixel at (px, py) for the current mode
    function [23:0] expect_px(input integer px, input integer py);
        integer c, ch, a, bb, cc, d, v;
        begin
            cx = px / 4; cy = py / 4; sx = px % 4; sy = py % 4;
            wx = (mode == 0) ? 8 : 2 * sx + 1;
            wy = (mode[1] && cy > 0) ? 2 * sy + 1 : 8;
            for (ch = 0; ch < 3; ch = ch + 1) begin
                d  = (cv(cx, cy) >> (8 * ch)) & 255;
                cc = (cx > 0) ? (cv(cx - 1, cy) >> (8 * ch)) & 255 : d;
                bb = (cy > 0) ? (cv(cx, cy - 1) >> (8 * ch)) & 255 : d;
                a  = (cy > 0) ? ((cx > 0) ? (cv(cx - 1, cy - 1) >> (8 * ch)) & 255 : bb) : cc;
                v  = (a * (8 - wx) + bb * wx) * (8 - wy) + (cc * (8 - wx) + d * wx) * wy;
                expect_px[8 * ch +: 8] = (v + 32) / 64;
            end
        end
    endfunction

    // expected outputs, queued by input time
    reg [23:0] q_px [0:LAT];
    reg        q_de [0:LAT];
    integer qi;

    initial begin
        for (k = 0; k < 512; k = k + 1) dut.pb[k] = 24'd0;   // (any value works: the top row weights it 0)
        for (f = 0; f < 6; f = f + 1) begin
            for (k = 0; k < GW * GH; k = k + 1) cl[k] = $random;
            if (f == 5) for (k = 0; k < GW * GH; k = k + 1) cl[k] = (k % 2) ? 24'hFFFFFF : 24'h000000;
            for (y = 0; y < VT; y = y + 1)
                for (x = 0; x < HT; x = x + 1) begin
                    if (y == VT - 1 && x == HT - 4) mode = (f + 1) % 3;     // (in blanking: a line has one mode)
                    de = (x < W) && (y < H);
                    hs = (x >= W + 4) && (x < W + 8);
                    vs = (y == H + 2);
                    {ri, gi, bi} = de ? cl[(y / 4) * GW + x / 4] : 24'd0;
                    for (qi = LAT; qi > 0; qi = qi - 1) begin q_px[qi] = q_px[qi-1]; q_de[qi] = q_de[qi-1]; end
                    q_de[0] = de;
                    q_px[0] = de ? expect_px(x, y) : 24'd0;
                    @(posedge clk); #1;
                    // after this edge the output corresponds to the input LAT clocks ago
                    if (f > 0 || y > 0 || x >= LAT) begin
                        if (de_o !== q_de[LAT-1] || {r, g, b} !== q_px[LAT-1]) begin
                            if (errs < 10)
                                $display("mismatch f%0d mode%0d out(%0d,%0d): got de=%b %h want de=%b %h", f, mode,
                                         x_o, y_o, de_o, {r, g, b}, q_de[LAT-1], q_px[LAT-1]);
                            errs = errs + 1;
                        end
                        checked = checked + 1;
                    end
                end
        end
        $display("%0d pixels checked, %0d errors: %s", checked, errs, errs ? "FAIL" : "PASS");
        $finish;
    end
endmodule
