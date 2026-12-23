// Audio receiver test: i2s_rx against a PCM1808 (slave, I2S) model -- every sample must arrive intact.
// (iverilog -g2012 -o tb_audio.vvp tb_audio.v ../src/i2s_rx.v; vvp tb_audio.vvp)
`timescale 1ns/1ps
module tb_audio;
    reg clk = 0; always #6.734 clk = ~clk;
    wire scki, bck, lrck; reg dout = 0;
    wire signed [23:0] l, r; wire v;
    i2s_rx rx (.clk(clk), .rst(1'b0), .scki(scki), .bck(bck), .lrck(lrck), .dout(dout), .left(l), .right(r), .valid(v));
    reg [23:0] word = 0; reg lr_prev = 1; integer idx = 0, k = 0;     // lr_prev = 1: the first left word loads
    reg [23:0] sentL [0:63], sentR [0:63];
    integer nf = 0, bad = 0, nchk = 0;
    initial for (k = 0; k < 64; k = k + 1) begin sentL[k] = 24'h800001 ^ (k * 24'h01A2B3); sentR[k] = 24'h7FFFFE ^ (k * 24'h0C0FFE); end
    integer fl = 0, fr = 0;
    always @(negedge bck) begin
        #1;
        if (lrck != lr_prev) begin
            lr_prev = lrck; idx = 0;
            if (!lrck) begin word = sentL[fl % 64]; fl = fl + 1; end
            else begin word = sentR[fr % 64]; fr = fr + 1; end
        end else idx = idx + 1;
        #9 dout = (idx >= 1 && idx <= 24) ? word[24 - idx] : 1'b0;     // ~10 ns output delay
    end
    always @(posedge clk) if (v) begin
        if (nf >= 2) begin
            nchk = nchk + 1;
            if (l !== sentL[(nf) % 64] || r !== sentR[(nf) % 64]) begin
                bad = bad + 1;
                if (bad < 4) $display("frame %0d: got %h %h want %h %h", nf, l, r, sentL[nf % 64], sentR[nf % 64]);
            end
        end
        nf = nf + 1;
    end

    initial begin
        wait (nf == 40);
        $display("receiver: %0d frames checked, %0d wrong", nchk, bad);
        $display("%s", (nchk > 0 && bad == 0) ? "PASS" : "FAIL");
        $finish;
    end
endmodule
