// Sequential signed multiplier (shift-and-add, W + 1 clocks per product, no DSP blocks).
// Pulse `start` with a and b; `p` = a * b is valid when `done` pulses (and stays until the next
// start). For maths that runs once per frame or per row, where a DSP block would sit idle.
// Magnitudes are multiplied with the usual shift-right scheme (one W+1-bit adder), then the sign
// is applied.
module seqmul #(
    parameter W = 20
) (
    input  wire                 clk,
    input  wire                 start,
    input  wire signed [W-1:0]  a,
    input  wire signed [W-1:0]  b,
    output reg  signed [2*W-1:0] p = 0,
    output reg                  done = 1'b0,
    output wire                 busy
);
    reg [W-1:0] ma;                  // |a|
    reg [W:0]   hi;                  // running high half (+ carry)
    reg [W-1:0] lo;                  // |b| shifting out, product low half shifting in
    reg         neg;
    reg [5:0]   n = 6'd0;
    wire [W:0]  sum = hi + (lo[0] ? {1'b0, ma} : {(W+1){1'b0}});
    wire [2*W-1:0] mag = {hi[W-1:0], lo};
    assign busy = (n != 0);
    always @(posedge clk) begin
        done <= 1'b0;
        if (start) begin
            ma  <= a[W-1] ? -a : a;
            lo  <= b[W-1] ? -b : b;
            hi  <= {(W+1){1'b0}};
            neg <= a[W-1] ^ b[W-1];
            n   <= W + 1;
        end else if (n > 1) begin
            {hi, lo} <= {1'b0, sum, lo[W-1:1]};
            n <= n - 1'b1;
        end else if (n == 1) begin
            p    <= neg ? -$signed(mag) : $signed(mag);
            done <= 1'b1;
            n    <= 6'd0;
        end
    end
endmodule
