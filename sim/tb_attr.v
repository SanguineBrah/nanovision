`ifndef FAM
`define FAM 3'd0
`endif
`ifndef TB_HA
`define TB_HA 1920
`define TB_VA 1080
`endif
`ifndef NDEP
`define NDEP 2000
`endif
// Unit test for src/attractor.v: every deposit's cell must match sim/check_attr.py's model of the
// map (same fixed-point maths), and its buffer must follow the rows-written-back / rows-ahead rule.
//   run: sim/run_attr_test.ps1
`timescale 1ns/1ps
module tb_attr;
    reg clk = 0; always #5 clk = ~clk;
    reg tick = 0;
    reg [8:0] rd_row = 9'd100, wb_done = 9'd60;
    reg       buf_sel = 1'b1;
    wire req, we; wire [20:0] addr; wire [31:0] wd; wire [3:0] wm; wire [15:0] pts;
    reg  rdy = 0;
    attractor #(.H_ACTIVE(`TB_HA), .V_ACTIVE(`TB_VA)) dut (   // (-Lcd: 800 x 480)
        .clk(clk), .rst(1'b0), .tick(tick), .intensity(8'd80), .density(8'd255),
        .pa(8'd77), .pb(8'hB3), .pc(8'd51), .pd(8'hD6), .family(`FAM), .portrait(1'b0), .pfilt(2'd0), .pauto(1'b0), .pwin(1'b0), .s_v(1'b0), .s_q(16'd0),
        .use_fb(1'b1), .buf_sel(buf_sel), .rd_row(rd_row), .wb_done(wb_done),
        .m_req(req), .m_we(we), .m_addr(addr), .m_wdata(wd), .m_wm(wm), .m_ready(rdy), .points(pts));
    integer fd, n = 0, bad = 0, r, c;
    always @(posedge clk) begin
        rdy <= ($random & 3) != 0;                      // accept most cycles, not all
        if (req && rdy) begin
            r = addr[17:9]; c = addr[8:0];
            // rule: rows < wb_done go to the buffer being written, rows > rd_row + 8 to the one being read
            if (!((r < wb_done && addr[18] == buf_sel) || (r > rd_row + 8 && addr[18] == !buf_sel))) begin
                bad = bad + 1;
                if (bad < 5) $display("deposit row %0d into buffer %0d: wrong", r, addr[18]);
            end
            if (wm !== 4'b0111 || wd !== {8'd80, 24'd0}) begin bad = bad + 1; $display("bad mask / data"); end
            $fdisplay(fd, "%0d %0d", r, c);
            n = n + 1;
        end
    end
    initial begin
        fd = $fopen("attr_out.txt", "w");
        repeat (3) @(posedge clk); tick <= 1; @(posedge clk); tick <= 0;   // (non-blocking: a blocking pulse at the edge raced into two ticks)
        wait (n == `NDEP);
        $fclose(fd);
        $display("deposits %0d, rule / mask errors %0d", n, bad);
        $finish;
    end
endmodule
