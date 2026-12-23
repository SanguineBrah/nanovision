// The picture layer end to end, wired as in top.v: CA + compositor (feedback.v) + noise field
// (picture layer only) + SDRAM, at 128x64 px (32x16 cells, 16x8 picture blocks).
// Replays the board check: random CA states that never change (threshold 40 > 8 neighbours;
// feedback off), then switch show-field on at a
// frame boundary. The first show-field frame must show, in each 2x2-cell block, the brightness of
// the block's lower-right cell of the last normal frame (times 255/256). Reports which cell of the
// block actually matches.   Run: sim/run_chain_test.ps1
`timescale 1ns/1ps
module tb_chain;
`ifdef FULL
    // 1080p with CEA timing, as on the board (slow: ~2.5 M clocks per frame)
    localparam HA = 1920, VA = 1080, HFP = 88, HSY = 44, HT = 2200, VFP = 4, VSY = 5, VT = 1125;
    localparam [20:0] CA_BASE = 21'h100000;
    localparam MEMW = 1 << 21;
`else
`ifndef CVA
`define CVA 64
`endif
`ifndef CHT
`define CHT 200
`endif
    localparam HA = 128, VA = `CVA, HFP = 10, HSY = 10, HT = `CHT, VFP = 2, VSY = 2, VT = `CVA + 16;
    localparam [20:0] CA_BASE = 21'h60000;
    localparam MEMW = 1 << 19;
`endif
    localparam GW = HA / 4, GH = (VA + 3) / 4;
`ifdef FULL
    localparam SHOWF = 4;          // show-field from frame SHOWF + 1 (the random CA is seeded by frame 2)
