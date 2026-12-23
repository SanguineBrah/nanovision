// Behavioural SDR SDRAM model for testbenches (2M x 32, 4 banks x 2048 rows x 256 columns,
// BL1, CL2 or CL3 as the mode register sets it). Checks command legality and the main timing rules, and drives read data
// with realistic output timing (valid tAC after the clock edge, held tOH after the next one),
// so the controller's read-capture setting can be checked. Every word is stored (2026-12-20: sdram.v's address
// tiling spreads a client's low addresses over the whole chip; WORDS is kept for the benches, unused).
`timescale 1ns/1ps
module sdram_model #(
    parameter WORDS = 65536,
    parameter real T_AC = 5.5, T_OH = 2.5,
    parameter real T_RCD = 18, T_RP = 18, T_RAS = 42, T_RC = 60, T_WR = 12, T_RFC = 60
) (
    input  wire        clk,
    input  wire        cke, cs_n, ras_n, cas_n, we_n,
    input  wire [3:0]  dqm,
    input  wire [10:0] a,
    input  wire [1:0]  ba,
    inout  wire [31:0] dq
);
    localparam STORE = 1 << 21;
    reg [31:0] mem [0:STORE-1];
    // a client's (logical) address -> where sdram.v puts it (its TILE 1 tiling), for benches that look into mem
    function [20:0] phys; input [20:0] a;
        phys = {a[20:14], a[8:5], a[13], a[4], a[12:9], a[3:0]};
    endfunction
    reg [3:0]  open = 0;
    reg [10:0] row [0:3];
    real t_act [0:3], t_pre [0:3], t_wr [0:3], t_ref;
    integer errors = 0, i;
    reg        mode_set = 0;

    reg [31:0] dq_drv = 32'bz;
    assign dq = dq_drv;

    // CL2: a READ sampled at edge T0 drives data from T1 + tAC until T2 + tOH; CL3 a clock later (the p0 stage)
    reg        p0 = 0, p1 = 0, active = 0;
    reg [31:0] d0, d1;
    reg [2:0]  cl = 3'd2;

    task fail; input [8*64-1:0] msg; begin
        errors = errors + 1;
        if (errors < 20) $display("%t SDRAM MODEL ERROR: %0s", $realtime, msg);
    end endtask

    function [20:0] waddr; input [10:0] r; input [1:0] b; input [7:0] c;
        waddr = {r, b, c};
    endfunction

    initial for (i = 0; i < 4; i = i + 1) begin t_act[i] = -1e9; t_pre[i] = -1e9; t_wr[i] = -1e9; end
    initial t_ref = -1e9;

    always @(posedge clk) begin
        if (active) dq_drv <= #(T_OH) (p1 ? 32'hxxxx_xxxx : 32'bz);   // previous data ends
        if (p1) dq_drv <= #(T_AC) d1;                                  // this read's data
        active = p1;
        p1 = p0; d1 = d0; p0 = 0;

        if (cke && !cs_n) begin
            case ({ras_n, cas_n, we_n})
            3'b011: begin  // ACT
                if (open[ba]) fail("ACT to an open bank");
                if ($realtime - t_pre[ba] < T_RP - 0.01) fail("tRP violated");
                if ($realtime - t_act[ba] < T_RC - 0.01) fail("tRC violated");
                open[ba] = 1; row[ba] = a; t_act[ba] = $realtime;
            end
            3'b101: begin  // READ
                if (!open[ba]) fail("READ from a closed bank");
                if ($realtime - t_act[ba] < T_RCD - 0.01) fail("tRCD violated (read)");
                if (a[10]) fail("auto-precharge not modelled");
                if (cl == 3'd3) begin p0 = 1; d0 = (waddr(row[ba], ba, a[7:0]) < STORE) ? mem[waddr(row[ba], ba, a[7:0])] : 32'hDEAD_BEEF; end
                else begin p1 = 1; d1 = (waddr(row[ba], ba, a[7:0]) < STORE) ? mem[waddr(row[ba], ba, a[7:0])] : 32'hDEAD_BEEF; end
            end
            3'b100: begin  // WRITE
                if (!open[ba]) fail("WRITE to a closed bank");
                if ($realtime - t_act[ba] < T_RCD - 0.01) fail("tRCD violated (write)");
                if (active) fail("bus contention: WRITE while the SDRAM drives dq");
                if (waddr(row[ba], ba, a[7:0]) < STORE)                        // DQM: 1 = byte unchanged
                    mem[waddr(row[ba], ba, a[7:0])] = (mem[waddr(row[ba], ba, a[7:0])] & {{8{dqm[3]}}, {8{dqm[2]}}, {8{dqm[1]}}, {8{dqm[0]}}})
                                                    | (dq & ~{{8{dqm[3]}}, {8{dqm[2]}}, {8{dqm[1]}}, {8{dqm[0]}}});
                t_wr[ba] = $realtime;
            end
            3'b010: begin  // PRE
                for (i = 0; i < 4; i = i + 1)
                    if ((a[10] || ba == i) && open[i]) begin
                        if ($realtime - t_act[i] < T_RAS - 0.01) fail("tRAS violated");
                        if ($realtime - t_wr[i] < T_WR - 0.01) fail("tWR violated");
                        open[i] = 0; t_pre[i] = $realtime;
                    end
            end
            3'b001: begin  // REFRESH
                if (open != 0) fail("REFRESH with a bank open");
                if ($realtime - t_ref < T_RFC - 0.01) fail("tRFC violated");
                for (i = 0; i < 4; i = i + 1)
                    if ($realtime - t_pre[i] < T_RP - 0.01) fail("tRP before REFRESH violated");
                if (mode_set && $realtime - t_ref > 15625) fail("refresh interval > 15.6 us");
                t_ref = $realtime;
            end
            3'b000: begin  // MRS
                if ((a[6:4] != 3'b010 && a[6:4] != 3'b011) || a[2:0] != 3'b000) fail("unexpected mode (want CL2 / CL3, BL1)");
                cl = a[6:4];
                mode_set = 1;
            end
            default: ;
            endcase
        end
    end
endmodule
