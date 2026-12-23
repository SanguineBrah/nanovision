// Generation crossfade: with a slow automaton (one generation every frame_div + 1 frames) each new
// generation would land in one frame and then hold -- a visible stutter. The compositor's mix
// (feedback weight) gets a floor of 256 - 256 / r, r = the frames left in this generation's step
// counting the current one: the automaton's weight runs 1/N, 1/(N-1), ... 1, which is a straight-line
// fade from the previous picture to the new generation (exact for a still feedback, close otherwise).
// While it is on (feedback.v): the decay is held at 255 (else the mostly-fed-back picture dims during
// the step and recovers at its end: a sawtooth flicker at 30/N Hz), the noise field's local mix
// modulation is ignored (else regions lag and catch up at the step's end), and the colour shift pauses.
//
// pos is the automaton's div_cnt: 1 on the frame a generation is computed, counting up to div, then 0
// on the step's last frame. Above 16 frames per generation the fade is linear over the last 16.
// Inputs change only in vertical blanking; the outputs follow one clock later.
module xfade (
    input  wire       clk,
    input  wire       en,          // register 4 [8]
    input  wire       run,         // the automaton advances
    input  wire [7:0] div,         // frames per generation - 1 (the automaton's effective frame_div)
    input  wire [7:0] pos,         // its div_cnt
    output reg  [7:0] mix_floor = 8'd0,
    output reg        active = 1'b0
);
    wire [8:0] rem = {1'b0, div} + 9'd2 - {1'b0, pos};
    wire [4:0] r = (pos == 8'd0 || rem[8] || rem == 9'd0) ? 5'd1 : (rem > 9'd16) ? 5'd16 : rem[4:0];
    function [7:0] tbl; input [4:0] k;              // round(256 - 256 / k)
        case (k)
            5'd2: tbl = 8'd128;  5'd3: tbl = 8'd171;  5'd4: tbl = 8'd192;  5'd5: tbl = 8'd205;
            5'd6: tbl = 8'd213;  5'd7: tbl = 8'd219;  5'd8: tbl = 8'd224;  5'd9: tbl = 8'd228;
            5'd10: tbl = 8'd230; 5'd11: tbl = 8'd233; 5'd12: tbl = 8'd235; 5'd13: tbl = 8'd236;
            5'd14: tbl = 8'd238; 5'd15: tbl = 8'd239; 5'd16: tbl = 8'd240;
            default: tbl = 8'd0;
        endcase
    endfunction
    always @(posedge clk) begin
        active    <= en && run && div != 8'd0;
        mix_floor <= (en && run && div != 8'd0) ? tbl(r) : 8'd0;
    end
endmodule