`else
    localparam SHOWF = 9;
`endif
    reg clk = 0; always #6.734 clk = ~clk;
    reg rst = 1;

    wire [11:0] x, y; wire de, hs, vs, fs;
    video_timing #(.H_ACTIVE(HA), .H_FP(HFP), .H_SYNC(HSY), .H_BP(HT - HA - HFP - HSY),
                   .V_ACTIVE(VA), .V_FP(VFP), .V_SYNC(VSY), .V_BP(VT - VA - VFP - VSY)) u_t (
        .clk(clk), .rst(rst), .x(x), .y(y), .de(de), .hsync(hs), .vsync(vs), .frame_start(fs));

    reg run = 1'b1, show = 1'b0, reseed = 1'b0;
    wire init_done;
    wire ca_req, ca_we, ca_ready, ca_rvalid; wire [20:0] ca_addr; wire [31:0] ca_wdata;
    wire fb_req, fb_we, fb_ready, fb_rvalid; wire [20:0] fb_addr; wire [31:0] fb_wdata;
    wire req, we, ready, rd_valid; wire [20:0] addr; wire [31:0] wdata, rd_data;
    wire [8:0] cb_addr, cb_row; wire [3:0] cb_state; wire cb_valid;
    wire [383:0] pal; wire [16:0] act; wire [15:0] gen;
    wire [1:0] nf_buf_ca, nf_buf_fb; wire [8:0] nf_addr_ca, nf_ready; wire [8:0] nf_ca; wire [7:0] nf_fb;
    wire [14:0] pic_addr; wire [7:0] pic_q;

    cyclic_ca #(.H_ACTIVE(HA), .V_ACTIVE(VA), .CA_BASE(CA_BASE)) u_ca (
        .clk(clk), .rst(rst), .x(x), .y(y), .de(de), .hs(hs), .vs(vs),
        .run(run), .frame_div(8'd0), .n_states(5'd16), .thresh(6'd40), .shape(2'd1), .radius(2'd1), .family(1'b0), .b_hi(6'd0), .s_lo(6'd0), .s_hi(6'd0), .noise(16'd0), .reseed(reseed),
        .pal_step(8'd23), .pal_offset(8'd0), .pal_speed(8'd0), .pal_freq(12'h123), .pal_phase(24'h204060),
        .nf_buf(nf_buf_ca), .nf_addr(nf_addr_ca), .nf(nf_ca), .fld_seed(1'b0), .fld_inject(1'b0), .fld_nbhd(1'b0),
        .fld_gate(8'd0), .fld_tdepth(8'd0),
        .ruleb(1'b0), .ruleb_pic(1'b0), .ruleb_thr(8'd127), .family_b(1'b0), .thresh_b(6'd1), .b_hi_b(6'd0), .s_lo_b(6'd0), .s_hi_b(6'd0),
        .sd_ok(init_done), .m_req(ca_req), .m_we(ca_we), .m_addr(ca_addr), .m_wdata(ca_wdata),
        .m_ready(ca_ready), .m_rvalid(ca_rvalid), .m_rdata(rd_data),
        .cb_req(cb_row), .cb_addr(cb_addr), .cb_state(cb_state), .cb_valid(cb_valid),
        .palette(pal), .activity(act), .generation(gen));

    noise_field #(.H_ACTIVE(HA), .V_ACTIVE(VA)) u_nf (
        .clk(clk), .rst(rst), .x(x), .y(y), .de(de),
        .weights(40'd0), .drift(8'd0), .gradient(4'd0),
        .w_rd(8'd255), .rd_addr(pic_addr), .rd_q(pic_q), .pic_thr(8'd128), .pic_need(1'b0), .new_seed(1'b0),
        .ra_buf(nf_buf_ca), .ra_addr(nf_addr_ca), .ra_q(nf_ca),
        .rb_buf(nf_buf_fb), .rb_addr(cb_addr), .rb_q(nf_fb), .rows_ready(nf_ready));

    wire [7:0] r, g, b; wire de_o, hs_o, vs_o; wire [11:0] xo, yo; wire [7:0] bright;
    feedback #(.H_ACTIVE(HA), .V_ACTIVE(VA), .H_TOTAL(HT)) u_fb (
        .clk(clk), .rst(rst), .x(x), .y(y), .de(de), .hs(hs), .vs(vs),
        .ca_addr(cb_addr), .ca_state(cb_state), .ca_req(cb_row), .ca_valid(cb_valid), .palette(pal),
        .nf_buf(nf_buf_fb), .nf(nf_fb), .nf_ready(nf_ready), .fld_mdepth(8'd0), .fld_ddepth(8'd0), .show_field(show), .fld_src(2'd0), .loc(14'd0),
        .fb_en(1'b0), .mode(3'd0), .mix(8'd128), .decay(8'd255),
        .zoom(8'd0), .rot(8'd0), .tx(8'd0), .ty(8'd0), .cxo(8'd0), .cyo(8'd0), .shift(8'd0), .turb_amp(8'd0), .turb_scale(8'd24), .turb_speed(8'd0), .turb_meander(8'd0), .turb_storm(8'd0), .dof(16'd0), .m7_p(8'd0), .m7_h(8'd128), .m7_cfg(4'd0), .dr_req(), .dr_addr(), .dr_ready(1'b0), .dr_rvalid(1'b0), .dr_miss(), .gp_wr(1'b0), .gp_wa(8'd0), .gp_wd(16'd0), .filt(8'd0), .erode(1'b0), .talus(8'd0), .dither(1'b0),
        .sd_ok(init_done), .sd_req(fb_req), .sd_we(fb_we), .sd_addr(fb_addr), .sd_wdata(fb_wdata),
        .sd_ready(fb_ready), .sd_rd_valid(fb_rvalid), .sd_rd_data(rd_data),
        .r(r), .g(g), .b(b), .de_o(de_o), .hs_o(hs_o), .vs_o(vs_o), .x_o(xo), .y_o(yo), .brightness(bright),
        .safe(1'b0), .xf_floor(8'd0), .xf_on(1'b0), .chroma(2'd0), .pull(2'd0), .calm(), .n_risk(), .g_amount(8'd0), .g_band(4'd0), .g_what(4'd0), .g_cxor(8'd0), .g_rxor(8'd0),
        .g_dxor(8'd0), .g_acrush(3'd0), .g_dcrush(3'd0), .g_rot(2'd0), .gv_en(1'b0), .gv_rate(4'd2), .gv_max(8'd160), .gv_cfrac(8'd64), .gv_margin(8'd16),
        .contrast_o(), .rough_o(), .contrast_c(), .rough_c(), .gv_level(),
        .pic_sel(2'd0), .pic_inv(1'b0), .pic_raddr(pic_addr), .pic_q(pic_q));

    sdram_arb u_arb (.clk(clk), .rst(rst), .c0_wm(4'd0), .c1_wm(4'd0), .wm(),
        .c0_req(ca_req), .c0_we(ca_we), .c0_addr(ca_addr), .c0_wdata(ca_wdata), .c0_ready(ca_ready), .c0_rvalid(ca_rvalid),
        .c1_req(fb_req), .c1_we(fb_we), .c1_addr(fb_addr), .c1_wdata(fb_wdata), .c1_ready(fb_ready), .c1_rvalid(fb_rvalid),
        .req(req), .we(we), .addr(addr), .wdata(wdata), .ready(ready), .rd_valid(rd_valid));
    wire sclk, cke, cs_n, ras_n, cas_n, we_n; wire [3:0] dqm; wire [10:0] a; wire [1:0] ba; wire [31:0] dq;
    sdram #(.T_INIT_CYCLES(200)) u_ctl (.clk(clk), .clk_o(clk), .wm(4'd0), .rst(rst), .rd_sel(3'd1), .req(req), .we(we), .addr(addr), .wdata(wdata),
        .ready(ready), .rd_valid(rd_valid), .rd_data(rd_data), .init_done(init_done),
        .O_sdram_clk(sclk), .O_sdram_cke(cke), .O_sdram_cs_n(cs_n), .O_sdram_ras_n(ras_n),
        .O_sdram_cas_n(cas_n), .O_sdram_wen_n(we_n), .O_sdram_dqm(dqm), .O_sdram_addr(a),
        .O_sdram_ba(ba), .IO_sdram_dq(dq));
    integer mi;
    initial for (mi = 0; mi < MEMW; mi = mi + 1) u_mem.mem[u_mem.phys(mi)] = 32'd0;
    sdram_model #(.WORDS(MEMW)) u_mem (.clk(sclk), .cke(cke), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n),
        .we_n(we_n), .dqm(dqm), .a(a), .ba(ba), .dq(dq));

    // displayed frames, one value per cell (pixel 1,1 of the cell): [0] last normal, [1..] show-field
    reg [23:0] disp [0:3][0:GW*GH-1];
    integer frame = 0, slot = -1, i, bb, cc, dx, dy, lum, hits [0:3], vals, nonuni, distinct;
    always @(posedge clk) begin
        if (de_o && xo[1:0] == 2'd1 && yo[1:0] == 2'd1 && slot >= 0 && slot < 4)
            disp[slot][(yo / 4) * GW + xo / 4] <= {r, g, b};
        if (x == 0 && y == VA + 1) begin                 // before row 0 of the next frame is prepared
            frame = frame + 1;
            $display("frame %0d done (sim time %0t)", frame, $time);
            if (frame == SHOWF) show <= 1'b1;            // show-field from the next frame on
        end
        if (x == 0 && y == 0) slot = (frame >= SHOWF - 1 && frame <= SHOWF) ? frame - SHOWF + 1 : -1;   // normal, then show
    end

    initial begin
        repeat (4) @(posedge clk); rst = 0;
        wait (frame == SHOWF + 2);
        // the show frame must be 2x2-block uniform
        nonuni = 0;
        for (bb = 0; bb < GH / 2; bb = bb + 1)
            for (cc = 0; cc < GW / 2; cc = cc + 1)
                if (disp[1][(2*bb)*GW + 2*cc] !== disp[1][(2*bb+1)*GW + 2*cc] ||
                    disp[1][(2*bb)*GW + 2*cc] !== disp[1][(2*bb)*GW + 2*cc+1]) nonuni = nonuni + 1;
        for (i = 0; i < 4; i = i + 1) hits[i] = 0;
        vals = 0;
        for (bb = 0; bb < GH / 2; bb = bb + 1)
            for (cc = 0; cc < GW / 2; cc = cc + 1) begin
                vals = vals + 1;
                for (dy = 0; dy < 2; dy = dy + 1)
                    for (dx = 0; dx < 2; dx = dx + 1) begin
                        lum = disp[0][(2*bb+dy)*GW + 2*cc+dx];
                        lum = ((lum[23:16] + 2 * lum[15:8] + lum[7:0]) / 4 * 255) >> 8;
                        if (disp[1][(2*bb)*GW + 2*cc][15:8] == lum[7:0]) hits[dy*2+dx] = hits[dy*2+dx] + 1;
                    end
            end
        distinct = 0;
        for (i = 1; i < GW * GH; i = i + 1) if (disp[0][i] !== disp[0][i - 1]) distinct = distinct + 1;
        $display("normal frame: %0d of %0d cells differ from their left neighbour", distinct, GW * GH - 1);
        $display("show frame: %0d of %0d blocks not uniform", nonuni, vals);
