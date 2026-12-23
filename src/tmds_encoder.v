// DVI 1.0 TMDS encoder: 8 data bits -> 10 transmitted bits, DC balanced.
// One symbol per pixel clock. Output bit 0 is transmitted first.
module tmds_encoder (
    input  wire       clk,
    input  wire       rst,
    input  wire [7:0] data,   // pixel component, used when de = 1
    input  wire [1:0] ctrl,   // {c1, c0}, used when de = 0
    input  wire       de,     // display enable (active video)
    output reg  [9:0] q
);
    // ---- Stage 1: transition minimisation (XOR or XNOR chain) ----
    wire [3:0] n1_data = data[0] + data[1] + data[2] + data[3]
                       + data[4] + data[5] + data[6] + data[7];
    wire use_xnor = (n1_data > 4'd4) || (n1_data == 4'd4 && data[0] == 1'b0);

    wire [8:0] qm;
    assign qm[0] = data[0];
    genvar i;
    generate
        for (i = 1; i < 8; i = i + 1) begin : g_chain
            assign qm[i] = use_xnor ? ~(qm[i-1] ^ data[i]) : (qm[i-1] ^ data[i]);
        end
    endgenerate
    assign qm[8] = ~use_xnor;

    // ---- Stage 2: DC balancing ----
    wire [3:0] n1_qm = qm[0] + qm[1] + qm[2] + qm[3]
                     + qm[4] + qm[5] + qm[6] + qm[7];
    // disparity of qm[7:0] = ones - zeros = 2*n1 - 8   (range -8..+8)
    wire signed [5:0] disp = $signed({1'b0, n1_qm, 1'b0}) - 6'sd8;

    reg signed [5:0] cnt;  // running disparity

    always @(posedge clk) begin
        if (rst) begin
            cnt <= 6'sd0;
            q   <= 10'b1101010100;
        end else if (!de) begin
            cnt <= 6'sd0;
            case (ctrl)
                2'b00: q <= 10'b1101010100;
                2'b01: q <= 10'b0010101011;
                2'b10: q <= 10'b0101010100;
                2'b11: q <= 10'b1010101011;
            endcase
        end else if (cnt == 6'sd0 || disp == 6'sd0) begin
            q <= {~qm[8], qm[8], qm[8] ? qm[7:0] : ~qm[7:0]};
            if (qm[8]) cnt <= cnt + disp;
            else       cnt <= cnt - disp;
        end else if ((cnt > 0 && disp > 0) || (cnt < 0 && disp < 0)) begin
            q   <= {1'b1, qm[8], ~qm[7:0]};
            cnt <= cnt + (qm[8] ? 6'sd2 : 6'sd0) - disp;
        end else begin
            q   <= {1'b0, qm[8], qm[7:0]};
            cnt <= cnt - (qm[8] ? 6'sd0 : 6'sd2) + disp;
        end
    end
endmodule
