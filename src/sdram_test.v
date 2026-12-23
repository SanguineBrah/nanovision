// SDRAM self-test: writes a pseudo-random sequence over WORDS words, reads it back and counts
// mismatches. With `sweep` set it cycles the controller's read-capture setting (rd_sel 0..7)
// pass by pass and keeps the error count of each (status 0x88..0x90), so the read timing can be checked
// by hand (build.tcl memtest; R_SDRAM [3], [4]). Without sweep it uses `fixed_sel`.
module sdram_test #(
    parameter WORDS = 2097152
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        enable,
    input  wire        sweep,
    input  wire [2:0]  fixed_sel,
    output reg  [2:0]  rd_sel = 3'd1,
    // to the controller
    output reg         req = 1'b0,
    output reg         we = 1'b0,
    output reg  [20:0] addr = 21'd0,
    output reg  [31:0] wdata = 32'd0,
    input  wire        ready,
    input  wire        rd_valid,
    input  wire [31:0] rd_data,
    // results
    output reg  [16*8-1:0] errors = 0,       // per rd_sel, from its latest pass (saturating)
    output reg  [15:0] passes = 16'd0
);
    function [31:0] xs; input [31:0] v;
        reg [31:0] a;
        begin a = v ^ (v << 13); a = a ^ (a >> 17); xs = a ^ (a << 5); end
    endfunction

    localparam P_IDLE = 2'd0, P_WRITE = 2'd1, P_READ = 2'd2, P_DONE = 2'd3;
    reg [1:0]  ph = P_IDLE;
    reg [21:0] n_issued, n_back;
    reg [31:0] seed = 32'h1, lw, lr;
    reg [15:0] err;

    always @(posedge clk) begin
        case (ph)
        P_IDLE: begin
            req <= 1'b0;
            if (enable) begin
                rd_sel <= sweep ? rd_sel + 1'b1 : fixed_sel;
                seed   <= xs(seed + 32'h9E3779B9);
                ph <= P_WRITE; n_issued <= 22'd0; addr <= 21'd0;
            end
        end
        P_WRITE: begin
            if (!req) begin
                req <= 1'b1; we <= 1'b1; addr <= 21'd0; lw <= seed; wdata <= seed;
            end else if (ready) begin
                if (n_issued == WORDS - 1) begin
                    req <= 1'b0;
                    ph <= P_READ; n_issued <= 22'd0; n_back <= 22'd0; lr <= seed; err <= 16'd0;
                end else begin
                    n_issued <= n_issued + 1'b1;
                    addr  <= addr + 1'b1;
                    lw    <= xs(lw);
                    wdata <= xs(lw);
                end
            end
        end
        P_READ: begin
            if (n_issued == 0 && !req) begin
                req <= 1'b1; we <= 1'b0; addr <= 21'd0;
            end else if (req && ready) begin
                if (n_issued == WORDS - 1) req <= 1'b0;
                n_issued <= n_issued + 1'b1;
                addr <= addr + 1'b1;
            end
            if (rd_valid) begin
                if (rd_data != lr && err != 16'hFFFF) err <= err + 1'b1;
                lr <= xs(lr);
                n_back <= n_back + 1'b1;
                if (n_back == WORDS - 1) ph <= P_DONE;
            end
        end
        default: begin   // P_DONE
            errors[rd_sel * 16 +: 16] <= err;
            passes <= passes + 1'b1;
            ph <= P_IDLE;
        end
        endcase
        if (rst || !enable) begin
            if (ph != P_DONE) ph <= P_IDLE;
            req <= 1'b0;
        end
    end
endmodule
