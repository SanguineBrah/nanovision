// Output smoothing: bilinear interpolation between the cells (4x4 pixels; 2x2 at CELL_LOG2 1) of the compositor's picture,
// on the way to the display only (feedback and the CA still see crisp cells).
//
//   mode 0  off (cells shown as blocks; exact pass-through)
//   mode 1  horizontal: each pixel blends its cell with the cell to its left
//   mode 2  bilinear: also with the row above (kept in a one-row cell buffer)
//
// Each pixel at sub-cell position (sx, sy) takes weights (2 sx + 1)/8 and (2 sy + 1)/8 toward its own
// cell, the rest from the left / upper neighbour: the picture moves 2 pixels right and down, and the
// left column / top row (no neighbour) use their own cell. Unsigned sign-magnitude lerps (no signed
// maths: Gowin synthesis and simulation can disagree on it). Latency: 8 clocks for every mode, so switching never shifts the syncs.
module smooth #(
    parameter CELL_LOG2 = 2     // cells of 2^CELL_LOG2 pixels square (2: 4 x 4; 1: 2 x 2, weights (2 s + 1)/4)
) (
    input  wire        clk,
    input  wire [1:0]  mode,
    input  wire [7:0]  r_i, g_i, b_i,
    input  wire        de_i, hs_i, vs_i,
    input  wire [11:0] x_i, y_i,
    output reg  [7:0]  r, g, b,
    output reg         de_o, hs_o, vs_o,
    output reg  [11:0] x_o, y_o
);
    localparam L = 8;
    localparam CELL = 1 << CELL_LOG2;
    wire [11:0] xc_i = x_i >> CELL_LOG2, yc_i = y_i >> CELL_LOG2;   // (the cell)
    wire [1:0]  xs_i = x_i & (CELL - 1), ys_i = y_i & (CELL - 1);     // (the pixel's phase in it)

    // sync / position delay line (L clocks): a ring of 8 in LUT RAM (L - 1 = 7 clocks), then the
    // output register. dlr = what entered L - 1 clocks ago.
    reg [26:0] dlm [0:7];
    reg [2:0]  dwp = 3'd0;
    integer i;
    initial for (i = 0; i < 8; i = i + 1) dlm[i] = 27'd0;
    wire [26:0] dlr = dlm[dwp + 3'd1];
    always @(posedge clk) begin
        dlm[dwp] <= {de_i, hs_i, vs_i, x_i, y_i};
        dwp <= dwp + 1'b1;
        {de_o, hs_o, vs_o, x_o, y_o} <= dlr;
    end

    // one row of cells (the row above): written from the last line of each grid row -- its pixel at the SAME
    // sub-cell phase as the own cell's sample (0), written a clock later (p1, at phase 1: after that cell's read).
    // (Another phase, e.g. 3, would put the two samples 3 px apart: where a column program moves the cells off
    // the screen's grid (a drum's rim, a mirror) the vertical blend would slide the content up to 3 px across each
    // grid row's lines -- a sawtooth, an "interlaced" look. Grid-aligned cells are the same either way.)
    reg [23:0] pb [0:511];
    reg [23:0] pb_q;
    reg [23:0] p1;
    always @(posedge clk) begin
        pb_q <= pb[xc_i[8:0]];
        if (de_i && ys_i == CELL - 1 && xs_i == 2'd1) pb[xc_i[8:0]] <= p1;
    end

    // stage 1: the pixel, its sub-cell position and edge flags
    reg [1:0]  sx1, sy1, m1;
    reg        new1, left1, top1;
    always @(posedge clk) begin
        p1 <= {r_i, g_i, b_i};
        sx1 <= xs_i; sy1 <= ys_i; m1 <= mode;
        new1 <= (xs_i == 2'd0);
        left1 <= (xc_i == 12'd0);
        top1 <= (yc_i == 12'd0);
    end

    // stage 2: the four cells (A B above, C D this row; D = own cell) and the weights (8 = all own)
    reg [23:0] ca = 24'd0, cb = 24'd0, cc = 24'd0, cd = 24'd0;
    reg [3:0]  wx2, wy2;
    always @(posedge clk) begin
        if (new1) begin
            cd <= p1;              cc <= left1 ? p1 : cd;
            cb <= pb_q;            ca <= left1 ? pb_q : cb;
        end
        wx2 <= (m1 != 2'd0) ? ({1'b0, sx1, 1'b1} << (2 - CELL_LOG2)) : 4'd8;   // ((2 s + 1) / 2 CELL, in 8ths)
        wy2 <= (m1[1] && !top1) ? ({1'b0, sy1, 1'b1} << (2 - CELL_LOG2)) : 4'd8;
    end

    // stages 3..5: horizontal lerps, h = 8 lo + (hi - lo) w   (0..2040)
    // stages 6..8: vertical lerp of those, v = 8 hu + (hd - hu) w, out = (v + 32) / 64
    genvar k;
    generate for (k = 0; k < 3; k = k + 1) begin : ch
        // offset binary: each lerp takes e = hi - lo + 2^n (always positive),
        // and the base term subtracts 2^n w in its top bits only -- the same integers as the signed form
        // (no compare, no |.|, no add / subtract mux); w = 8 still passes the own cell through exactly
        // stage 3: biased differences
        reg [7:0]  lu3, ld3;
        reg [8:0]  eu3 /* synthesis syn_keep=1 */;
        reg [8:0]  ed3 /* synthesis syn_keep=1 */;
        reg [3:0]  wx3, wy3;
        always @(posedge clk) begin
            lu3 <= ca[8*k +: 8];  eu3 <= {1'b1, cb[8*k +: 8]} - {1'b0, ca[8*k +: 8]};   // b - a + 256 (1 .. 511)
            ld3 <= cc[8*k +: 8];  ed3 <= {1'b1, cd[8*k +: 8]} - {1'b0, cc[8*k +: 8]};
            wx3 <= wx2; wy3 <= wy2;
        end
        // stage 4: 8 lo - 256 w (mod 2^11: only bits 10:8 change) and e w (mod 2^11)
        reg [10:0] lu4, ld4;
        reg [10:0] pu4 /* synthesis syn_keep=1 */;
        reg [10:0] pd4 /* synthesis syn_keep=1 */;
        reg [3:0]  wy4;
        always @(posedge clk) begin
            lu4 <= {lu3[7:5] - wx3[2:0], lu3[4:0], 3'b000};
            ld4 <= {ld3[7:5] - wx3[2:0], ld3[4:0], 3'b000};
            pu4 <= eu3 * wx3;  pd4 <= ed3 * wx3;
            wy4 <= wy3;
        end
        // stage 5: horizontal results, 8 lo + (hi - lo) w (0 .. 2040)
        reg [10:0] hu5, hd5;
        reg [3:0]  wy5;
        always @(posedge clk) begin hu5 <= lu4 + pu4; hd5 <= ld4 + pd4; wy5 <= wy4; end
        // stage 6: biased vertical difference hd - hu + 2048
        reg [10:0] lo6;
        reg [11:0] ev6 /* synthesis syn_keep=1 */;
        reg [3:0]  wy6;
        always @(posedge clk) begin lo6 <= hu5; ev6 <= {1'b1, hd5} - {1'b0, hu5}; wy6 <= wy5; end
        // stage 7: 8 (lo + 4) - 2048 w (mod 2^14) and the product
        wire [10:0] lo6p = lo6 + 11'd4;
        reg  [13:0] lo7;
        reg  [13:0] pv7 /* synthesis syn_keep=1 */;
        always @(posedge clk) begin lo7 <= {lo6p[10:8] - wy6[2:0], lo6p[7:0], 3'b000}; pv7 <= ev6 * wy6; end
        // stage 8: 8 hu + 32 + (hd - hu) w (32 .. 16352)
        wire [13:0] v8 = lo7 + pv7;
        // stage 8: result
        always @(posedge clk) begin
            case (k)
                0: b <= dlr[26] ? v8[13:6] : 8'd0;
                1: g <= dlr[26] ? v8[13:6] : 8'd0;
                default: r <= dlr[26] ? v8[13:6] : 8'd0;
            endcase
        end
    end endgenerate
endmodule
