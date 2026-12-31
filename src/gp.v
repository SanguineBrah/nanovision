// Geometry processor (wiki: Geometry-Engine; tools/gp_asm.py is its assembler and instruction-accurate
// model, sim/tb_gp.v compares the two). A small sequential processor: it sleeps until an event (FRAME, ROW,
// LINE), runs that event's program to END, and sleeps again. The brain loads its program, table, parameters
// and entry addresses through a write port at any time (stop it first: run = 0).
//
// Three clocks an instruction in sequence (decode + operands, the ALU's parts, execute -- decode prefetches pc + 1);
// a taken branch, JMP, CALL or RET takes four (a fetch of its own), TBL five. Results reach the next decode by a
// bypass. SHL / SHR / SAR are one-clock barrel shifts; MUL and DIV run a bit a clock: no wide multipliers. No signed
// arithmetic (Gowin synthesis and simulation can disagree on it): two's complement by hand.
module gp (
    input  wire        clk,
    input  wire        rst,
    // events (pulses)
    input  wire        ev_frame, ev_row, ev_line,
    // inputs (IN 0 .. 11; geng.v ties 4..7 -- beat phase, beat, level, bars -- to 0)
    input  wire [11:0] in_y,
    input  wire [11:0] in_ry,        // IN Y in a ROW event (geng: 2 x 2 cells in line mode, the row's first line)
    input  wire [8:0]  in_row,
    input  wire [15:0] in_frame,
    input  wire [7:0]  in_beatph,
    input  wire        in_beat,
    input  wire [7:0]  in_level,
    input  wire [7:0]  in_bars,
    input  wire [11:0] in_width,
    input  wire [8:0]  in_height,
    input  wire [9:0]  in_picw,
    input  wire        in_safe,
    // the brain's write port: 0 .. 767 program, 768 .. 1023 table, 1024 .. 1055 parameters, 1056 .. 1058 entries, 1059 control
    input  wire        wr_en,
    input  wire [10:0] wr_addr,
    input  wire [31:0] wr_data,
    // outputs (OUT 0 .. 31; the users take the ones they need)
    output reg  [23:0] o_start = 24'd0, o_du = 24'd65536, o_ddu = 24'd0, o_period = 24'd0,
    output reg  [23:0] o_fold = 24'd0, o_s = 24'd0, o_shift = 24'd0,
    output reg  [23:0] o_s0 = 24'd256, o_ds = 24'd0, o_dds = 24'd0,
    output reg  [23:0] o_srow = 24'd0, o_u0 = 24'd0, o_duc = 24'd65536, o_dvc = 24'd0,   // row: v0, u0, du, dv per cell
    output reg  [23:0] o_fetch = 24'd3,         // row: the fetch's repeat, bit 0 columns / 1 rows: 1 mirrored (seamless), 0 plain
    output reg  [23:0] o_cw = 24'd0, o_ch = 24'd0, o_cx = 24'd0, o_cy = 24'd0,   // row: the chamber (0: the whole picture)
    // the column list: OUT CL (40) / CLM append words to a new list (two banks of 128
    // words in the engine's list memory: the first word an event writes switches bank); when that event's program
    // ends, the bank and length are handed over (cl_bank / cl_n) and the engine takes them with each line's outputs
    // -- a list stays in force until a program writes another (a FRAME program can write one for the whole frame);
    // stopped (run 0): none
    output reg         cl_we = 1'b0,
    output reg  [8:0]  cl_wa = 9'd0,
    output reg  [23:0] cl_wd = 24'd0,
    output reg  [7:0]  cl_n = 8'd0,
    output reg         cl_bank = 1'b0,
    // the fetch list: OUT FL (41) / FLM append to a new one (256 .. 511 of the list memory,
    // the same writes), handed over when the program ends (fl_bank / fl_n); the row fetch takes it as it starts
    output reg  [7:0]  fl_n = 8'd0,
    output reg         fl_bank = 1'b0,
    output wire        busy,
    output reg         done_f = 1'b0, done_r = 1'b0, done_l = 1'b0,   // an event's program ended (a pulse)
    output reg  [15:0] icount = 16'd0           // instructions in the last event (diagnostics)
);
    // ---- memories ----
    reg  [31:0] mem [0:1023];                   // program 0 .. 767, table 768 .. 1023 (low 16 bits); two BSRAMs
    reg  [9:0]  ma = 10'd0;
    // a program's own table writes (state for many shapes): OUT TP (42) sets the
    // pointer, OUT TW (43) writes 24 bits there and steps it, a clock later (A holds until the end of the next
    // DEC); TBL reads them back (24 bits)
    reg         tw_en = 1'b0;
    reg  [7:0]  tp = 8'd0;
    reg  [23:0] A = 24'd0, B = 24'd0;           // the operands
    reg  [31:0] mq = 32'd0;
    always @(posedge clk) begin
        if (wr_en && !wr_addr[10]) mem[wr_addr[9:0]] <= wr_data;
        else if (tw_en) mem[{2'b11, tp}] <= {8'd0, A};          // (a program's table write: OUT TW)
        mq <= mem[ma];
    end
    reg  [23:0] r [0:15];
    reg  [23:0] m [0:31];
    reg  [15:0] p [0:31];
    integer k;
    initial begin for (k = 0; k < 16; k = k + 1) r[k] = 24'd0; for (k = 0; k < 32; k = k + 1) begin m[k] = 24'd0; p[k] = 16'd0; end end
    reg  [9:0]  e_frame = 10'd0, e_row = 10'd0, e_line = 10'd0;
    reg         run = 1'b0;
    always @(posedge clk)
        if (wr_en && wr_addr[10]) begin
            if (wr_addr[8:5] == 4'd0) p[wr_addr[4:0]] <= wr_data[15:0];          // 1024 .. 1055
            else if (wr_addr[8:0] == 9'd32) e_frame <= wr_data[9:0];              // 1056
            else if (wr_addr[8:0] == 9'd33) e_row <= wr_data[9:0];                // 1057
            else if (wr_addr[8:0] == 9'd34) e_line <= wr_data[9:0];               // 1058
            else if (wr_addr[8:0] == 9'd35) run <= wr_data[0];                    // 1059
        end

    // ---- events ----
    reg  pf = 1'b0, pr = 1'b0, pl = 1'b0;       // pending
    reg         cl_wb = 1'b0;                   // the bank being written
    reg  [7:0]  cl_ptr = 8'd0;
    reg         cl_any = 1'b0;                  // this event has started a list
    reg         fl_wb = 1'b0, fl_any = 1'b0;   // (the fetch list's)
    reg  [7:0]  fl_ptr = 8'd0;
    reg  [23:0] lfsr = 24'hACE1;
    wire [23:0] lfsr_n = lfsr[0] ? ({1'b0, lfsr[23:1]} ^ 24'hE10000) : {1'b0, lfsr[23:1]};

    // ---- the machine ----
    localparam S_IDLE = 4'd0, S_DEC = 4'd2, S_EXEC = 4'd3, S_TBL = 4'd4, S_TBL2 = 4'd5,
               S_MUL = 4'd6, S_DIV = 4'd7, S_WAIT = 4'd8, S_EX0 = 4'd9;
    reg  [3:0]  st = S_IDLE;
    reg  [23:0] wb = 24'd0;                     // the write-back (a clock after the result)
    reg         wbe = 1'b0;
    assign busy = (st != S_IDLE) || wbe;           // (a write-back still to land)
    reg  [9:0]  pc = 10'd0, link = 10'd0;
    reg  [31:0] ir = 32'd0;
    reg  [12:0] n = 13'd0;                      // instructions this event (stop at 8191: a runaway guard -- the clock budget, checked by tools/check_gp_progs.py, is the real limit)
    reg  [1:0]  ek = 2'd0;                      // the event running: 0 frame, 1 row, 2 line
    wire [4:0]  op  = ir[31:27];
    wire [3:0]  rd  = ir[26:23];
    wire [14:0] imm = ir[14:0];
    wire [23:0] simm = {{9{imm[14]}}, imm};
    wire [4:0]  sh  = imm[4:0];
    // (the signed compare A < B: q_lt, from the add / subtract below)
    // the sine (the shared quarter-wave table, amplitude 255)
    wire [14:0] sp;
    wire        sneg;
    turb_sin u_sin (.ph(A[15:0]), .amp(8'd1), .p(sp), .neg(sneg));    // (the table's value; x 255 and the sign next clock)
    // serial multiply / divide
    reg  [4:0]  cnt = 5'd0;
    reg  [1:0]  ph = 2'd0;                      // MUL: 0 multiply, 1 and 3 idle (dd cleared), 2 shift;
                                                // DIV: 3 pre-shift, 0 check, 1 divide, 2 result
    reg  [47:0] acc = 48'd0;                    // MUL: the product, signed (|A| x |B| <= 2^46), then shifted; DIV: 0
    reg  [23:0] mb = 24'd0;                     // MUL: the multiplier's bits; DIV: |divisor|
    reg  [31:0] ddh = 32'd0;
    reg  [23:0] ddl = 24'd0;
    wire [55:0] dd = {ddh, ddl};                // MUL: the multiplicand (shifted up); DIV: |dividend| << sh, then
                                                //      {remainder, the bits still to divide / the quotient's so far}
    reg         sgn = 1'b0;                     // the result is negative
    wire [23:0] absA = A[23] ? 24'd0 - A : A;
    wire [23:0] absB = B[23] ? 24'd0 - B : B;
    // MUL's step (a negative product is subtracted, so it needs no sign step), MUL's result (dd cleared: acc) and
    // DIV's (acc 0: the quotient with its sign)
    wire [47:0] asum /* synthesis syn_dspstyle = "logic" */ = sgn ? acc - dd[47:0] : acc + dd[47:0];
    wire [24:0] dtry = dd[47:23];                            // DIV: a restoring step
    wire [25:0] dsub = {1'b0, dtry} - {2'b00, mb};           // (its compare is the subtraction's sign: one chain)
    wire        dge  = !dsub[25];
    // DIV's overflow check (dd[55:24] >= |divisor|), registered, by the same subtraction: before the last pre-shift
    // dd[47:23] is what dd[48:24] is after it. No pre-shift: dd[55:24] is 0, so only a divisor of 0 overflows
    reg         d_ge = 1'b0, d_ovf = 1'b0;
    always @(posedge clk) begin
        d_ge  <= dge;
        d_ovf <= (sh == 5'd0) ? (mb == 24'd0) : (d_ge || dd[55:49] != 7'd0);
    end
    // the results' parts, registered (S_EX0: in one clock A -> sine / compare -> result mux -> register file
    // misses 74.25 MHz by 4.8 ns), each 0 unless the instruction is its own (a register's reset, not a mux): the
    // write-back just ORs them. ir, A and B hold from EX0 to the end of the next DEC, so nothing here needs an enable
    // (ADD and SUB share one add / subtract -- the ALUs' add-sub mode -- whose borrow is also the unsigned
    //  A < B of the compares, which subtract; SHL / SHR / SAR share one right shifter, SHL on the word reversed
    //  (reversed back in q_shl), SAR with sign fill; LDI is ADDI with A 0 (DEC clears it))
    reg  [23:0] q_as = 24'd0, q_addi = 24'd0, q_abs = 24'd0, q_absB = 24'd0, q_log = 24'd0, q_shr = 24'd0, q_shl = 24'd0;
    reg  [6:0]  q_sm = 7'd0;                    // the sine table's value (x 255 in the result)
    wire        as_sub = (op == 5'd4) || (op == 5'd12) || (op == 5'd13) || (op == 5'd23) || (op == 5'd24) ||
                         (op == 5'd25) || (op == 5'd26);
    wire [24:0] as25 = as_sub ? {1'b0, A} - {1'b0, B} : {1'b0, A} + {1'b0, B};
    // (the words reversed: wiring only)
    wire [23:0] A_rv, sh_rv;
    wire [55:0] sh_x = {{32{op == 5'd11 && A[23]}}, (op == 5'd9) ? A_rv : A} >> sh;   // (32 fill bits: shifts up to 31)
    genvar gi;
    generate for (gi = 0; gi < 24; gi = gi + 1) begin : rv
        assign A_rv[gi] = A[23 - gi];
        assign sh_rv[gi] = sh_x[23 - gi];
    end endgenerate
    reg         q_lt = 1'b0, q_sneg = 1'b0;
    wire        q_eq = (q_as == 24'd0);         // (BEQ / BNE: A - B is 0)
    always @(posedge clk) begin
        q_lt <= (A[23] != B[23]) ? A[23] : as25[24];   // (q_lt: read only by the compares, as_sub)
        q_sm <= sp[6:0]; q_sneg <= sneg;
    end
    always @(posedge clk) if (!(op == 5'd3 || op == 5'd4 || op == 5'd25 || op == 5'd26)) q_as <= 24'd0; else q_as <= as25[23:0];
    always @(posedge clk) if (!(op == 5'd5 || op == 5'd1)) q_addi <= 24'd0; else q_addi <= A + simm;
    // (|A| is also MUL's and DIV's: only for the EXEC clock, so that it is 0 again when their result comes)
    always @(posedge clk) if (!(st == S_EX0 && (op == 5'd14 || op == 5'd15 || op == 5'd16))) q_abs <= 24'd0; else q_abs <= absA;
    always @(posedge clk) q_absB <= absB;
    always @(posedge clk) if (!(op == 5'd10 || op == 5'd11)) q_shr <= 24'd0; else q_shr <= sh_x[23:0];
    always @(posedge clk) if (op != 5'd9) q_shl <= 24'd0; else q_shl <= sh_rv;
    wire        lg_1 = !op[2] /* synthesis syn_keep=1 */;                       // AND 6, OR 7, XOR 8, LUI 2
    wire        lg_0 = (op[2] ? op[0] : op[1]) /* synthesis syn_keep=1 */;
    always @(posedge clk)
        if (!(op == 5'd2 || op == 5'd6 || op == 5'd7 || op == 5'd8)) q_log <= 24'd0;
        else q_log <= lg_1 ? (lg_0 ? {imm[8:0], A[14:0]} : A ^ B) : (lg_0 ? A | B : A & B);     // (LUI: DEC reads rd into A)
    // the parts formed a clock later, selected by registered bits
    reg         k_sin = 1'b0, k_mm = 1'b0, k_max = 1'b0, k_m = 1'b0, k_tbl = 1'b0, k_mul = 1'b0, k_div = 1'b0;
    reg  [11:0] k_in = 12'd0;                   // IN 0 .. 11
    reg         k_ry = 1'b0, k_p = 1'b0;        // ... 0 in a ROW event, 32 .. 63
    always @(posedge clk) begin
        k_sin <= (op == 5'd17); k_mm <= (op == 5'd12 || op == 5'd13); k_max <= op[0]; k_m <= (op == 5'd21 || op == 5'd31);
        k_tbl <= (op == 5'd18); k_mul <= (op == 5'd15); k_div <= (op == 5'd16);
        k_in <= (op == 5'd19 && !imm[5]) ? {imm[4:0] == 5'd11, imm[4:0] == 5'd10, imm[4:0] == 5'd9, imm[4:0] == 5'd8,
                                            imm[4:0] == 5'd7, imm[4:0] == 5'd6, imm[4:0] == 5'd5, imm[4:0] == 5'd4,
                                            imm[4:0] == 5'd3, imm[4:0] == 5'd2, imm[4:0] == 5'd1, imm[4:0] == 5'd0 && ek != 2'd1} : 12'd0;
        k_ry <= (op == 5'd19 && imm[5:0] == 6'd0 && ek == 2'd1);
        k_p  <= (op == 5'd19 && imm[5]);
    end
    // SIN: 255 v = {v - 1, 255 - (v - 1)}, -255 v = {-v, v} (bytes; v 2 .. 127, -v = ~(v - 1))
    wire [6:0]  sm1 = q_sm - 1'b1;
    wire [23:0] r_sin = {24{k_sin}} & {{9{q_sneg}}, sm1 ^ {7{q_sneg}}, !q_sneg, q_sneg ? q_sm : ~sm1};
    // MIN / MAX (A where they are equal is B)
    wire        mm_a = k_mm && (q_lt ^ k_max), mm_b = k_mm && !(q_lt ^ k_max);
    wire [23:0] r_mm = ({24{mm_a}} & A) | ({24{mm_b}} & B);
    wire [23:0] r_m = {24{k_m}} & m[imm[4:0]];                       // LD (and CLM / FLM: cl_wd)
    // MUL, DIV (which saturates in ph 0 -- the overflow -- or for a quotient past 23 bits)
    wire        d_sat = k_div && (ph == 2'd0 || (ph == 2'd2 && dd[23]));
    wire        k_md = (k_mul || k_div) && !d_sat;
    wire [23:0] r_md = ({24{k_md}} & asum[23:0]) | ({24{k_tbl}} & mq[23:0]);     // (and TBL)
    wire [23:0] r_sat = {d_sat && sgn, {22{d_sat && !sgn}}, d_sat};              // (+-7FFFFF)
    // IN
    wire [23:0] r_in = ({8'd0, {16{k_p}} & p[imm[4:0]]} | {8'd0, {16{k_in[2]}} & in_frame}) |
                       ({12'd0, {12{k_in[0]}} & in_y} | {12'd0, {12{k_ry}} & in_ry}) |
                       ({24{k_in[3]}} & lfsr_n) |                                // (stepped, as the model's)
                       {15'd0, {9{k_in[1]}} & in_row} |
                       {16'd0, ({8{k_in[4]}} & in_beatph) | {7'd0, k_in[5] & in_beat} | ({8{k_in[6]}} & in_level) | ({8{k_in[7]}} & in_bars)} |
                       {12'd0, ({12{k_in[8]}} & in_width) | {3'd0, {9{k_in[9]}} & in_height} | {2'd0, {10{k_in[10]}} & in_picw} | {11'd0, k_in[11] & in_safe}};
    wire [23:0] res = (q_as | q_addi | q_abs | q_log) | (q_shr | q_shl | r_sin | r_mm) | (r_m | r_md | r_sat | r_in);
    // the next instruction's address (EXEC issues its fetch: the compares are registered, so this is short)
    wire [9:0]  pc1 = pc + 1'b1;
    // taken (a branch / jump: the prefetched pc + 1 is not the next -- a fetch, 4 clocks)
    // (the conditions' decode registered with the parts above)
    reg         j_lt = 1'b0, j_ge = 1'b0, j_eq = 1'b0, j_ne = 1'b0, j_mp = 1'b0, t_ret = 1'b0;
    always @(posedge clk) begin
        j_lt <= (op == 5'd23); j_ge <= (op == 5'd24); j_eq <= (op == 5'd25); j_ne <= (op == 5'd26);
        j_mp <= (op == 5'd27 || op == 5'd29); t_ret <= (op == 5'd30);
    end
    wire        t_imm = (q_lt ? j_lt : j_ge) || (q_eq ? j_eq : j_ne) || j_mp;
    wire        tk = t_imm || t_ret;
    // (one address for pc and the fetch: an event's entry, a jump's target, the link, or pc + 1)
    wire        s_idle = (st == S_IDLE), s_ex = (st == S_EXEC);
    wire        nx_i = s_ex && t_imm, nx_l = s_ex && t_ret, nx_1 = !s_idle && !(s_ex && tk);
    wire [9:0]  nx = ({10{s_idle && pf}} & e_frame) | ({10{s_idle && !pf && pr}} & e_row) | ({10{s_idle && !pf && !pr}} & e_line) |
                     ({10{nx_i}} & imm[9:0]) | ({10{nx_l}} & link) | ({10{nx_1}} & pc1);
    wire        x_tbl = s_ex && op == 5'd18;
    wire [12:0] n_inc = n + 1'b1;
    wire        n_end = (n_inc == 13'd8191);       // (n never passes it)
    // decode: the write-back landing this clock bypassed. LUI's A is its own rd
    wire [3:0]  raA = (mq[31:27] == 5'd2) ? mq[26:23] : mq[22:19];
    wire        byA = wbe && rd == raA, byB = wbe && rd == mq[18:15];
    // the lists' writes: OUT CL / CLM, OUT FL / FLM
    wire        x_cl = (op == 5'd20 && imm[5:0] == 6'd40) || (op == 5'd31 && !imm[5]);
    wire        x_fl = (op == 5'd20 && imm[5:0] == 6'd41) || (op == 5'd31 && imm[5]);

    reg  [3:0]  st_q = 4'd0;
    always @(posedge clk) begin
        st_q <= st;
        done_f <= 1'b0; done_r <= 1'b0; done_l <= 1'b0;
        if (st == S_IDLE && st_q != S_IDLE) begin done_f <= (ek == 2'd0); done_r <= (ek == 2'd1); done_l <= (ek == 2'd2); end
        if (st == S_IDLE && st_q != S_IDLE && cl_any) begin cl_n <= cl_ptr; cl_bank <= cl_wb; end   // (a new list handed over)
        if (st == S_IDLE && st_q != S_IDLE && fl_any) begin fl_n <= fl_ptr; fl_bank <= fl_wb; end
        if (!run) begin cl_n <= 8'd0; fl_n <= 8'd0; end
    end
    // MUL's and DIV's registers (loaded in every EXEC: only those two read them)
    wire        x_mul = (st == S_MUL), x_div = (st == S_DIV);
    wire        dd_0 = x_mul && ph == 2'd1;
    wire        dd_en = s_ex || (x_mul && ph == 2'd0) || (x_div && (ph == 2'd1 || (ph == 2'd3 && cnt != 5'd0)));
    wire        dv_s = x_div && ph == 2'd1;
    always @(posedge clk)
        if (s_ex || dd_0) ddh <= 32'd0;
        else if (dd_en) ddh <= {dd[54:47], (dv_s && dge) ? dsub[23:0] : dtry[23:0]};
    always @(posedge clk)
        if (dd_0) ddl <= 24'd0;
        else if (dd_en) ddl <= s_ex ? q_abs : {dd[22:0], dv_s && dge};
    always @(posedge clk)
        if (s_ex) acc <= 48'd0;
        else if (x_mul && ((ph == 2'd0 && mb[0]) || (ph == 2'd2 && cnt != 5'd0))) acc <= ph[1] ? {acc[47], acc[47:1]} : asum;
    always @(posedge clk) begin
        if (s_ex) begin mb <= q_absB; sgn <= A[23] ^ B[23]; end
        else if (x_mul && ph == 2'd0) mb <= mb >> 1;
        if (s_ex) cnt <= sh;
        else if (x_div && ph == 2'd0) cnt <= 5'd24;
        else if (!(x_mul && ph != 2'd2)) cnt <= cnt - 1'b1;
    end
    always @(posedge clk) begin
        wbe <= 1'b0;
        wb <= res;                                                                  // (read only with wbe)
        cl_we <= 1'b0;
        cl_wd <= op[0] ? r_m : A;                                                   // (CLM / FLM 31: m; OUT 20: A)
        cl_wa <= x_fl ? {1'b1, fl_wb ^ !fl_any, fl_ptr[6:0]} : {1'b0, cl_wb ^ !cl_any, cl_ptr[6:0]};
        tw_en <= 1'b0;
        if (tw_en) tp <= tp + 1'b1;
        if (wbe) r[rd] <= wb;                                                       // (ir holds until the next DEC)
        if (s_idle || st == S_DEC || s_ex || st == S_TBL) ma <= x_tbl ? {2'b11, A[7:0]} : nx;
        if (s_idle || (s_ex && !x_tbl) || st == S_TBL) pc <= nx;
        if (ev_frame) pf <= 1'b1;
        if (ev_row)   pr <= 1'b1;
        if (ev_line)  pl <= 1'b1;
        if (rst) begin
            st <= S_IDLE; pf <= 1'b0; pr <= 1'b0; pl <= 1'b0;
        end else case (st)
        S_IDLE:
            if (run && (pf || pr || pl)) begin
                if (pf) pf <= 1'b0; else if (pr) pr <= 1'b0; else pl <= 1'b0;
                cl_ptr <= 8'd0; cl_any <= 1'b0; fl_ptr <= 8'd0; fl_any <= 1'b0;
                ek <= pf ? 2'd0 : pr ? 2'd1 : 2'd2;
                n <= 13'd0;
                st <= S_WAIT;
            end
        S_WAIT: st <= S_DEC;                                                        // (the word arrives)
        S_DEC: begin                                                                // (and pc + 1's prefetch)
                ir <= mq;
                if (mq[31:27] == 5'd1) A <= 24'd0; else A <= byA ? wb : r[raA];
                B <= byB ? wb : r[mq[18:15]];
                st <= S_EX0;
            end
        S_EX0: st <= S_EXEC;
        S_EXEC: begin
                n <= n_inc;
                st <= n_end ? S_IDLE : tk ? S_WAIT : S_DEC;                         // (not taken: prefetched, 3 clocks)
                if (op == 5'd28 || n_end) icount <= {3'd0, n_inc};
                case (op)
                    5'd28: st <= S_IDLE;                                         // END
                    5'd1, 5'd2, 5'd3, 5'd4, 5'd5, 5'd6, 5'd7, 5'd8, 5'd9, 5'd10, 5'd11, 5'd12, 5'd13, 5'd14, 5'd17:
                        wbe <= 1'b1;
                    5'd15: begin ph <= 2'd0; st <= S_MUL; end                       // MUL: |A| x |B|, a bit a clock
                    5'd16: begin ph <= 2'd3; st <= S_DIV; end                       // DIV: (|A| << sh) / |B|
                    5'd18: st <= S_TBL;                                             // TBL (768 + A)
                    5'd19: begin wbe <= 1'b1; if (imm[5:0] == 6'd3) lfsr <= lfsr_n; end
                    5'd20: case (imm[5:0])                                          // OUT
                            6'd0: o_start <= A;  6'd1: o_du <= A;  6'd2: o_ddu <= A;  6'd3: o_period <= A;
                            6'd4: o_fold <= A;   6'd5: o_s <= A;   6'd6: o_shift <= A;
                            6'd7: o_s0 <= A;     6'd8: o_ds <= A;  6'd9: o_dds <= A;
                            6'd16: o_srow <= A;  6'd17: o_u0 <= A;  6'd18: o_duc <= A;  6'd19: o_dvc <= A;  6'd20: o_fetch <= A;  6'd21: o_cw <= A;  6'd22: o_ch <= A;  6'd23: o_cx <= A;  6'd24: o_cy <= A;
                            6'd42: tp <= A[7:0];
                            6'd43: tw_en <= 1'b1;
                            default: ;
                        endcase
                    5'd21: wbe <= 1'b1;
                    5'd22: m[imm[4:0]] <= A;
                    5'd29: link <= pc1;                                            // CALL (one level: the link)
                    default: ;
                endcase
                if (x_cl && !cl_ptr[7]) begin
                    cl_we <= 1'b1; cl_ptr <= cl_ptr + 1'b1; cl_any <= 1'b1; if (!cl_any) cl_wb <= ~cl_wb;
                end
                if (x_fl && !fl_ptr[7]) begin
                    cl_we <= 1'b1; fl_ptr <= fl_ptr + 1'b1; fl_any <= 1'b1; if (!fl_any) fl_wb <= ~fl_wb;
                end
            end
        S_TBL: st <= S_TBL2;                                                        // (the word arrives; the next fetched)
        S_TBL2: begin wbe <= 1'b1; st <= (n == 13'd8191) ? S_IDLE : S_DEC; end
        S_MUL:                                                                      // (ma is pc: the next is fetched)
            if (ph == 2'd0) begin if (mb[23:1] == 23'd0) ph <= 2'd1; end            // shift-add steps: as many as |B| has bits
            else if (ph == 2'd1) ph <= 2'd3;
            else if (ph == 2'd3) ph <= 2'd2;
            else if (cnt == 5'd0) begin wbe <= 1'b1; st <= (n == 13'd8191) ? S_IDLE : S_WAIT; end    // (after sh shifts)
        S_DIV:
            if (ph == 2'd3) begin if (cnt == 5'd0) ph <= 2'd0; end                  // sh left shifts
            else if (ph == 2'd0) begin                                              // overflow (or / 0): saturate
                ph <= 2'd1;
                if (d_ovf) begin wbe <= 1'b1; st <= (n == 13'd8191) ? S_IDLE : S_WAIT; end
            end else if (ph == 2'd1) begin if (cnt == 5'd1) ph <= 2'd2; end         // 24 restoring steps
            else begin wbe <= 1'b1; st <= (n == 13'd8191) ? S_IDLE : S_WAIT; end
        default: st <= S_IDLE;
        endcase
    end
endmodule
