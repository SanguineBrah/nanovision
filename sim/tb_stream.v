// Sample stream: audio_tap.v (mono, pair average, FIFO) drained through ctrl_regs' 'S' command.
// Checks: the header count is min(asked, waiting); the samples come out in order, high byte first,
// each the average of its 2 inputs; an empty FIFO answers k = 0; a full FIFO counts drops (header
// byte 1); register reads still work around the stream.
// Scaled clock: CLK_HZ 1 MHz, BAUD 50 kbaud (20 clocks per bit). FIFO depth 16 (AW = 4).
`timescale 1ns/1ps
module tb_stream;
    localparam CLK_HZ = 1000000, BAUD = 50000, D0 = 20;
    reg clk = 0; always #500 clk = ~clk;
    reg rx = 1'b1;
    wire tx;
    wire [16*4-1:0] regs;
    reg         a_valid = 1'b0;
    reg  signed [23:0] a_l = 0, a_r = 0;
    wire        sm_pop;
    wire [15:0] sm_q;
    wire [4:0]  avail;
    wire [7:0]  drops;
    audio_tap #(.AW(4)) tap (.clk(clk), .valid(a_valid), .left(a_l), .right(a_r),
                            .pop(sm_pop), .q(sm_q), .avail(avail), .drops(drops));
    ctrl_regs #(.CLK_HZ(CLK_HZ), .BAUD(BAUD), .NREGS(4), .NSTATUS(2)) dut (
        .clk(clk), .rx(rx), .tx(tx), .regs(regs), .status({16'hBEEF, 16'h1234}),
        .wr_stb(), .wr_addr(), .wr_data(), .pw_en(1'b0), .pw_addr(7'd0), .pw_data(16'd0), .pw_ack(),
        .rd_stb(), .rd_addr(), .host_rx(),
        .sm_avail({7'd0, avail}), .sm_q(sm_q), .sm_drops(drops), .sm_pop(sm_pop));

    integer errors = 0;
    task send(input [7:0] b);
        integer i; begin
            rx = 1'b0; repeat (D0) @(posedge clk);
            for (i = 0; i < 8; i = i + 1) begin rx = b[i]; repeat (D0) @(posedge clk); end
            rx = 1'b1; repeat (D0) @(posedge clk);
        end
    endtask
    task cmd(input [7:0] c, a, h, l); begin send(c); send(a); send(h); send(l); end endtask
    task recv(output [7:0] b, output ok);
        integer i, t; begin
            ok = 1'b0; b = 8'd0; t = 0;
            while (tx && t < 20000) begin @(posedge clk); t = t + 1; end
            if (!tx) begin
                repeat (D0 / 2) @(posedge clk);
                for (i = 0; i < 8; i = i + 1) begin repeat (D0) @(posedge clk); b[i] = tx; end
                repeat (D0) @(posedge clk);
                ok = tx;
            end
        end
    endtask
    // push one output sample: 2 inputs whose mono values average to v (inputs v-3, v+3)
    task push(input integer v);
        integer j; begin
            for (j = 0; j < 2; j = j + 1) begin
                a_l = (v - 3 + 6 * j) * 256; a_r = (v - 3 + 6 * j) * 256;   // mono = top 16 of (L+R)/2
                a_valid <= 1'b1; @(posedge clk); a_valid <= 1'b0; repeat (3) @(posedge clk);
            end
            repeat (4) @(posedge clk);
        end
    endtask
    // 'S' asking for n: check the header (count want, drops wd) and that the samples are exp0, exp0+step, ...
    task drain(input integer n, input integer want, input integer wd, input integer exp0, input integer step);
        reg [7:0] b0, b1, b2, b3, h, l; reg ok, o1, o2, o3; integer k, v;
        begin
            cmd("S", 8'd0, n >> 8, n & 255);
            recv(b0, ok); recv(b1, o1); recv(b2, o2); recv(b3, o3);
            if (!(ok && o1 && o2 && o3) || b0 != "s" || b1 != wd || {b2, b3} != want) begin
                $display("FAIL header: %h %h %h %h (want s %0d %0d)", b0, b1, b2, b3, wd, want); errors = errors + 1;
            end
            for (k = 0; k < {b2, b3}; k = k + 1) begin
                recv(h, ok); recv(l, o1);
                v = $signed({h, l});
                if (!(ok && o1) || v != exp0 + k * step) begin
                    $display("FAIL sample %0d: %0d (want %0d)", k, v, exp0 + k * step); errors = errors + 1;
                end
            end
        end
    endtask
    task rd(input [7:0] a, input [15:0] want);
        reg [7:0] b0, b1, b2, b3; reg ok, o1, o2, o3; begin
            cmd("R", a, 8'd0, 8'd0);
            recv(b0, ok); recv(b1, o1); recv(b2, o2); recv(b3, o3);
            if (!(ok && o1 && o2 && o3) || b0 != "r" || b1 != a || {b2, b3} != want) begin
                $display("FAIL read %h: %h %h %h %h", a, b0, b1, b2, b3); errors = errors + 1;
            end
        end
    endtask

    integer i;
    initial begin
        repeat (50) @(posedge clk);
        drain(8, 0, 0, 0, 0);                              // empty: k = 0
        for (i = 0; i < 10; i = i + 1) push(100 * i - 300);  // negative and positive
        drain(4, 4, 0, -300, 100);                         // part of it
        rd(8'h80, 16'h1234);                               // reads still work
        drain(100, 6, 0, 100, 100);                        // the rest: k = what is waiting
        for (i = 0; i < 20; i = i + 1) push(1000 + i);     // 16 fit, 4 dropped
        drain(16, 16, 4, 1000, 1);
        push(32000); push(-32000);                         // near full scale
        drain(2, 2, 4, 32000, -64000);
        rd(8'h81, 16'hBEEF);
        if (errors == 0) $display("PASS tb_stream");
        else $display("FAIL tb_stream: %0d errors", errors);
        $finish;
    end
endmodule
