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
// maths: Gowin synthesis and simulation can disagree on it). The vertical blend first, once per cell: the left
// neighbour's is the one before (the bilinear sum is exact in either order, rounded only at the end).
// Latency: 7 clocks for every mode, so switching never shifts the syncs. mode is taken in blanking: a line has one.
module smooth #(
    parameter CELL_LOG2 = 2     // cells of 2^CELL_LOG2 pixels square (2: 4 x 4; 1: 2 x 2, weights (2 s + 1)/4)
) (
    input  wire        clk,
    input  wire [1:0]  mode,
    input  wire [7:0]  r_i, g_i, b_i,
    input  wire        de_i, hs_i, vs_i,
    input  wire [11:0] x_i,
    input  wire [11:0] y_i,         // may step up to a line's blanking before x_i's line starts
    output reg  [7:0]  r, g, b,
    output reg         de_o, hs_o, vs_o,
    output reg  [11:0] x_o
);
    localparam L = 7;
    localparam CELL = 1 << CELL_LOG2;
    wire [11:0] xc_i = x_i >> CELL_LOG2, yc_i = y_i >> CELL_LOG2;   // (the cell)
    wire [1:0]  xs_i = x_i & (CELL - 1), ys_i = y_i & (CELL - 1);     // (the pixel's phase in it)

    // sync / x delay line (L clocks): a ring of 8 in LUT RAM (L - 1 = 6 clocks), then the
    // output register. dlr = what entered L - 1 clocks ago.
    reg [14:0] dlm [0:7];
    reg [2:0]  dwp = 3'd0;
    integer i;
    initial for (i = 0; i < 8; i = i + 1) dlm[i] = 15'd0;
    wire [14:0] dlr = dlm[dwp + 3'd2];
    always @(posedge clk) begin
        dlm[dwp] <= {de_i, hs_i, vs_i, x_i};
        dwp <= dwp + 1'b1;
        {de_o, hs_o, vs_o, x_o} <= dlr;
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

    // stage 1: the pixel, its sub-cell position and edge flags (m1: this line's mode)
    reg [1:0]  sx1, sy1;
    reg [1:0]  m1 = 2'd0;
    reg        new1, left1, top1;
    always @(posedge clk) begin
        p1 <= {r_i, g_i, b_i};
        sx1 <= xs_i; sy1 <= ys_i;
        if (!de_i) m1 <= mode;
        new1 <= (xs_i == 2'd0);
        left1 <= (xc_i == 12'd0);
        top1 <= (yc_i == 12'd0);
    end

    // stages 2..4: a new cell (flagged by new2, new3) goes down the vertical lerp; the weights (8 = all own; left column
    // and top row: no neighbour), wx with each pixel down to the horizontal one
    reg        new2, new3;
    reg [3:0]  wx2, wx3, wx4, wx5, wy2;
    always @(posedge clk) begin
        new2 <= new1; new3 <= new2;
        wx2 <= (m1 != 2'd0 && !left1) ? ({1'b0, sx1, 1'b1} << (2 - CELL_LOG2)) : 4'd8;   // ((2 s + 1) / 2 CELL, in 8ths)
        wy2 <= (m1[1] && !top1) ? ({1'b0, sy1, 1'b1} << (2 - CELL_LOG2)) : 4'd8;
        wx3 <= wx2; wx4 <= wx3; wx5 <= wx4;
    end

    // stages 2..4: vertical lerp of the cell and the one above, h = 8 up + (own - up) wy   (0..2040)
    // stages 5..7: horizontal lerp of those of the left cell and this one, v = 8 hl + (ho - hl) wx, out = (v + 32) / 64
    genvar k;
    generate for (k = 0; k < 3; k = k + 1) begin : ch
        // offset binary: each lerp takes e = hi - lo + 2^n (always positive),
        // and the base term subtracts 2^n w in its top bits only -- the same integers as the signed form
        // (no compare, no |.|, no add / subtract mux); w = 8 still passes the own cell through exactly
        // stage 2: biased difference
        reg [7:0]  lu2;
        reg [8:0]  eu2 /* synthesis syn_keep=1 */;
        always @(posedge clk) begin
            lu2 <= pb_q[8*k +: 8];  eu2 <= {1'b1, p1[8*k +: 8]} - {1'b0, pb_q[8*k +: 8]};   // own - up + 256 (1 .. 511)
        end
        // stage 3: 8 up + 4 - 256 w (mod 2^11: only bits 10:8 change; the 4 carries the last stage's rounding, 32 / 8,
        // through both cells' results) and e w (mod 2^11)
        reg [10:0] lu3;
        reg [10:0] pu3 /* synthesis syn_keep=1 */;
        always @(posedge clk) begin
            lu3 <= {lu2[7:5] - wy2[2:0], lu2[4:0], 3'b100};
            pu3 <= eu2 * wy2;
        end
        // stage 4: this cell's vertical result, 8 up + (own - up) w + 4 (4 .. 2044), and the left cell's
        reg [10:0] ho4 = 11'd0, hl4 = 11'd0;
        always @(posedge clk) if (new3) begin ho4 <= lu3 + pu3; hl4 <= ho4; end
        // stage 5: biased horizontal difference ho - hl + 2048
        reg [10:0] lo5;
        reg [11:0] ev5 /* synthesis syn_keep=1 */;
        always @(posedge clk) begin lo5 <= hl4; ev5 <= {1'b1, ho4} - {1'b0, hl4}; end
        // stage 6: 8 lo - 2048 w (mod 2^14) and the product
        reg  [13:0] lo6;
        reg  [13:0] pv6 /* synthesis syn_keep=1 */;
        always @(posedge clk) begin lo6 <= {lo5[10:8] - wx5[2:0], lo5[7:0], 3'b000}; pv6 <= ev5 * wx5; end
        // stage 7: 8 hl + (ho - hl) w, the rounding in it (32 .. 16352): the result
        wire [13:0] v7 = lo6 + pv6;
        always @(posedge clk) begin
            case (k)
                0: b <= dlr[14] ? v7[13:6] : 8'd0;
                1: g <= dlr[14] ? v7[13:6] : 8'd0;
                default: r <= dlr[14] ? v7[13:6] : 8'd0;
            endcase
        end
    end endgenerate
endmodule
