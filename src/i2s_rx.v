// I2S receiver for a PCM1808 ADC in slave mode (MD1 = MD0 = 0, FMT = 0: I2S, 24 bit).
// All clocks are made here from one counter on `clk` (74.25 MHz -> fs = 48.34 kHz):
//   SCKI = clk / 6     (256 fs, the ADC's system clock)
//   BCK  = clk / 24    (64 fs; data changes on the falling edge, sampled on the rising edge)
//   LRCK = clk / 1536  (fs; low = left), changing on BCK falling edges
// In I2S the MSB comes one BCK after each LRCK edge; bits 1..24 of each half frame are the sample.
// `valid` pulses once per frame with both channels (signed 24 bit).
module i2s_rx (
    input  wire        clk,
    input  wire        rst,
    output reg         scki = 1'b0,
    output reg         bck = 1'b0,
    output reg         lrck = 1'b0,
    input  wire        dout,
    output reg  signed [23:0] left = 24'sd0,
    output reg  signed [23:0] right = 24'sd0,
    output reg         valid = 1'b0
);
    reg [10:0] cnt = 11'd0;              // 0..1535: one LR frame
    reg [2:0]  c6 = 3'd0;                // SCKI phase
    reg [4:0]  c24 = 5'd0;               // BCK phase
    reg [2:0]  din_s = 3'd0;             // synchroniser
    reg [23:0] sh = 24'd0;
    reg [4:0]  bitn = 5'd0;              // BCK index within the half frame (0..31)

    always @(posedge clk) begin
        valid <= 1'b0;
        din_s <= {din_s[1:0], dout};
        cnt <= (cnt == 11'd1535) ? 11'd0 : cnt + 1'b1;
        c6  <= (c6 == 3'd5) ? 3'd0 : c6 + 1'b1;
        c24 <= (c24 == 5'd23) ? 5'd0 : c24 + 1'b1;
        if (cnt == 11'd1535) begin c6 <= 3'd0; c24 <= 5'd0; end   // keep everything phase-locked
        if (c24 == 5'd23) bitn <= (cnt == 11'd767 || cnt == 11'd1535) ? 5'd0 : bitn + 1'b1;

        // registered clock outputs (glitch-free)
        scki <= (c6 >= 3'd3);
        bck  <= (c24 >= 5'd12);
        lrck <= (cnt >= 11'd768);

        // sample DOUT a few clocks after the BCK rising edge (c24 == 12), allowing for the
        // output register and the synchroniser
        if (c24 == 5'd15) begin
            if (bitn >= 5'd1 && bitn <= 5'd24) sh <= {sh[22:0], din_s[2]};
            if (bitn == 5'd24) begin
                if (cnt < 11'd768) left <= {sh[22:0], din_s[2]};
                else begin right <= {sh[22:0], din_s[2]}; valid <= 1'b1; end
            end
        end
        if (rst) begin cnt <= 11'd0; c6 <= 3'd0; c24 <= 5'd0; bitn <= 5'd0; end
    end
endmodule
