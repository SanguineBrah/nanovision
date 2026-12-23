// ctrl_regs over the UART: power-on defaults read back, host writes / reads, masked bits, status words.
`timescale 1ns/1ps
module tb_ctrl;
    localparam N = 5, NS = 2, CLK = 1000000, BAUD = 100000, BT = CLK / BAUD;
    reg clk = 0; always #500 clk = ~clk;
    reg rx = 1; wire tx;
    wire [16*N-1:0] regs;
    wire wr_stb, host_rx; wire [7:0] wr_addr;
    localparam [16*N-1:0] DEF  = {16'h5555, 16'h0F0F, 16'h1234, 16'hABCD, 16'h0002};
    localparam [16*N-1:0] MASK = {16'hFFFF, 16'h00FF, 16'hFFFF, 16'hFFFF, 16'h000F};
    ctrl_regs #(.CLK_HZ(CLK), .BAUD(BAUD), .NREGS(N), .NSTATUS(NS), .DEFAULTS(DEF), .MASK(MASK)) dut (
        .clk(clk), .rx(rx), .tx(tx), .regs(regs), .status({16'hBEEF, 16'hCAFE}), .wr_stb(wr_stb), .wr_addr(wr_addr),
        .host_rx(host_rx),
        .pw_en(1'b0), .pw_addr(7'd0), .pw_data(16'd0));
    integer bad = 0, i;
    task send(input [7:0] b); integer k; begin
        rx = 0; repeat (BT) @(posedge clk);
        for (k = 0; k < 8; k = k + 1) begin rx = b[k]; repeat (BT) @(posedge clk); end
        rx = 1; repeat (BT) @(posedge clk);
    end endtask
    task recv(output [7:0] b); integer k; begin
        @(negedge tx); repeat (BT + BT / 2) @(posedge clk);
        for (k = 0; k < 8; k = k + 1) begin b[k] = tx; repeat (BT) @(posedge clk); end
    end endtask
    task rd(input [7:0] a, input [15:0] exp); reg [7:0] r0, r1, r2, r3; begin
        fork
            begin send("R"); send(a); send(0); send(0); end
            begin recv(r0); recv(r1); recv(r2); recv(r3); end
        join
        if (r0 != "r" || r1 != a || {r2, r3} !== exp) begin
            bad = bad + 1; $display("read %h: got %s %h %h, expected %h", a, r0, r1, {r2, r3}, exp);
        end
    end endtask
    task wr(input [7:0] a, input [15:0] d); begin send("W"); send(a); send(d[15:8]); send(d[7:0]); repeat (5) @(posedge clk); end endtask
    initial begin
        repeat (20) @(posedge clk);
        // defaults (the shadow holds all bits; the registers only the masked ones)
        rd(0, 16'h0002); rd(1, 16'hABCD); rd(2, 16'h1234); rd(4, 16'h5555);
        if (regs[3*16 +: 16] !== 16'h000F) begin bad = bad + 1; $display("masked default wrong"); end
        // host write / read
        wr(2, 16'h9876); rd(2, 16'h9876);
        if (regs[2*16 +: 16] !== 16'h9876) begin bad = bad + 1; $display("register 2 not written"); end
        wr(3, 16'hFFFF);
        if (regs[3*16 +: 16] !== 16'h00FF) begin bad = bad + 1; $display("mask not applied"); end
        // status
        rd(8'h80, 16'hCAFE); rd(8'h81, 16'hBEEF); rd(8'h82, 16'h0000);
        wr(4, 16'h4242); rd(4, 16'h4242);
        $display("ctrl_regs: %0d errors", bad);
        if (bad) $display("FAIL"); else $display("PASS");
        $finish;
    end
endmodule
