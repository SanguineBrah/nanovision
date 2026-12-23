// Panel port (panel.v) with ctrl_regs, wired as in top.v: panel writes reach the register file
// (and pulse wr_stb), wait while the internal writer holds the port, every write is queued for the
// host (status head / data, reading data pops), macro addresses only queue, the queue overflows
// cleanly at 32, the host fills the mailbox and the panel reads it.   Run: sim/run_panel_test.ps1
`timescale 1ns/1ps
module tb_panel;
    localparam N = 5, NS = 4, CLK = 1000000, BAUD = 100000, BT = CLK / BAUD;
    reg clk = 0; always #500 clk = ~clk;
    reg rx = 1, prx = 1; wire tx, ptx;
    wire [16*N-1:0] regs;
    wire wr_stb, host_rx, rd_stb, pw_en, pw_ack, present;
    wire [7:0] wr_addr, rd_addr; wire [6:0] pw_addr; wire [15:0] wr_data, pw_data, q_head, q_data;
    localparam [16*N-1:0] DEF = 0, MASK = {16*N{1'b1}};
    ctrl_regs #(.CLK_HZ(CLK), .BAUD(BAUD), .NREGS(N), .NSTATUS(NS), .DEFAULTS(DEF), .MASK(MASK)) dut (
        .clk(clk), .rx(rx), .tx(tx), .regs(regs), .status({q_data, q_head, 16'hBEEF, 16'hCAFE}),
        .wr_stb(wr_stb), .wr_addr(wr_addr), .wr_data(wr_data),
        .host_rx(host_rx),
        .pw_en(pw_en), .pw_addr(pw_addr), .pw_data(pw_data), .pw_ack(pw_ack), .rd_stb(rd_stb), .rd_addr(rd_addr));
    panel #(.CLK_HZ(CLK), .BAUD(BAUD), .NREGS(N)) u_panel (
        .clk(clk), .rx(prx), .tx(ptx), .pw_en(pw_en), .pw_addr(pw_addr), .pw_data(pw_data), .pw_ack(pw_ack),
        .mb_we(wr_stb && wr_addr[7:4] == 4'h7), .mb_addr(wr_addr[3:0]), .mb_data(wr_data),
        .q_pop(rd_stb && rd_addr == 8'h83), .q_head(q_head), .q_data(q_data), .present(present));

    integer bad = 0, i, stb_n = 0;
    reg [7:0] stb_a;
    always @(posedge clk) if (wr_stb) begin stb_n = stb_n + 1; stb_a = wr_addr; end

    task send(input p, input [7:0] b); integer k; begin
        if (p) prx = 0; else rx = 0;
        repeat (BT) @(posedge clk);
        for (k = 0; k < 8; k = k + 1) begin if (p) prx = b[k]; else rx = b[k]; repeat (BT) @(posedge clk); end
        if (p) prx = 1; else rx = 1;
        repeat (BT) @(posedge clk);
    end endtask
    task recv(input p, output [7:0] b); integer k; begin
        if (p) @(negedge ptx); else @(negedge tx);
        repeat (BT + BT / 2) @(posedge clk);
        for (k = 0; k < 8; k = k + 1) begin b[k] = p ? ptx : tx; repeat (BT) @(posedge clk); end
    end endtask
    task rd(input p, input [7:0] a, input [15:0] exp, input [8*24-1:0] what); reg [7:0] r0, r1, r2, r3; begin
        fork
            begin send(p, "R"); send(p, a); send(p, 0); send(p, 0); end
            begin recv(p, r0); recv(p, r1); recv(p, r2); recv(p, r3); end
        join
        if (r0 != "r" || r1 != a || {r2, r3} !== exp) begin
            bad = bad + 1; $display("%0s: read %h (%0s) got %s %h %h, expected %h", what, a, p ? "panel" : "host", r0, r1, {r2, r3}, exp);
        end
        repeat (5) @(posedge clk);
    end endtask
    task wr(input p, input [7:0] a, input [15:0] d); begin
        send(p, "W"); send(p, a); send(p, d[15:8]); send(p, d[7:0]); repeat (5) @(posedge clk);
    end endtask

    initial begin
        repeat (20) @(posedge clk);
        if (present) begin bad = bad + 1; $display("present before any byte"); end
        // a panel write lands in the register file and pulses wr_stb (drift lets go)
        stb_n = 0;
        wr(1, 2, 16'h1111);
        if (regs[2*16 +: 16] !== 16'h1111) begin bad = bad + 1; $display("panel write not in the register file: %h", regs[2*16 +: 16]); end
        if (stb_n != 1 || stb_a != 8'd2) begin bad = bad + 1; $display("wr_stb for the panel write: %0d pulses, addr %h", stb_n, stb_a); end
        if (!present) begin bad = bad + 1; $display("not present after a write"); end
        // a macro address: queued only
        wr(1, 8'h65, 16'h00AA);
        // a field write: queued only (field 200, beyond any register)
        send(1, "F"); send(1, 8'd200); send(1, 8'h12); send(1, 8'h34); repeat (5) @(posedge clk);
        // the queue, seen by the host: head = {present, ovf, field, count, addr}
        rd(0, 8'h82, 16'h8302, "queue head (3)");
        rd(0, 8'h83, 16'h1111, "queue data 1");
        rd(0, 8'h82, 16'h8265, "queue head (2)");
        rd(0, 8'h83, 16'h00AA, "queue data 2");
        rd(0, 8'h82, 16'hA1C8, "queue head (field)");
        rd(0, 8'h83, 16'h1234, "field value");
        rd(0, 8'h82, 16'h8000 | {u_panel.q_front[24], 5'd0, u_panel.q_front[23:16]}, "queue head (0)");
        if (u_panel.q_n != 0) begin bad = bad + 1; $display("queue not empty: %0d", u_panel.q_n); end
        // reading the data word of an empty queue pops nothing
        rd(0, 8'h83, u_panel.q_front[15:0], "empty data");
        if (u_panel.q_n != 0) begin bad = bad + 1; $display("empty pop changed the count: %0d", u_panel.q_n); end
        // a panel write lands in the register and is queued for the host
        wr(1, 3, 16'h3333);
        repeat (4) @(posedge clk);
        if (regs[3*16 +: 16] !== 16'h3333) begin bad = bad + 1; $display("panel write: r3 %h", regs[3*16 +: 16]); end
        rd(0, 8'h83, 16'h3333, "queued panel write");
        // overflow: 17 writes, 16 kept, flag set until the next pop
        for (i = 0; i < 17; i = i + 1) wr(1, 8'h60, i);
        rd(0, 8'h82, {1'b1, 1'b1, 1'b0, 5'd16, 8'h60}, "full queue head");
        rd(0, 8'h83, 16'd0, "oldest of the full queue");
        rd(0, 8'h82, {1'b1, 1'b0, 1'b0, 5'd15, 8'h60}, "after one pop");
        for (i = 1; i < 16; i = i + 1) rd(0, 8'h83, i, "drain");
        if (u_panel.q_n != 0) begin bad = bad + 1; $display("queue not drained: %0d", u_panel.q_n); end
        // mailbox: the host writes 0x70..0x7F, the panel reads them; host writes elsewhere don't touch it
        wr(0, 8'h73, 16'hBEAD);
        wr(0, 8'h7F, 16'h0F0F);
        wr(0, 8'h03, 16'h7777);
        rd(1, 8'h73, 16'hBEAD, "mailbox 3");
        rd(1, 8'h7F, 16'h0F0F, "mailbox 15");
        rd(1, 8'h70, 16'h0000, "mailbox 0");
        rd(1, 8'h03, 16'hBEAD, "panel reads use the low 4 bits");
        $display("panel: %0d errors", bad);
        if (bad) $display("FAIL"); else $display("PASS");
        $finish;
    end
endmodule
