// DVI 1.0 TMDS encoder: 8 data bits -> 10 transmitted bits, DC balanced.
// One symbol per pixel clock, 2 clocks after its input. Output bit 0 is transmitted first.
// Outside the video (de = 0) the symbol given in aux is sent.
module tmds_encoder (
    input  wire       clk,
    input  wire       rst,
    input  wire [7:0] data,   // pixel component, used when de = 1
    input  wire [9:0] aux,    // the whole symbol, used when de = 0
    input  wire       de,     // display enable (active video)
    output reg  [9:0] q
);
    // ones in 4 bits
    function [2:0] ones4; input [3:0] v;
        case (v)
            4'b0000: ones4 = 3'd0;
            4'b0001, 4'b0010, 4'b0100, 4'b1000: ones4 = 3'd1;
            4'b0111, 4'b1011, 4'b1101, 4'b1110: ones4 = 3'd3;
            4'b1111: ones4 = 3'd4;
            default: ones4 = 3'd2;
        endcase
    endfunction
    function maj; input a, b, c; maj = (a & b) | (a & c) | (b & c); endfunction

    // ---- Stage 1: transition minimisation (XOR or XNOR chain) ----
    // XNOR when more than 4 ones, or 4 with data[0] = 0: that is, 4 or more ones in data[7:1]
    wire s1 = data[1] ^ data[2] ^ data[3], c1 = maj(data[1], data[2], data[3]);
    wire s2 = data[4] ^ data[5] ^ data[6], c2 = maj(data[4], data[5], data[6]);
    wire use_xnor = maj(c1, c2, maj(s1, s2, data[7]));
    // the XOR chain is the parity up to each bit; the XNOR chain inverts its odd bits
    wire [7:0] par;
    genvar i;
    generate
        for (i = 0; i < 8; i = i + 1) begin : g_chain
            assign par[i] = ^data[i:0];
        end
    endgenerate
    wire [7:0] qm1 = par ^ {4{use_xnor, 1'b0}};
    wire [3:0] n = {1'b0, ones4({qm1[7], qm1[5], qm1[3], qm1[1]})} + {1'b0, ones4({qm1[6], qm1[4], qm1[2], qm1[0]})};

    // (registered: qm[8] = 1 for XOR; m = ones - 5, mod 16; bal: as many ones as zeros; neg: fewer)
    reg [8:0] qm = 9'd0;
    reg [3:0] m = 4'd0;
    reg       bal = 1'b0, neg = 1'b0, de1 = 1'b0;
    reg [9:0] a1 = 10'd0;
    always @(posedge clk) begin
        qm  <= {~use_xnor, qm1};
        m   <= n - 4'd5;
        bal <= n == 4'd4;
        neg <= n < 4'd4;
        de1 <= de; a1 <= aux;
    end

    // ---- Stage 2: DC balancing ----
    // cnt: the running disparity / 2 (-4 .. 4). Inverting or not, the DVI rules' new disparity is one sum:
    // plain cnt + (ones - 4) - !qm[8], inverted cnt - (ones - 4) + qm[8]; at balance inv = !qm[8], both without the last term
    reg  [3:0] cnt = 4'd0;
    wire       inv = (cnt == 4'd0 || bal) ? ~qm[8] : (cnt[3] == neg);
    wire [4:0] sum = {cnt, 1'b1} + {m ^ {4{inv}}, qm[8]};      // (qm[8] as the carry in)
    always @(posedge clk) begin
        cnt <= (rst || !de1) ? 4'd0 : sum[4:1];
        q   <= de1 ? {inv, qm[8], qm[7:0] ^ {8{inv}}} : a1;
    end
endmodule
