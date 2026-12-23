`timescale 1ns/1ps
module tb_seqmul;
    reg clk = 0; always #5 clk = ~clk;
    reg start = 0; reg signed [19:0] a, b; wire signed [39:0] p; wire done, busy;
    seqmul #(.W(20)) u (.clk(clk), .start(start), .a(a), .b(b), .p(p), .done(done), .busy(busy));
    integer i, bad = 0; reg signed [39:0] want;
    initial begin
        for (i = 0; i < 2000; i = i + 1) begin
            a = $random % 300000; b = $random % 300000;
            if (i < 4) begin a = (i & 1) ? -20'sd5 : 20'sd7; b = (i & 2) ? -20'sd3 : 20'sd0; end
            want = a * b;
            @(posedge clk) start <= 1; @(posedge clk) start <= 0;
            wait (done); @(posedge clk);
            if (p !== want) begin bad = bad + 1; if (bad < 5) $display("%0d * %0d = %0d, got %0d", a, b, want, p); end
        end
        $display("seqmul: %0d products, %0d wrong: %s", i, bad, bad ? "FAIL" : "PASS"); $finish;
    end
endmodule
