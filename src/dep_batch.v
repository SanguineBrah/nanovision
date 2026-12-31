// The attractor's deposits (attractor.v) gathered into batches for the SDRAM: each is a single word in a row of its
// own, and among the other clients' reads each would cost a read -> write turn of the bus too. They wait here until 8
// are together (or a line has passed), then go one after another. The wait is at most about two lines: far less than the
// 8 rows the attractor keeps between a deposit and the compositor.
`default_nettype none
module dep_batch (
    input  wire        clk,
    input  wire        rst,
    input  wire        line,             // once a line
    input  wire        i_req,
    input  wire [18:0] i_addr,
    output wire        i_ready,
    output wire        o_req,
    output wire [18:0] o_addr,
    input  wire        o_ready
);
    reg  [18:0] mem [0:15];
    reg  [3:0]  wp = 4'd0, rp = 4'd0;
    reg  [4:0]  n = 5'd0;                // waiting
    reg         go = 1'b0;               // a batch is going (until none waits)
    assign i_ready = !n[4];
    assign o_req   = go;
    assign o_addr  = mem[rp];
    wire        put = i_req && i_ready, get = go && o_ready;
    wire [4:0]  n_nx = n + {4'd0, put} - {4'd0, get};
    always @(posedge clk) begin
        if (put) begin mem[wp] <= i_addr; wp <= wp + 1'b1; end
        if (get) rp <= rp + 1'b1;
        n  <= n_nx;
        go <= n_nx != 5'd0 && (go || n_nx[4:3] != 2'd0 || line);
        if (rst) begin wp <= 4'd0; rp <= 4'd0; n <= 5'd0; go <= 1'b0; end
    end
endmodule
`default_nettype wire
