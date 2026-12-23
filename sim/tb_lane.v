// lane_ram: the SDPB primitive (Gowin simulation library) against a plain model, random traffic.
`timescale 1ns/1ps
module tb_lane;
    reg clk = 0; always #5 clk = ~clk;
    reg we = 0; reg [2:0] wl = 0; reg [8:0] wa = 0, ra = 0; reg [3:0] wd = 0;
    wire [11:0] q;
    lane_ram #(.LANES(3), .W(4)) dut (.clk(clk), .we(we), .wl(wl), .wa(wa), .wd(wd), .ra(ra), .q(q));
    reg [3:0] rm [0:2][0:511];
    reg [11:0] exp_q;
    integer i, l, bad = 0, n = 0;
    initial begin
        for (l = 0; l < 3; l = l + 1) for (i = 0; i < 512; i = i + 1) rm[l][i] = 0;
        // clear through the port
        for (i = 0; i < 512; i = i + 1) begin
            @(negedge clk) we = 1; wl = 3'b111; wa = i; wd = 0;
        end
        for (i = 0; i < 20000; i = i + 1) begin
            @(negedge clk);
            we = $random; wl = 3'b001 << ($unsigned($random) % 3); wa = $random; wd = $random; ra = $random;
            exp_q = {rm[2][ra], rm[1][ra], rm[0][ra]};
            @(posedge clk); #1;
            if (we) for (l = 0; l < 3; l = l + 1) if (wl[l]) rm[l][wa] = wd;
            if (we && wa == ra) ; // read-during-write at the same address: not used, skip
            else begin n = n + 1; if (q !== exp_q) bad = bad + 1; end
        end
        $display("lane_ram: %0d reads, %0d wrong", n, bad);
        if (bad) $display("FAIL"); else $display("PASS");
        $finish;
    end
endmodule
