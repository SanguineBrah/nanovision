// xfade.v against its formula: for frame_div 0..20 and every div_cnt the automaton steps through,
// the mix floor is round(256 - 256 / r), r = frames left in the step (1..16), so the automaton's
// weight runs 1/N .. 1: a straight-line fade. Off (en 0 or run 0): no floor.
`timescale 1ns/1ps
module tb_xfade;
    reg clk = 0, en = 1, run = 1;
    reg [7:0] div = 0, pos = 0;
    wire [7:0] fl;
    wire act;
    xfade u (.clk(clk), .en(en), .run(run), .div(div), .pos(pos), .mix_floor(fl), .active(act));
    always #5 clk = ~clk;
    integer d, p, r, exp_f, bad = 0, n = 0;
    initial begin
        for (d = 0; d <= 20; d = d + 1) begin
            for (p = 0; p <= d; p = p + 1) begin
                div = d; pos = p; @(posedge clk); @(posedge clk); #1;
                r = (d == 0) ? 0 : (p == 0) ? 1 : d + 2 - p;
                if (r > 16) r = 16;
                exp_f = (r <= 1) ? 0 : (256 * r - 256 + r / 2) / r;     // round(256 - 256 / r)
                if (fl !== exp_f[7:0] || act !== (d != 0)) begin
                    bad = bad + 1;
                    if (bad < 6) $display("div %0d pos %0d: floor %0d (want %0d) active %b", d, p, fl, exp_f, act);
                end
                n = n + 1;
            end
        end
        en = 0; div = 7; pos = 3; @(posedge clk); @(posedge clk); #1;
        if (fl !== 0 || act !== 0) begin bad = bad + 1; $display("off: floor %0d active %b", fl, act); end
        en = 1; run = 0; @(posedge clk); @(posedge clk); #1;
        if (fl !== 0 || act !== 0) begin bad = bad + 1; $display("not running: floor %0d active %b", fl, act); end
        $display("%0d cases, %0d wrong: %s", n + 2, bad, bad ? "FAIL" : "PASS");
        $finish;
    end
endmodule
