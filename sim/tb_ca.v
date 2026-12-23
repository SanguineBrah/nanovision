// Fast unit test of cyclic_ca on a tiny grid (64x48 "pixels" -> 16x12 cells) with its grid in
// the SDRAM model: dumps the grid after every generation to ca_frames.txt for sim/check_ca.py
// to compare against a reference implementation.  Run with sim/run_ca_test.ps1 (seconds).
`timescale 1ns/1ps
module tb_ca;
    localparam HA = 64, VA = 48, HT = 100, VT = 60;
    localparam GW = HA / 4, GH = VA / 4;
    localparam [20:0] BASE = 21'h08000;
    reg clk = 0;
    always #6.734 clk = ~clk;
    reg rst = 1;

    wire [11:0] x, y;
    wire de, hs, vs, fs;
    video_timing #(.H_ACTIVE(HA), .H_FP(10), .H_SYNC(10), .H_BP(HT - HA - 20),
                   .V_ACTIVE(VA), .V_FP(2), .V_SYNC(2), .V_BP(VT - VA - 4)) u_t (
        .clk(clk), .rst(rst), .x(x), .y(y), .de(de), .hsync(hs), .vsync(vs), .frame_start(fs));

    reg  [4:0]  n_states;
    reg  [7:0]  tdepth;
    reg         nbhd;
    // deterministic stand-in for the noise field: value(cell, row) = cell*37 + (row mod 3)*91,
    // with the field's one clock of read latency (the CA addresses rows by buffer = row mod 3)
    wire [1:0]  nf_buf; wire [8:0] nf_addr;
    // bit 8 (the picture bit for rule B): ((cell*13 + (row mod 3)*5) >> 2) & 1
    reg  [8:0]  nfq;
    wire [8:0]  pic_s = nf_addr * 9'd13 + nf_buf * 9'd5;
    always @(posedge clk) nfq <= {pic_s[2], nf_addr[7:0] * 8'd37 + nf_buf * 8'd91};
    reg  [5:0]  thresh;
    reg         moore;
    reg  [1:0]  radius;
    reg         variant;
    reg         family;
    reg  [5:0]  bhi, slo, shi;
    reg  [1:0]  rb;                 // rule B: 0 off, 1 field regions (field > rbthr), 2 picture regions
    reg  [7:0]  rbthr;
    reg         famb;
    reg  [5:0]  thrb, bhib, slob, shib;
    wire [16:0] activity;
    wire [15:0] generation;
    wire        req, we, ready, rd_valid, init_done;
    wire ca_req, ca_we, ca_ready, ca_rvalid; wire [20:0] ca_addr; wire [31:0] ca_wdata;
    wire [20:0] addr; wire [31:0] wdata, rd_data;
    cyclic_ca #(.H_ACTIVE(HA), .V_ACTIVE(VA), .CA_BASE(BASE)) dut (
        .clk(clk), .rst(rst), .x(x), .y(y), .de(de), .hs(hs), .vs(vs),
        .run(1'b1), .frame_div(8'd0), .n_states(n_states), .thresh(thresh), .shape({variant, moore}), .radius(radius),
        .family(family), .b_hi(bhi), .s_lo(slo), .s_hi(shi),
        .noise(16'd0), .reseed(1'b0),
        .pal_step(8'd16), .pal_offset(8'd0), .pal_speed(8'd0), .pal_freq(12'h111), .pal_phase(24'h0),
        .nf_buf(nf_buf), .nf_addr(nf_addr), .nf(nfq), .fld_seed(1'b0), .fld_inject(1'b0), .fld_nbhd(nbhd),
        .fld_gate(8'd0), .fld_tdepth(tdepth),
        .ruleb(rb != 2'd0), .ruleb_pic(rb == 2'd2), .ruleb_thr(rbthr), .family_b(famb), .thresh_b(thrb), .b_hi_b(bhib), .s_lo_b(slob), .s_hi_b(shib),
        .sd_ok(init_done), .m_req(ca_req), .m_we(ca_we), .m_addr(ca_addr), .m_wdata(ca_wdata),
        .m_ready(ca_ready), .m_rvalid(ca_rvalid), .m_rdata(rd_data),
        .cb_req(9'd0), .cb_addr(9'd0), .cb_state(), .cb_valid(), .palette(),
        .activity(activity), .generation(generation));

    assign req = ca_req, we = ca_we, addr = ca_addr, wdata = ca_wdata, ca_ready = ready, ca_rvalid = rd_valid;
    wire sclk, cke, cs_n, ras_n, cas_n, we_n; wire [3:0] dqm; wire [10:0] a; wire [1:0] ba; wire [31:0] dq;
    sdram #(.T_INIT_CYCLES(200)) u_ctl (.clk(clk), .clk_o(clk), .wm(4'd0), .rst(rst), .rd_sel(3'd1), .req(req), .we(we), .addr(addr),
        .wdata(wdata), .ready(ready), .rd_valid(rd_valid), .rd_data(rd_data), .init_done(init_done),
        .O_sdram_clk(sclk), .O_sdram_cke(cke), .O_sdram_cs_n(cs_n), .O_sdram_ras_n(ras_n),
        .O_sdram_cas_n(cas_n), .O_sdram_wen_n(we_n), .O_sdram_dqm(dqm), .O_sdram_addr(a),
        .O_sdram_ba(ba), .IO_sdram_dq(dq));
    sdram_model #(.WORDS(1 << 16)) u_mem (.clk(sclk), .cke(cke), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n),
        .we_n(we_n), .dqm(dqm), .a(a), .ba(ba), .dq(dq));

    integer fd, r, c, f, frames;
    reg [31:0] wd;
    initial begin
        if (!$value$plusargs("states=%d", n_states)) n_states = 5;
        if (!$value$plusargs("thresh=%d", thresh)) thresh = 1;
        if (!$value$plusargs("moore=%d", moore)) moore = 0;
        if (!$value$plusargs("frames=%d", frames)) frames = 12;
        if (!$value$plusargs("tdepth=%d", tdepth)) tdepth = 0;
        if (!$value$plusargs("nbhd=%d", nbhd)) nbhd = 0;
        if (!$value$plusargs("radius=%d", radius)) radius = 1;
        if (!$value$plusargs("variant=%d", variant)) variant = 0;
        if (!$value$plusargs("family=%d", family)) family = 0;
        if (!$value$plusargs("bhi=%d", bhi)) bhi = 0;
        if (!$value$plusargs("slo=%d", slo)) slo = 0;
        if (!$value$plusargs("shi=%d", shi)) shi = 0;
        if (!$value$plusargs("rb=%d", rb)) rb = 0;
        if (!$value$plusargs("rbthr=%d", rbthr)) rbthr = 127;
        if (!$value$plusargs("famb=%d", famb)) famb = 0;
        if (!$value$plusargs("thrb=%d", thrb)) thrb = 1;
        if (!$value$plusargs("bhib=%d", bhib)) bhib = 0;
        if (!$value$plusargs("slob=%d", slob)) slob = 0;
        if (!$value$plusargs("shib=%d", shib)) shib = 0;
        fd = $fopen("ca_frames.txt", "w");
        $fdisplay(fd, "%0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d", GW, GH, n_states, thresh, moore, $signed(tdepth), nbhd,
                  radius, variant, family, bhi, slo, shi, rb, famb, thrb, bhib, slob, shib, rbthr);
        repeat (5) @(posedge clk);
        rst = 0;
        for (f = 0; f < frames + 2; f = f + 1) begin
            // sample the grid late in vertical blanking, after every row has been written back
            wait (y == VT - 2 && x == 0);
            @(posedge clk);
            for (r = 0; r < GH; r = r + 1)
                for (c = 0; c < GW; c = c + 1) begin
                    wd = u_mem.mem[u_mem.phys(BASE + r * 64 + c / 8)];
                    $fwrite(fd, "%h", wd[(c % 8) * 4 +: 4]);
                end
            $fwrite(fd, " %0d\n", activity);
            wait (y == 0);
        end
        $fclose(fd);
        if (u_mem.errors) $display("SDRAM model errors: %0d", u_mem.errors);
        $finish;
    end
endmodule
