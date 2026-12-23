// Two-client arbiter in front of sdram.v. Client 0 has priority. A request is "accepted" when the
// controller's ready is high for the selected client; accepted reads are recorded in a small
// owner FIFO so read data (which returns in order) is routed back to whoever asked for it.
module sdram_arb (
    input  wire        clk,
    input  wire        rst,
    // client 0 (priority)
    input  wire        c0_req, c0_we,
    input  wire [20:0] c0_addr,
    input  wire [31:0] c0_wdata,
    input  wire [3:0]  c0_wm,             // write byte mask (1 = byte unchanged)
    output wire        c0_ready,
    output wire        c0_rvalid,
    // client 1
    input  wire        c1_req, c1_we,
    input  wire [20:0] c1_addr,
    input  wire [31:0] c1_wdata,
    input  wire [3:0]  c1_wm,
    output wire        c1_ready,
    output wire        c1_rvalid,
    // to the controller
    output wire        req, we,
    output wire [20:0] addr,
    output wire [31:0] wdata,
    output wire [3:0]  wm,
    input  wire        ready,
    input  wire        rd_valid
);
    wire sel = !c0_req;                       // 0: client 0, 1: client 1
    assign req   = sel ? c1_req   : c0_req;
    assign we    = sel ? c1_we    : c0_we;
    assign addr  = sel ? c1_addr  : c0_addr;
    assign wdata = sel ? c1_wdata : c0_wdata;
    assign wm    = sel ? c1_wm    : c0_wm;
    assign c0_ready = ready && !sel;
    assign c1_ready = ready && sel;

    // owner FIFO for reads in flight (at most sdram_cdc.v's CREDIT, 14, outstanding: 16 deep)
    reg [15:0] owner = 16'd0;
    reg [3:0] wp = 4'd0, rp = 4'd0;
    wire push = ready && req && !we;      // a read accepted this cycle
    wire head = owner[rp];
    assign c0_rvalid = rd_valid && !head;
    assign c1_rvalid = rd_valid && head;
    always @(posedge clk) begin
        if (push) begin owner[wp] <= sel; wp <= wp + 1'b1; end
        if (rd_valid) rp <= rp + 1'b1;
        if (rst) begin wp <= 4'd0; rp <= 4'd0; end
    end
endmodule
