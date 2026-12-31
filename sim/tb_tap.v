// Sample tap test: audio_tap.v against a plain queue, with a reader that stalls. Every sample read, the fill count and
// the drop count must be the queue's, also after the pointers have wrapped and while the FIFO is full.
`timescale 1ns/1ps
module tb_tap;
    reg clk = 0; always #5 clk = ~clk;
    reg valid = 0; reg signed [23:0] l = 0, r = 0; reg pop = 0;
    wire [15:0] q, tap_q; wire [11:0] avail; wire [7:0] drops; wire tap_v;
    audio_tap dut (.clk(clk), .valid(valid), .left(l), .right(r), .pop(pop), .q(q), .avail(avail), .drops(drops), .tap_q(tap_q), .tap_v(tap_v));
    reg [15:0] m [0:131071];                        // the queue: every sample kept, in order
    integer w = 0, rd = 0, lost = 0, bad = 0, made = 0, nread = 0, fulls = 0, c = 0, stall = 0, since = 0, w_d = 0, rd_d = 0;
    always @(negedge clk) begin                     // (inputs change on the falling edge)
        c = c + 1;
        valid = (c % 4 == 0); l = $random; r = $random;
        since = since + 1; pop = 0;
        // stalls: every 5000 samples, 1000 / 2048 / 2100 / 3000 / 9000 samples long
        if (made % 5000 == 4999 && stall == 0) case ((made / 5000) % 5) 0: stall = 1000; 1: stall = 2048; 2: stall = 2100; 3: stall = 3000; default: stall = 9000; endcase
        if (stall == 0 && since >= 4 && avail != 0) begin
            pop = 1; since = 0; nread = nread + 1;
            if (q !== m[rd]) begin bad = bad + 1; if (bad < 4) $display("sample %0d: got %h, want %h", rd, q, m[rd]); end
        end
    end
    always @(posedge clk) begin
        if (avail !== w - rd) begin                 // (avail follows one clock later: checked against the last clock's)
            if (avail !== w_d - rd_d) begin bad = bad + 1; if (bad < 4) $display("fill: got %0d, want %0d", avail, w_d - rd_d); end
        end
        if (drops !== lost[7:0]) begin bad = bad + 1; if (bad < 4) $display("drops: got %0d, want %0d", drops, lost[7:0]); end
        w_d = w; rd_d = rd;
        if (tap_v) begin
            made = made + 1; if (stall != 0) stall = stall - 1;
            if (w_d - rd_d == 2048) begin lost = lost + 1; fulls = fulls + 1; end else begin m[w] = tap_q; w = w + 1; end
        end
        if (pop && w_d != rd_d) rd = rd + 1;
        if (made >= 60000) begin
            $display("%0d samples made, %0d read, %0d dropped while full, %0d wrong", made, nread, lost, bad);
            if (bad == 0 && fulls > 0 && nread > 20000) $display("PASS"); else $display("FAIL");
            $finish;
        end
    end
endmodule
