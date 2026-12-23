// HDMI (not just DVI) channel encoder: video data periods with preamble + guard bands,
// and one data island per frame carrying an AVI InfoFrame (from avi_infoframe.vh).
// Inputs x/y are the raw timing counters (including blanking), aligned with de/hs/vs/rgb.
// Latency: 2 clocks from inputs to sym*.
module hdmi_tx #(
    parameter H_ACTIVE = 1280,
    parameter H_TOTAL  = 1650,
    parameter V_ACTIVE = 720,
    parameter V_TOTAL  = 750,
    parameter DI_LINE  = 735,    // a vertical-blanking line
    parameter DI_X     = 1290,   // start of data island preamble (inside horizontal front porch)
    parameter HDMI     = 1,      // 0 = plain DVI (no preambles, guard bands or data islands)
    parameter VIC      = 4       // CEA-861 video code sent in the AVI InfoFrame (4, 19 or 34)
) (
    input  wire        clk,
    input  wire        rst,
    input  wire [11:0] x,
    input  wire [11:0] y,
    input  wire        de,
    input  wire        hs,
    input  wire        vs,
    input  wire [7:0]  r,
    input  wire [7:0]  g,
    input  wire [7:0]  b,
    output reg  [9:0]  sym0,   // blue  / sync + packet header
    output reg  [9:0]  sym1,   // green
    output reg  [9:0]  sym2    // red
);
    `include "avi_infoframe.vh"
    localparam [63:0] PKT_SP0 = (VIC == 1)  ? PKT_SP0_VIC1  :
                                (VIC == 19) ? PKT_SP0_VIC19 :
                                (VIC == 34) ? PKT_SP0_VIC34 : PKT_SP0_VIC4;
    localparam [63:0] PKT_SP1 = 64'd0, PKT_SP2 = 64'd0, PKT_SP3 = 64'd0;

    function [9:0] terc4;
        input [3:0] d;
        case (d)
            4'b0000: terc4 = 10'b1010011100;
            4'b0001: terc4 = 10'b1001100011;
            4'b0010: terc4 = 10'b1011100100;
            4'b0011: terc4 = 10'b1011100010;
            4'b0100: terc4 = 10'b0101110001;
            4'b0101: terc4 = 10'b0100011110;
            4'b0110: terc4 = 10'b0110001110;
            4'b0111: terc4 = 10'b0100111100;
            4'b1000: terc4 = 10'b1011001100;
            4'b1001: terc4 = 10'b0100111001;
            4'b1010: terc4 = 10'b0110011100;
            4'b1011: terc4 = 10'b1011000110;
            4'b1100: terc4 = 10'b1010001110;
            4'b1101: terc4 = 10'b1001110001;
            4'b1110: terc4 = 10'b0101100011;
            default: terc4 = 10'b1011000011;
        endcase
    endfunction

    // ---------------- Period decode (cycle t) ----------------
    wire next_line_active = (y == V_TOTAL - 1) || (y < V_ACTIVE - 1);
    wire vid_pre = HDMI && next_line_active && (x >= H_TOTAL - 10) && (x < H_TOTAL - 2);
    wire vid_gb  = HDMI && next_line_active && (x >= H_TOTAL - 2);

    wire di_line = HDMI && (y == DI_LINE);
    wire di_pre  = di_line && (x >= DI_X)      && (x < DI_X + 8);
    wire di_gb   = di_line && (((x >= DI_X + 8)  && (x < DI_X + 10)) ||
                               ((x >= DI_X + 42) && (x < DI_X + 44)));
    wire di_dat  = di_line && (x >= DI_X + 10) && (x < DI_X + 42);

    wire [11:0] di_off = x - (DI_X + 10);
    wire [4:0]  di_i   = di_off[4:0];          // packet pixel index 0..31
    wire [5:0]  bi     = {di_i, 1'b0};         // subpacket bit index 2*i

    wire [3:0] d0 = di_gb ? {2'b11, vs, hs}
                          : {(di_i != 5'd0), PKT_HDR[di_i], vs, hs};
    wire [3:0] d1 = {PKT_SP3[bi],     PKT_SP2[bi],     PKT_SP1[bi],     PKT_SP0[bi]};
    wire [3:0] d2 = {PKT_SP3[bi + 1], PKT_SP2[bi + 1], PKT_SP1[bi + 1], PKT_SP0[bi + 1]};

    // Control period CTL0..3: video preamble = 1000, data island preamble = 1010 (CTL0..CTL3)
    wire [1:0] ctl10 = (vid_pre || di_pre) ? 2'b01 : 2'b00;  // {CTL1, CTL0}
    wire [1:0] ctl32 = di_pre              ? 2'b01 : 2'b00;  // {CTL3, CTL2}

    // ---------------- TMDS encoders (1 clock latency) ----------------
    wire [9:0] q0, q1, q2;
    tmds_encoder enc0 (.clk(clk), .rst(rst), .data(b), .ctrl({vs, hs}), .de(de), .q(q0));
    tmds_encoder enc1 (.clk(clk), .rst(rst), .data(g), .ctrl(ctl10),    .de(de), .q(q1));
    tmds_encoder enc2 (.clk(clk), .rst(rst), .data(r), .ctrl(ctl32),    .de(de), .q(q2));

    // ---------------- Stage t+1: register period type and TERC4 symbols ----------------
    localparam M_TMDS = 2'd0, M_VGB = 2'd1, M_DGB = 2'd2, M_DAT = 2'd3;
    reg [1:0] mode;
    reg [9:0] t0, t1, t2;
    always @(posedge clk) begin
        mode <= vid_gb ? M_VGB : di_gb ? M_DGB : di_dat ? M_DAT : M_TMDS;
        t0   <= terc4(d0);
        t1   <= terc4(d1);
        t2   <= terc4(d2);
    end

    // ---------------- Stage t+2: output mux ----------------
    always @(posedge clk) begin
        case (mode)
            M_VGB: begin sym0 <= 10'b1011001100; sym1 <= 10'b0100110011; sym2 <= 10'b1011001100; end
            M_DGB: begin sym0 <= t0;             sym1 <= 10'b0100110011; sym2 <= 10'b0100110011; end
            M_DAT: begin sym0 <= t0;             sym1 <= t1;             sym2 <= t2;             end
            default: begin sym0 <= q0;           sym1 <= q1;             sym2 <= q2;             end
        endcase
    end
endmodule
