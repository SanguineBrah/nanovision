// Several narrow line buffers packed side by side in one block RAM (512 x 32, byte lanes): one
// write port that writes one lane at a time (byte enables), one read port that reads every lane
// at once (data one clock after the address). Up to 4 lanes of up to 8 bits.
// (Instantiated: synthesis splits an inferred lane-written memory back into one RAM per lane.)
`default_nettype none
module lane_ram #(
    parameter LANES = 4,
    parameter W     = 4
) (
    input  wire                 clk,
    input  wire                 we,
    input  wire [LANES-1:0]     wl,          // lane select (one-hot)
    input  wire [8:0]           wa,
    input  wire [W-1:0]         wd,
    input  wire [8:0]           ra,
    output wire [LANES*W-1:0]   q            // {lane LANES-1, ..., lane 0}
);
    wire [3:0]  be = {{(4-LANES){1'b0}}, wl};
    wire [31:0] di = {4{{(8-W){1'b0}}, wd}};
    wire [31:0] dout;
    byte_ram u_ram (.clk(clk), .we(we), .be(be), .wa(wa), .wd(di), .ra(ra), .q(dout));
    genvar g;
    generate for (g = 0; g < LANES; g = g + 1) begin : g_q
        assign q[g*W +: W] = dout[8*g +: W];
    end endgenerate
endmodule

// The block RAM itself: 512 x 32, one write port with byte enables, one read port (data one clock after the address).
`default_nettype none
module byte_ram (
    input  wire        clk,
    input  wire        we,
    input  wire [3:0]  be,
    input  wire [8:0]  wa,
    input  wire [31:0] wd,
    input  wire [8:0]  ra,
    output wire [31:0] q
);
`ifdef NO_GOWIN_PRIMS
    reg [31:0] mem [0:511];
    reg [31:0] rq;
    integer l;
    always @(posedge clk) begin
        if (we) for (l = 0; l < 4; l = l + 1) if (be[l]) mem[wa][8*l +: 8] <= wd[8*l +: 8];
        rq <= mem[ra];
    end
    assign q = rq;
`else
    SDPB #(.READ_MODE(1'b0), .BIT_WIDTH_0(32), .BIT_WIDTH_1(32), .BLK_SEL_0(3'b000), .BLK_SEL_1(3'b000),
           .RESET_MODE("SYNC")) u_ram (
        .DO(q), .DI(wd), .BLKSELA(3'b000), .BLKSELB(3'b000),
        .ADA({wa, 1'b0, be}), .ADB({ra, 5'b00000}),
        .CLKA(clk), .CLKB(clk), .CEA(we), .CEB(1'b1), .OCE(1'b1), .RESETA(1'b0), .RESETB(1'b0));
`endif
endmodule
`default_nettype wire