`ifdef DETAIL
        // per block row: which cell row of the normal frame the block shows (match on all 4 cells' rows)
        for (bb = 0; bb < GH / 2; bb = bb + 1) begin
            vals = 0; nonuni = -1;
            for (dy = -3; dy < 5; dy = dy + 1) begin
                lum = 0;
                for (cc = 0; cc < GW / 2; cc = cc + 1)
                    if (2*bb+dy >= 0 && 2*bb+dy < GH) begin
                        i = disp[0][(2*bb+dy)*GW + 2*cc+1];
                        i = ((i[23:16] + 2 * i[15:8] + i[7:0]) / 4 * 255) >> 8;
                        if (disp[1][(2*bb)*GW + 2*cc][15:8] == i[7:0]) lum = lum + 1;
                    end
                if (lum > vals) begin vals = lum; nonuni = 2*bb+dy; end
            end
            $display("block row %0d: best match normal row %0d (%0d of %0d)", bb, nonuni, vals, GW / 2);
        end
`endif
        $display("blocks matching cell (dx,dy): (0,0) %0d  (1,0) %0d  (0,1) %0d  (1,1) %0d  of %0d",
                 hits[0], hits[1], hits[2], hits[3], vals);
        $display("%s", (nonuni == 0 && hits[3] == vals) ? "PASS (lower-right cell, as designed)" : "FAIL");
        $finish;
    end
endmodule
