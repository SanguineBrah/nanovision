// Visual check of noise_field.v: drives the timing for two frames and dumps the final field
// (480x270) to noise.txt.  +w=<hex 40-bit weights> +drift=<n>
// +pic: instead, the picture layer alone (other weights 0, picture weight 255) over a known
// picture; every cell of the field must be picture(row / 2, column / 2) * 255 / 256.
`timescale 1ns/1ps
module tb_noise;
    reg clk = 0; always #5 clk = ~clk;
    reg [11:0] x = 0, y = 0;
    localparam HT = 2200, VT = 1125;
    wire de = (x < 1920) && (y < 1080);
    always @(posedge clk) begin
        x <= (x == HT - 1) ? 0 : x + 1;
        if (x == HT - 1) y <= (y == VT - 1) ? 0 : y + 1;
    end
    reg [39:0] wts; reg [7:0] drift; reg [3:0] grad; reg [7:0] w_pic = 8'd0;
    wire [14:0] pic_a; reg [7:0] pic_q;
    reg [7:0] pmem [0:240*135-1];
    always @(posedge clk) pic_q <= pmem[pic_a];
    wire [8:0] qa; wire [7:0] qb; wire [8:0] ready;
    noise_field u (.clk(clk), .rst(1'b0), .x(x), .y(y), .de(de), .weights(wts), .drift(drift), .gradient(grad), .w_rd(w_pic), .rd_addr(pic_a), .rd_q(pic_q), .pic_thr(8'd128), .pic_need(1'b0), .new_seed(1'b0),
                   .ra_buf(2'd0), .ra_addr(9'd0), .ra_q(qa), .rb_buf(2'd1), .rb_addr(9'd0), .rb_q(qb), .rows_ready(ready));
    reg [7:0] img [0:270*480-1];
    integer i, fd, frames = 0, late = 0, bad = 0, exp_v, nfr;
    always @(posedge clk) begin
        if (u.g_we) img[u.grow * 480 + u.g_waddr] <= u.g_wdata;
        if (x == 0 && y == 1080) begin
            frames = frames + 1;
            if (frames > 1 && ready != 270) late = late + 1;
        end
    end
    initial begin
        if (!$value$plusargs("w=%h", wts)) wts = 40'h0A_19_32_64_C8;
        if (!$value$plusargs("drift=%d", drift)) drift = 8'd64;
        if (!$value$plusargs("grad=%h", grad)) grad = 4'h0;
        for (i = 0; i < 240 * 135; i = i + 1) pmem[i] = (i * 37 + (i / 240) * 11) & 255;
        if ($test$plusargs("pic")) begin wts = 40'd0; w_pic = 8'd255; end
        if (!$value$plusargs("frames=%d", nfr)) nfr = 3;
        wait (frames == nfr);
        if ($test$plusargs("pic")) begin
            for (i = 0; i < 270 * 480; i = i + 1) begin
                exp_v = (pmem[(i / 480 / 2) * 240 + (i % 480) / 2] * 255) >> 8;
                if (img[i] !== exp_v[7:0]) begin
                    bad = bad + 1;
                    if (bad < 5) $display("cell row %0d col %0d: %0d, expected %0d", i / 480, i % 480, img[i], exp_v);
                end
            end
            $display("picture layer: %0d cells checked, %0d wrong: %s", 270 * 480, bad, bad ? "FAIL" : "PASS");
        end
        fd = $fopen("noise.txt", "w");
        for (i = 0; i < 270 * 480; i = i + 1) $fdisplay(fd, "%0d", img[i]);
        $fclose(fd);
        $display("frames %0d, frames where not all rows were ready by vblank: %0d: %s", frames, late, late ? "FAIL" : "PASS");
        $finish;
    end
endmodule
