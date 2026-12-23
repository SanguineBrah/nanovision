// Unit test for oglitch.v on a small frame (W = 64 active pixels, 40 rows).
//  1. amount 0: output == input delayed by 3 clocks (syncs, positions and colours), exactly.
//  2. slip only, amount 255: every glitched pixel is the pixel (x + s) mod W of its own row or the
//     row above, with s constant along a row; rows outside bands pass through.
//  3. hold only: band rows repeat one earlier row.
//  4. pixel only: blocks of 2^(pix+1) equal pixels within a band row (one step smaller on a frame under
//     1280 pixels wide, as this one: oglitch's PIXDN, the LCD's size).
//  5. colour only: crush / XOR / rotation applied exactly.
`timescale 1ns/1ps
module tb_oglitch;
    localparam W = 64, HT = 80, H = 40, VT = 44;
    reg clk = 0; always #5 clk = ~clk;
    reg        stop = 0;
    reg [7:0]  amount = 0; reg [1:0] band = 0; reg [3:0] what = 0; reg [1:0] trig = 0; reg step = 0; reg steady = 0;
    reg [2:0]  crush = 0, pix = 0; reg [1:0] rot = 0; reg [7:0] dxor = 0;
    reg [11:0] hx = 0, vy = 0;
    wire de = hx < W && vy < H;
    wire hs = hx >= W + 4 && hx < W + 8;
    wire vs = vy == H + 1;
    // pixel value encodes the position: r = x, g = y, b = x ^ y
    // (step: rows >= 20 white, rows above black -- one horizontal edge for the picture trigger)
    wire [7:0] ri = !de ? 8'd0 : step ? ((vy >= 20) ? 8'd255 : 8'd0) : hx[7:0];
    wire [7:0] gi = !de ? 8'd0 : step ? ((vy >= 20) ? 8'd255 : 8'd0) : vy[7:0];
    wire [7:0] bi = !de ? 8'd0 : step ? ((vy >= 20) ? 8'd255 : 8'd0) : (hx[7:0] ^ vy[7:0]);
    wire [7:0] r, g, b; wire de_o, hs_o, vs_o; wire [11:0] x_o, y_o;
    oglitch #(.W(W), .CAP(5), .GAP(200)) dut (.clk(clk), .stop(stop), .steady(steady), .amount(amount), .band(band), .what(what), .trig(trig), .crush(crush),
        .pix(pix), .rot(rot), .dxor(dxor), .r_i(ri), .g_i(gi), .b_i(bi), .de_i(de), .hs_i(hs), .vs_i(vs),
        .x_i(de ? hx : 12'd0), .y_i(de ? vy : 12'd0),
        .r(r), .g(g), .b(b), .de_o(de_o), .hs_o(hs_o), .vs_o(vs_o), .x_o(x_o), .y_o(y_o));
    always @(posedge clk) begin
        hx <= (hx == HT - 1) ? 12'd0 : hx + 1'b1;
        if (hx == HT - 1) vy <= (vy == VT - 1) ? 12'd0 : vy + 1'b1;
    end
    // 3-clock reference delay
    reg [42:0] d0, d1, d2;
    always @(posedge clk) begin
        d0 <= {ri, gi, bi, de, hs, vs, de ? hx[7:0] : 8'd0, de ? vy[7:0] : 8'd0};
        d1 <= d0; d2 <= d1;
    end
    wire [7:0] er = d2[42:35], eg = d2[34:27], eb = d2[26:19];
    wire ede = d2[18], ehs = d2[17], evs = d2[16];
    wire [7:0] ex = d2[15:8], ey = d2[7:0];

    integer mode = 0, errs = 0, glitched = 0, rows_s = 0, changes = 0;
    reg [63:0] rowmask = 0, prevmask = 0;
    // at each frame's end (in mode 8): count layout changes from the previous frame
    always @(posedge clk) if (mode == 8 && hx == 0 && vy == H + 2) begin
        if (rowmask != prevmask) changes = changes + 1;
        prevmask = rowmask; rowmask = 0;
    end
    integer row_s; reg row_has;
    // per-row: slip seen in this row (-1 none)
    always @(posedge clk) if (mode != 0) begin
        if (de_o !== ede || hs_o !== ehs || vs_o !== evs) begin errs = errs + 1; if (errs < 5) $display("sync %b%b%b vs %b%b%b x %0d", de_o, hs_o, vs_o, ede, ehs, evs, ex); end
        if (ede) begin
            if (mode == 1) begin
                if ({r, g, b} !== {er, eg, eb}) begin errs = errs + 1; if (errs < 5) $display("pix %h%h%h vs %h%h%h", r, g, b, er, eg, eb); end
            end else if (mode == 2) begin                      // slip
                if ({r, g, b} !== {er, eg, eb}) begin
                    glitched = glitched + 1;
                    if (!((g == ey || g == ey - 1) && b == (r ^ g))) errs = errs + 1;
                    else begin
                        if (!row_has) begin row_s = (r + W - ex) % W; row_has = 1; end
                        else if ((r + W - ex) % W != row_s) errs = errs + 1;
                    end
                end
            end else if (mode == 3) begin                      // hold: same x, an earlier row
                if ({r, g, b} !== {er, eg, eb}) begin
                    glitched = glitched + 1;
                    if (!(r == ex && g < ey && b == (r ^ g))) errs = errs + 1;
                end
            end else if (mode == 4) begin                      // pixel blocks of 4 (pix 2, one step down: PIXDN)
                if ({r, g, b} !== {er, eg, eb}) begin
                    glitched = glitched + 1;
                    if (!(r == (ex & ~8'd3) && g == ey && b == (r ^ g))) errs = errs + 1;
                end
            end else if (mode == 5) begin                      // colour: crush 2, xor 0x55, rot 1 (r<-g, g<-b, b<-r)
                if ({r, g, b} !== {er, eg, eb}) begin
                    glitched = glitched + 1;
                    if (!(r == ((eg & 8'hFC) ^ 8'h55) && g == ((eb & 8'hFC) ^ 8'h55) && b == ((er & 8'hFC) ^ 8'h55)))
                        errs = errs + 1;
                end
            end else if (mode == 8) begin                      // steady: which rows are glitched
                if ({r, g, b} !== {er, eg, eb}) begin glitched = glitched + 1; rowmask[ey] = 1'b1; end
            end else if (mode == 7) begin                      // budget: count glitched pixels
                if ({r, g, b} !== {er, eg, eb}) glitched = glitched + 1;
            end else if (mode == 6) begin                      // picture trigger: bands only right after the edge
                if ({r, g, b} !== {er, eg, eb}) begin
                    glitched = glitched + 1;
                    if (ey < 21 || ey > 28) begin errs = errs + 1; if (errs < 5) $display("band at row %0d", ey); end
                end
            end
        end
        if (ehs && !d1[17]) row_has = 0;
    end
    task run_frames(input integer m, input integer n);
        begin
            @(posedge clk); while (!(hx == 0 && vy == 0)) @(posedge clk);
            repeat (8) @(posedge clk);
            mode = m; glitched = 0; row_has = 0;
            repeat (n * HT * VT) @(posedge clk);
            mode = 0;
            $display("mode %0d: glitched pixels %0d, errors so far %0d", m, glitched, errs);
        end
    endtask
    initial begin
        repeat (10) @(posedge clk);
        run_frames(1, 3);
        amount = 255; band = 1;
        what = 4'b0001; run_frames(2, 4); if (glitched == 0) errs = errs + 1;
        what = 4'b0010; run_frames(3, 4); if (glitched == 0) errs = errs + 1;
        what = 4'b1000; pix = 2; run_frames(4, 4); if (glitched == 0) errs = errs + 1;
        what = 4'b0100; crush = 2; dxor = 8'h55; rot = 1; run_frames(5, 4); if (glitched == 0) errs = errs + 1;
        // picture trigger: only the black -> white edge at row 20 may start a band (band <= 7 rows)
        step = 1; trig = 1; band = 0; crush = 0; rot = 0; run_frames(6, 4); if (glitched == 0) errs = errs + 1;
        step = 0; trig = 0;
        // budget: amount below 192 -> at most CAP = 5 glitched rows per frame, however long the bands
        amount = 128; band = 3; what = 4'b0100; dxor = 8'h55;
        run_frames(7, 4);
        // (token bucket: CAP saved up + one per 8 rows -> over 4 frames of 40 rows at most 5 + 20 rows)
        if (glitched == 0 || glitched > (5 + 4 * 40 / 8) * W) begin errs = errs + 1; $display("budget broken: %0d pixels", glitched); end
        amount = 255;
        // steady (reduced-flash mode): the random layout holds for 16 frames -> over 34 frames at
        // most 3 changes (2 refreshes + the first frame)
        amount = 40; band = 0; steady = 1; changes = 0; prevmask = 0; rowmask = 0;
        run_frames(8, 34);
        $display("steady: layout changes %0d in 34 frames", changes);
        if (glitched == 0 || changes > 3) errs = errs + 1;
        steady = 0; changes = 0; prevmask = 0; rowmask = 0;
        run_frames(8, 34);
        $display("not steady: layout changes %0d in 34 frames", changes);
        if (changes < 20) errs = errs + 1;
        amount = 255;
        stop = 1; what = 4'b1111; repeat (2 * HT) @(posedge clk); run_frames(1, 2);
        if (errs == 0) $display("PASS"); else $display("FAIL (%0d errors)", errs);
        $finish;
    end
endmodule
