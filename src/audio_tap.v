// Audio sample tap for the brain: the audio analysis runs in the brain (firmware/bl616_brain/audio.c),
// from these samples.
//
//   mono = top 16 bits of (L + R) / 2, averaged over 2 samples:
//   fs / 2 = 24.2 kHz, 16-bit signed, into a FIFO the control link drains ('S' command,
//   ctrl_regs.v). A full FIFO drops new samples and counts them (`drops`, wraps).
// The pair average is a weak anti-alias filter (null at 24 kHz); the features are envelopes of
// bands below ~2 kHz and of the treble's energy (which loses what lies above 12 kHz).
// (4-sample averages at 12 kHz lose too much treble and level.)
module audio_tap #(
    parameter AW = 11                       // FIFO depth 2^AW samples (2048: 85 ms)
) (
    input  wire               clk,
    input  wire               valid,
    input  wire signed [23:0] left,
    input  wire signed [23:0] right,
    input  wire               pop,          // take the oldest sample (q shows the next one 2 clocks later)
    output reg         [15:0] q = 16'd0,    // the oldest sample
    output reg         [AW:0] avail = 0,    // samples in the FIFO
    output reg          [7:0] drops = 8'd0,
    output wire        [15:0] tap_q,        // each mono sample as it is made (24 kHz; attractor.v's portrait)
    output wire               tap_v
);
    // (explicit sign extension, no signed arithmetic: Gowin synthesis and simulation can disagree on it)
    wire [24:0] sum = {left[23], left} + {right[23], right};
    wire [16:0] m17 = {sum[24], sum[24:9]};
    reg  [16:0] acc = 17'd0;
    wire [16:0] tot = acc + m17;
    reg                n = 1'b0;
    reg                put = 1'b0;
    reg         [15:0] pd = 16'd0;
    assign tap_q = pd, tap_v = put;

    reg [15:0] mem [0:(1 << AW) - 1];
    reg [AW:0] wp = 0, rp = 0;
    wire [AW:0] fill = wp - rp;             // 0 .. 2^AW: the top bit alone means full (its own width: the pointers wrap)
    always @(posedge clk) begin
        put <= 1'b0;
        if (valid) begin
            n <= ~n;
            if (n) begin
                pd  <= tot[16:1];
                put <= 1'b1;
                acc <= 17'd0;
            end else acc <= tot;
        end
        if (put) begin
            if (fill[AW]) drops <= drops + 1'b1;
            else begin mem[wp[AW-1:0]] <= pd; wp <= wp + 1'b1; end
        end
        if (pop && fill != 0) rp <= rp + 1'b1;
        q     <= mem[rp[AW-1:0]];
        avail <= fill;
    end
endmodule
