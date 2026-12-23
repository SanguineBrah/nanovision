`timescale 1ns/1ps
// tools/test_gp.py: src/gp.v against tools/gp_asm.py. Stimulus (sim/gp_stim.txt), one per line:
//   W addr data                                   a write on the brain's port
//   E ev y row frame beatph beat level bars width height picw safe     an event (0 frame, 1 row, 2 line),
//                                                 run to the end; then the state is dumped (sim/gp_out.txt)
module tb_gp;
    reg clk = 0; always #5 clk = ~clk;
    reg ev_f = 0, ev_r = 0, ev_l = 0, wr = 0;
    reg [10:0] wa = 0; reg [31:0] wd = 0;
    reg [11:0] y = 0, width = 0; reg [8:0] row = 0, height = 0; reg [15:0] frame = 0;
    reg [7:0] beatph = 0, level = 0, bars = 0; reg beat = 0, safe = 0; reg [9:0] picw = 0;
    wire busy; wire [15:0] icount;
    wire [23:0] o0, o1, o2, o3, o4, o5, o6, o7, o8, o9, o16, o17, o18, o19, o20, o21, o22, o23, o24;
    gp u (.clk(clk), .rst(1'b0), .ev_frame(ev_f), .ev_row(ev_r), .ev_line(ev_l),
          .in_y(y), .in_ry(y), .in_row(row), .in_frame(frame), .in_beatph(beatph), .in_beat(beat), .in_level(level), .in_bars(bars),
          .in_width(width), .in_height(height), .in_picw(picw), .in_safe(safe),
          .wr_en(wr), .wr_addr(wa), .wr_data(wd),
          .o_start(o0), .o_du(o1), .o_ddu(o2), .o_period(o3), .o_fold(o4), .o_s(o5), .o_shift(o6),
          .o_s0(o7), .o_ds(o8), .o_dds(o9), .o_srow(o16), .o_u0(o17), .o_duc(o18), .o_dvc(o19), .o_fetch(o20), .o_cw(o21), .o_ch(o22), .o_cx(o23), .o_cy(o24),
          .busy(busy), .icount(icount));
    integer fi, fo, c, ev, a, d, i, guard;
    integer t_y, t_row, t_frame, t_bph, t_beat, t_lev, t_bars, t_w, t_h, t_pw, t_safe;
    reg [8*2-1:0] kind;
    initial begin
        fi = $fopen("sim/gp_stim.txt", "r");
        fo = $fopen("sim/gp_out.txt", "w");
        @(posedge clk);
        while (!$feof(fi)) begin
            c = $fscanf(fi, "%s", kind);
            if (c != 1) begin end
            else if (kind[7:0] == "W") begin
                c = $fscanf(fi, "%d %d", a, d);
                @(negedge clk); wr = 1; wa = a; wd = d; @(negedge clk); wr = 0;
            end else if (kind[7:0] == "E") begin
                c = $fscanf(fi, "%d %d %d %d %d %d %d %d %d %d %d %d", ev, t_y, t_row, t_frame, t_bph, t_beat, t_lev, t_bars, t_w, t_h, t_pw, t_safe);
                @(negedge clk);
                y = t_y; row = t_row; frame = t_frame; beatph = t_bph; beat = t_beat; level = t_lev; bars = t_bars;
                width = t_w; height = t_h; picw = t_pw; safe = t_safe;
                ev_f = (ev == 0); ev_r = (ev == 1); ev_l = (ev == 2);
                @(negedge clk); ev_f = 0; ev_r = 0; ev_l = 0;
                guard = 0;
                @(negedge clk);
                while ((busy || u.pf || u.pr || u.pl) && guard < 400000) begin @(negedge clk); guard = guard + 1; end
                $fwrite(fo, "D %0d", icount);
                for (i = 0; i < 16; i = i + 1) $fwrite(fo, " %0d", u.r[i]);
                for (i = 0; i < 32; i = i + 1) $fwrite(fo, " %0d", u.m[i]);
                $fwrite(fo, " %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d\n", o0, o1, o2, o3, o4, o5, o6, o7, o8, o9, o16, o17, o18, o19, o20, o21, o22, o23, o24);
                $fwrite(fo, "C %0d\n", guard);           // (the clocks it took: tools/test_gp.py checks its clock model)
            end
        end
        $fclose(fo);
        $finish;
    end
endmodule
