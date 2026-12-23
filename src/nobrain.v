// No-brain hint: on a data cable to a computer, Sipeed's debugger firmware stays a
// debugger and the BL616 brain never starts (a boot-time host check, eFuse-locked). When no register write
// has arrived T_FRAMES frames after configuration, a caption over the finished picture says so -- "BRAIN NOT
// RUNNING / POWER FROM A USB CHARGER, / NOT A COMPUTER" -- until the first write, which hides it for good.
// Standalone, the BL616's first write comes ~12 s after power-up; a host's within seconds of starting.
//
// Drawn in glyph pixels of 2 x 2 cells (HDMI 8 px, LCD 4 px): 5 x 7 capitals in 6-pixel slots, 25 slots a
// line, three lines 10 glyph rows apart, white on a black box with a 6-glyph-pixel margin, centred. The
// coordinates come 3 clocks ahead of the picture (the smoothing stage's, as the rxprobe overlay): 3 stages.
`default_nettype none
module nobrain #(
    parameter integer H_ACTIVE = 1920,
    parameter integer V_ACTIVE = 1080,
    parameter integer GPL      = 3,            // log2 of the glyph pixel in screen pixels (CELL_LOG2 + 1)
    parameter integer T_FRAMES = 600           // frames without a write before the caption shows
) (
    input  wire        clk,
    input  wire        f_tick,                 // one clock a frame
    input  wire        wr,                     // a register write arrived
    input  wire        de,
    input  wire [11:0] x, y,                   // 3 clocks ahead of the output
    output reg         on = 1'b0,              // the caption covers this pixel
    output reg  [7:0]  v = 8'd0                // its grey level
);
    localparam integer SLOTS = 25;
    localparam integer BW = 6 * SLOTS + 12, BH = 27 + 12;          // box, glyph pixels
    localparam integer BX0 = (H_ACTIVE - (BW << GPL)) / 2, BY0 = (V_ACTIVE - (BH << GPL)) / 2;
    localparam integer TX0 = BX0 + (6 << GPL), TY0 = BY0 + (6 << GPL);
    localparam integer TW = $clog2(T_FRAMES + 1);

    `include "nobrain_rom.vh"

    reg          seen = 1'b0, show = 1'b0;
    reg [TW-1:0] fr = {TW{1'b0}};
    always @(posedge clk) begin
        if (wr) seen <= 1'b1;
        else if (f_tick && fr != T_FRAMES[TW-1:0]) fr <= fr + 1'b1;
        show <= !seen && !wr && fr == T_FRAMES[TW-1:0];
    end

    // the line's glyph row (changes once a line: registered over several clocks; the box starts >= 76 px in)
    reg  [11:0] ya = 12'd0;
    reg  [4:0]  gy = 5'd0;
    reg  [1:0]  line = 2'd0;
    reg  [2:0]  row = 3'd0;
    reg  [4:0]  rw = 5'd0;
    reg         y_txt = 1'b0, y_txt2 = 1'b0, s_rowon = 1'b0;
    wire [11:0] dy = ya - TY0[11:0];
    always @(posedge clk) begin
        ya      <= y;
        gy      <= dy[GPL+4:GPL];
        y_txt   <= ya >= TY0 && ya < TY0 + (27 << GPL);
        line    <= gy >= 5'd20 ? 2'd2 : gy >= 5'd10 ? 2'd1 : 2'd0;
        rw      <= gy >= 5'd20 ? gy - 5'd20 : gy >= 5'd10 ? gy - 5'd10 : gy;
        y_txt2  <= y_txt;
        row     <= rw[2:0];
        s_rowon <= y_txt2 && rw < 5'd7;
    end

    // stage 1: in the box / in the text; the glyph pixel, column and slot counted along the line from TX0
    localparam [GPL-1:0] PXM = {GPL{1'b1}};
    reg         s1_box = 1'b0, s1_txt = 1'b0;
    reg  [GPL-1:0] s1_px = {GPL{1'b0}};
    reg  [2:0]  s1_col = 3'd0;
    reg  [4:0]  s1_slot = 5'd0;
    always @(posedge clk) begin
        s1_box <= show && de && x >= BX0 && x < BX0 + (BW << GPL) && y >= BY0 && y < BY0 + (BH << GPL);
        s1_txt <= s_rowon && x >= TX0 && x < TX0 + ((6 * SLOTS) << GPL);
        if (x == TX0[11:0]) begin
            s1_px <= {GPL{1'b0}}; s1_col <= 3'd0; s1_slot <= 5'd0;
        end else begin
            s1_px <= s1_px + 1'b1;
            if (s1_px == PXM) begin
                s1_col <= s1_col == 3'd5 ? 3'd0 : s1_col + 1'b1;
                if (s1_col == 3'd5) s1_slot <= s1_slot + 1'b1;
            end
        end
    end
    // stage 2: the glyph code ({line, slot}: no adder)
    reg         s2_box = 1'b0, s2_in = 1'b0;
    reg  [4:0]  s2_c = 5'd0;
    reg  [2:0]  s2_col = 3'd0, s2_row = 3'd0;
    always @(posedge clk) begin
        s2_box <= s1_box;
        s2_in  <= s1_txt;
        s2_c   <= nb_char({line, s1_slot});
        s2_col <= s1_col;
        s2_row <= row;
    end
    // stage 3: the font bit
    wire [4:0] bits = nb_font(s2_c, s2_row);
    always @(posedge clk) begin
        on <= s2_box;
        v  <= (s2_in && s2_col < 3'd5 && bits[3'd4 - s2_col]) ? 8'd255 : 8'd0;
    end
endmodule
`default_nettype wire
