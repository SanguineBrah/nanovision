// ctrl_regs baud switch ('B'): the reply comes at the old rate, the link then runs at the new
// one, and after ~2 s (CLK_HZ * 2 clocks) without a command it falls back to BAUD.
// Scaled clock: CLK_HZ 1 MHz, BAUD 50 kbaud (20 clocks per bit); fast rate 16 clocks per bit.
`timescale 1ns/1ps
module tb_baud;
    localparam CLK_HZ = 1000000, BAUD = 50000, D0 = 20, DF = 16;
    reg clk = 0; always #500 clk = ~clk;          // 1 MHz
    reg rx = 1'b1;
    wire tx;
    wire [16*4-1:0] regs;
    ctrl_regs #(.CLK_HZ(CLK_HZ), .BAUD(BAUD), .NREGS(4), .NSTATUS(2)) dut (
        .clk(clk), .rx(rx), .tx(tx), .regs(regs), .status({16'hBEEF, 16'h1234}),
        .wr_stb(), .wr_addr(), .wr_data(), .pw_en(1'b0), .pw_addr(7'd0), .pw_data(16'd0), .pw_ack(),
        .rd_stb(), .rd_addr(), .host_rx());

    integer errors = 0;
    task send(input [7:0] b, input integer d);
        integer i; begin
            rx = 1'b0; repeat (d) @(posedge clk);
            for (i = 0; i < 8; i = i + 1) begin rx = b[i]; repeat (d) @(posedge clk); end
            rx = 1'b1; repeat (d) @(posedge clk);
        end
    endtask
    task cmd(input [7:0] c, a, h, l, input integer d);
        begin send(c, d); send(a, d); send(h, d); send(l, d); end
    endtask
    // receive one byte at bit time d (waits up to `tmo` clocks for the start bit)
    task recv(output [7:0] b, output ok, input integer d);
        integer i, t; begin
            ok = 1'b0; b = 8'd0; t = 0;
            while (tx && t < 20000) begin @(posedge clk); t = t + 1; end
            if (!tx) begin
                repeat (d / 2) @(posedge clk);
                for (i = 0; i < 8; i = i + 1) begin repeat (d) @(posedge clk); b[i] = tx; end
                repeat (d) @(posedge clk);
                ok = tx;                                 // stop bit
            end
        end
    endtask
    task expect4(input [31:0] want, input integer d, input [8*24-1:0] what);
        reg [7:0] b; reg ok; integer k; reg [31:0] got; begin
            got = 0;
            for (k = 0; k < 4; k = k + 1) begin
                recv(b, ok, d);
                if (!ok) begin $display("%0s: byte %0d missing or bad stop bit", what, k); errors = errors + 1; end
                got = {got[23:0], b};
            end
            if (got !== want) begin $display("%0s: got %h want %h", what, got, want); errors = errors + 1; end
            else $display("%0s: ok (%h)", what, got);
        end
    endtask

    initial begin
        repeat (100) @(posedge clk);
        fork cmd("R", 8'h80, 0, 0, D0); expect4({"r", 8'h80, 16'h1234}, D0, "read at BAUD"); join
        fork cmd("B", 0, 0, DF, D0); expect4({"b", 8'h00, 16'd16}, D0, "switch reply at BAUD"); join
        repeat (50) @(posedge clk);
        if (dut.div !== DF) begin $display("div %0d after switch, want %0d", dut.div, DF); errors = errors + 1; end
        fork cmd("R", 8'h81, 0, 0, DF); expect4({"r", 8'h81, 16'hBEEF}, DF, "read at fast rate"); join
        fork cmd("W", 8'h01, 8'hAB, 8'hCD, DF); join
        repeat (20) @(posedge clk);
        if (regs[31:16] !== 16'hABCD) begin $display("write at fast rate failed: %h", regs[31:16]); errors = errors + 1; end
        else $display("write at fast rate: ok");
        // quiet: falls back after CLK_HZ * 2 clocks
        repeat (CLK_HZ * 2 - 2000) @(posedge clk);
        if (dut.div !== DF) begin $display("fell back too early"); errors = errors + 1; end
        repeat (4000) @(posedge clk);
        if (dut.div !== D0) begin $display("no fallback: div %0d", dut.div); errors = errors + 1; end
        else $display("fallback to BAUD after quiet: ok");
        fork cmd("R", 8'h80, 0, 0, D0); expect4({"r", 8'h80, 16'h1234}, D0, "read at BAUD after fallback"); join
        // 'B' with a too-small divisor returns to BAUD
        fork cmd("B", 0, 0, 5, D0); expect4({"b", 8'h00, 16'd20}, D0, "tiny divisor -> BAUD"); join
        if (errors == 0) $display("PASS"); else $display("FAIL");
        $finish;
    end
endmodule
